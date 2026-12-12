#!/bin/sh
# First-board BSP adapter. Provision from the trusted first-board image.
board_type=chirpcanvas-rv1103-main
field=/var/lib/chirpcanvas-panel-test-20261207/.field-rolling-20261212
storage=/oem/.field-rolling-20261212
kit=/tmp/chirpdiag
base_model=$kit/model.rknn
base_overlay=$storage/forward.pages
base_panel=/var/lib/chirpcanvas-panel-test-20261207/.rst-test-20261211/panel-v4
legacy_boot=$field/boot
legacy_service=$field/service
legacy_version=$field/version
health=/run/chirpcanvas-update-health
boot_id=/proc/sys/kernel/random/boot_id
pid=/run/chirpcanvas-first-board.pid
log=$field/debug/resident.log

board_matches() {
    test "$(cat "$root/board-type")" = "$board_type" &&
        tr '\000' '\n' </proc/device-tree/compatible | grep -Fxq rockchip,rv1103g-38x38-ipc-v10
}

find_ubi() {
    local path
    for path in /sys/class/ubi/ubi*/mtd_num; do
        if [ -r "$path" ] && [ "$(cat "$path")" = "$1" ]; then
            path=${path%/mtd_num}
            printf '%s\n' "${path##*/}"
            return
        fi
    done
    return 1
}

prepare_update_store() {
    local mtd volume mountpoint=$root/payload source
    mtd=$(awk -F: '$2 ~ /"chirpupd"$/ { sub(/^mtd/, "", $1); print $1 }' /proc/mtd)
    case "$mtd" in ''|*[!0-9]*) return 1;; esac
    test "$(cat "/sys/class/mtd/mtd$mtd/offset")" = 201326592 || return
    test "$(cat "/sys/class/mtd/mtd$mtd/size")" = 62914560 || return
    if ! volume=$(find_ubi "$mtd"); then
        ubiattach -m "$mtd" || return
        volume=$(find_ubi "$mtd") || return
    fi
    test "$(cat "/sys/class/ubi/${volume}_0/name")" = chirpupd || return
    source=$volume:chirpupd
    mkdir -p "$mountpoint" || return
    if ! awk -v path="$mountpoint" '$2 == path { found = 1 } END { exit !found }' /proc/mounts; then
        mount -t ubifs "$source" "$mountpoint" || return
    fi
    awk -v path="$mountpoint" -v source="$source" '
        $1 == source && $2 == path && $3 == "ubifs" && $4 ~ /^rw(,|$)/ { found = 1 }
        END { exit !found }
    ' /proc/mounts
}

prepare_platform() {
    mtd=$(awk -F: '$2 ~ /"chirpdiag"$/ { sub(/^mtd/, "", $1); print $1 }' /proc/mtd)
    case "$mtd" in ''|*[!0-9]*) echo "Missing chirpdiag NAND partition" >&2; return 1;; esac
    if ! volume=$(find_ubi "$mtd"); then
        ubiattach -m "$mtd" || return
        volume=$(find_ubi "$mtd") || return
    fi
    test "$(cat "/sys/class/ubi/${volume}_0/name")" = chirpdiag || return
    mkdir -p "$kit" || return
    if ! grep -Fq " $kit ubifs ro," /proc/mounts; then
        mount -t ubifs -o ro "$volume:chirpdiag" "$kit" || return
    fi

    stock=/oem/usr/ko/rknpu.ko
    compatible=$kit/rknpu098.ko
    # S21appinit starts RkLunch asynchronously. Its stock driver may load
    # after this init script has already mounted the diagnostic volume.
    attempts=0
    while [ ! -r /sys/module/rknpu/version ]; do
        if [ "$attempts" -ge 30 ]; then
            echo "BSP did not load the stock RKNPU driver" >&2
            return 1
        fi
        sleep 1
        attempts=$((attempts + 1))
    done
    if [ "$attempts" -gt 0 ]; then echo "BSP RKNPU ready after ${attempts}s"; fi
    test "$(uname -r)" = 5.10.160 || return
    test "$(awk '/^CmaTotal:/ { print $2 }' /proc/meminfo)" = 36864 || return
    test "$(sha256sum "$stock" | cut -d' ' -f1)" = cdfd1efdad4894c4921e350a9bb26f60c0be2487fe2037294512eb28f5eb7b52 || return
    test "$(sha256sum "$compatible" | cut -d' ' -f1)" = 30cb76a6e23c174589d603e0be98999e15826d80c664d8aaec8d8f91abc3c8ee || return
    case "$(cat /sys/module/rknpu/version)" in
        0.9.8) ;;
        0.9.2)
            rmmod rknpu || return
            if ! insmod "$compatible"; then
                insmod "$stock" || true
                return 1
            fi
            ;;
        *) echo "Unexpected RKNPU version" >&2; return 1;;
    esac
    test "$(cat /sys/module/rknpu/version)" = 0.9.8 || return
    test -r "$kit/model.rknn" || return
    test -r "$kit/librknnmrt.so" || return
}

release_info() {
    LD_LIBRARY_PATH=$kit "$1" --release-info
}

release_alive() {
    local running
    running=$(cat "$pid" 2>/dev/null) || return 1
    test "$(readlink "/proc/$running/exe" 2>/dev/null)" = "$1"
}

legacy_ready() {
    local running
    running=$(cat "$pid" 2>/dev/null) || return 1
    awk -v pid="$running" '
        $1 == "state:" && $2 == "RUNNING" { active = 1 }
        $1 == "owner_pid" && $3 == pid { owner = 1 }
        END { exit !(active && owner) }
    ' /proc/asound/card0/pcm0c/sub0/status
}

capture_closed() {
    test "$(cat /proc/asound/card0/pcm0c/sub0/hw_params)" = closed
}

stop_release() {
    local service=$1 waited=0
    if release_alive "$service"; then
        start-stop-daemon -K -p "$pid" -x "$service" || true
        while release_alive "$service"; do
            test "$waited" -lt 45 || return 1
            sleep 1
            waited=$((waited + 1))
        done
    fi
}

start_release() {
    local service=$1 model=$2 overlay=$3 panel=$4
    test -d "$field/state" && test -s "$field/ble-address" || return 1
    capture_closed || return 1
    local prealloc=/proc/asound/card0/pcm0c/sub0/prealloc prealloc_kib
    if read -r prealloc_kib < "$prealloc" && test "$prealloc_kib" -lt 64; then
        printf '%s\n' 64 > "$prealloc" || echo 'Could not raise ALSA preallocation' >&2
    fi

    set -- "$service" "$field/state" "$model" --panel-assets "$panel" \
        --ble-address "$(cat "$field/ble-address")" --nand-log "$log" --field-log "$storage/windows.bin" \
        --update-health "$health"
    if test -n "$overlay"; then set -- "$@" --field-overlay "$overlay"; fi
    mkdir -p "$field/debug" || return
    ln -sfn "$log" /run/chirpcanvas-first-board.log || return
    printf 'BOOT_ID %s\n' "$(cat "$boot_id")" >> "$log" || return
    export LD_LIBRARY_PATH="$kit"
    start-stop-daemon -S -b -m -p "$pid" -x /bin/sh -- -c \
        'log=$1; shift; exec "$@" >>"$log" 2>&1' sh "$log" "$@"
}
