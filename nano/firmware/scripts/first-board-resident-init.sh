#!/bin/sh
# Install as /etc/init.d/S99zzchirpcanvas on the first-board diagnostic image.
set -eu
umask 077

base=${CHIRP_RESIDENT_BASE:-/var/lib/chirpcanvas-first-board}
kit=/tmp/chirpdiag
pid=/run/chirpcanvas-first-board.pid
run_log=/run/chirpcanvas-first-board.log
log=$run_log
nand_log=

find_diagnostic_volume() {
    for path in /sys/class/ubi/ubi*/mtd_num; do
        if [ -r "$path" ] && [ "$(cat "$path")" = "$mtd" ]; then
            path=${path%/mtd_num}
            printf '%s\n' "${path##*/}"
            return
        fi
    done
    return 1
}

start() {
    test -x "$base/service"
    test -d "$base/state"
    if [ -r "$pid" ] && [ "$(readlink "/proc/$(cat "$pid")/exe" || true)" = "$base/service" ]; then
        return
    fi
    mtd=$(awk -F: '$2 ~ /"chirpdiag"$/ { sub(/^mtd/, "", $1); print $1 }' /proc/mtd)
    case "$mtd" in ''|*[!0-9]*) echo "Missing chirpdiag NAND partition" >&2; return 1;; esac
    if ! volume=$(find_diagnostic_volume); then
        ubiattach -m "$mtd"
        volume=$(find_diagnostic_volume)
    fi
    test "$(cat "/sys/class/ubi/${volume}_0/name")" = chirpdiag
    mkdir -p "$kit"
    if ! grep -Fq " $kit ubifs ro," /proc/mounts; then
        mount -t ubifs -o ro "$volume:chirpdiag" "$kit"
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
    test "$(uname -r)" = 5.10.160
    test "$(awk '/^CmaTotal:/ { print $2 }' /proc/meminfo)" = 36864
    test "$(sha256sum "$stock" | cut -d' ' -f1)" = cdfd1efdad4894c4921e350a9bb26f60c0be2487fe2037294512eb28f5eb7b52
    test "$(sha256sum "$compatible" | cut -d' ' -f1)" = 30cb76a6e23c174589d603e0be98999e15826d80c664d8aaec8d8f91abc3c8ee
    case "$(cat /sys/module/rknpu/version)" in
        0.9.8) ;;
        0.9.2)
            rmmod rknpu
            if ! insmod "$compatible"; then
                insmod "$stock"
                return 1
            fi
            ;;
        *) echo "Unexpected RKNPU version" >&2; return 1;;
    esac
    test "$(cat /sys/module/rknpu/version)" = 0.9.8
    test -r "$kit/model.rknn"
    test -r "$kit/librknnmrt.so"

    set -- "$base/service" "$base/state" "$kit/model.rknn"
    if [ -f "$base/enable-fixture" ]; then set -- "$@" --fixture; fi
    if [ -f "$base/threshold-logit" ]; then
        set -- "$@" --threshold-logit "$(cat "$base/threshold-logit")"
    fi
    if [ -n "$nand_log" ]; then set -- "$@" --nand-log "$nand_log"; fi
    display_dir=$base/panel
    for version in panel-v2 panel-v3 panel-v4; do
        if [ -d "$base/$version" ]; then display_dir=$base/$version; fi
    done
    if [ -d "$display_dir" ]; then
        test -s "$base/ble-address"
        set -- "$@" --panel-assets "$display_dir"
    fi
    if [ -s "$base/ble-address" ]; then
        set -- "$@" --ble-address "$(cat "$base/ble-address")"
    fi

    # 200 ms of stereo S24_LE at 32 kHz needs 51,200 DMA bytes (32-bit slots).
    # Size only the capture substream, before the service opens ALSA and initializes RKNPU.
    prealloc=/proc/asound/card0/pcm0c/sub0/prealloc
    if [ -r "$prealloc" ] && read -r prealloc_kib < "$prealloc"; then
        if [ "$prealloc_kib" -lt 64 ] && ! printf '%s\n' 64 > "$prealloc"; then
            echo "Could not raise ALSA capture preallocation; using the available buffer" >&2
        fi
    fi

    export LD_LIBRARY_PATH="$kit"
    start-stop-daemon -S -b -m -p "$pid" -x /bin/sh -- -c \
        'log=$1; shift; exec "$@" >>"$log" 2>&1' sh "$log" "$@"
}

case "${1:-}" in
    start)
        if [ -f "$base/enable-nand-debug" ]; then
            mkdir -p "$base/debug"
            nand_log="$base/debug/resident.log"
            # Retain the previous volatile log on a manual start during upgrade.
            if [ -f "$run_log" ] && [ ! -L "$run_log" ]; then
                mv "$run_log" "$run_log.pre-nand"
            fi
            ln -sfn "$nand_log" "$run_log"
            log=$nand_log
        fi
        {
            printf 'BOOT_ID %s\n' "$(cat /proc/sys/kernel/random/boot_id)"
            cat "$base/version"
            start
        } >> "$log" 2>&1
        ;;
    stop)
        if [ -r "$pid" ] && [ "$(readlink "/proc/$(cat "$pid")/exe" || true)" = "$base/service" ]; then
            start-stop-daemon -K -p "$pid" -x "$base/service"
        fi
        ;;
    *) echo "Usage: $0 start|stop" >&2; exit 2;;
esac
