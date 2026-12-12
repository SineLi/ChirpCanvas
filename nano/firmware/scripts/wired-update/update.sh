#!/bin/sh
set -eu
umask 077
export LC_ALL=C

root=$(dirname "$(readlink -f "$0")")
. "$root/platform.sh"
state=$root/selection
audit=$root/update.log
panel_files='backgrounds.bin bird_index.bin bird_light.bin birds.bin full_clear.bin glyphs.bin hold_phase1.bin hold_phase2.bin hold_phase3.bin ink.bin qr.bin qual_phase1.bin qual_phase2.bin qual_phase3.bin zero.bin'
reserve_kib=512

report() {
    printf 'UPDATE %s\n' "$*"
    printf '%s %s UPDATE %s\n' "$(cat "$boot_id")" "$(cut -d' ' -f1 /proc/uptime)" "$*" >> "$audit"
}

reject() { report "REJECT $*"; return 1; }
regular() { test -f "$1" && test ! -L "$1"; }
hash() { local output; output=$(sha256sum "$1") || return; printf '%s\n' "${output%% *}"; }
counter() {
    case "$1" in ''|0*|*[!0-9]*) return 1;; esac
    test "${#1}" -le 8
}
free_kib() { df -Pk "$payload" | awk 'NR == 2 { print $4 }'; }

release_dir() {
    if test -e "$releases/$1"; then
        printf '%s\n' "$releases/$1"
    else
        printf '%s\n' "$root/releases/$1"
    fi
}

read_state() {
    phase=stable current=legacy previous=legacy candidate=- floor=0 upload_boot=
    if test -e "$state"; then read -r phase current previous candidate floor upload_boot < "$state"; fi
}

save_state() {
    if test "$#" = 5; then
        printf '%s %s %s %s %s\n' "$@" > "$state.new" || return
    else
        printf '%s %s %s %s %s %s\n' "$@" > "$state.new" || return
    fi
    sync || return
    mv -Tf "$state.new" "$state" || return
    sync || return
    read_state
}

check_file() {
    local role=$1 path=$2 line expected
    IFS= read -r line || { reject "missing manifest role $role"; return 1; }
    expected=${line%% *}
    case "$expected" in ''|*[!a-f0-9]*) reject "invalid digest $role"; return 1;; esac
    if test "${#expected}" -ne 64 || test "$line" != "$expected $role"; then
        reject "invalid manifest role $role"
        return 1
    fi
    if ! regular "$path" || test "$(hash "$path")" != "$expected"; then
        reject "payload sha256 $role"
        return 1
    fi
}

verify_signature() {
    local package=$1 manifest=$1/manifest signature=$1/signature
    if ! test -d "$package" || test -L "$package" ||
        ! regular "$manifest" || ! regular "$signature" ||
        ! "$root/verify-signature" "$root/public.pem" "$manifest" "$signature"; then
        reject 'manifest signature'
        return 1
    fi
}

read_header() {
    local floor_check=$1 type target
    IFS= read -r type && IFS= read -r target && IFS= read -r number &&
        IFS= read -r version && IFS= read -r model_mode && IFS= read -r panel_mode &&
        IFS= read -r contract || { reject 'manifest header'; return 1; }
    if test "$type" != CHIRPCANVAS-UPDATE-1 || ! counter "$number"; then
        reject 'manifest format or version'; return 1
    fi
    if test "$target" != "$board_type" || ! board_matches; then
        reject "board type $target"; return 1
    fi
    case "$version" in ''|*[!A-Za-z0-9.-]*) reject 'display version'; return 1;; esac
    if test "${#version}" -gt 7; then reject 'display version length'; return 1; fi
    if ! printf '%s\n' "$contract" | grep -Eq "^[1-9][0-9]{0,4} [1-9][0-9]{0,4} [1-9][0-9]{0,4} [0-9a-f]{64}$"; then
        reject 'release contract'; return 1
    fi
    if test -n "$floor_check" &&
        { test "$number" -le "$floor_check" || test -e "$(release_dir "$number")"; }; then
        reject "release sequence $number is stale or already staged"; return 1
    fi
    case "$model_mode" in full|overlay|base-overlay) ;; *) reject 'model mode'; return 1;; esac
    case "$panel_mode" in package|base) ;; *) reject 'panel mode'; return 1;; esac
}

verify_package() {
    local package=$1 floor_check=${2:-} extra name paths
    verify_signature "$package" || return
    {
        read_header "$floor_check" || return
        case "$model_mode" in
            full) model=$package/model.rknn; overlay=;;
            overlay) model=$base_model; overlay=$package/overlay.pages;;
            base-overlay) model=$base_model; overlay=$base_overlay;;
        esac
        case "$panel_mode" in
            package) panel=$package/panel;;
            base) panel=$base_panel;;
        esac
        if test -L "$panel" || ! test -d "$panel"; then reject 'panel directory'; return 1; fi
        check_file service "$package/service" || return
        check_file labels.json "$package/labels.json" || return
        check_file model.rknn "$model" || return
        if test -n "$overlay"; then check_file overlay.pages "$overlay" || return; fi
        for name in $panel_files; do
            check_file "panel/$name" "$panel/$name" || return
        done
        if IFS= read -r extra; then reject 'extra manifest data'; return 1; fi
    } < "$package/manifest"
    paths=$(
        printf '%s\n' manifest signature service labels.json
        case "$model_mode" in full) echo model.rknn;; overlay) echo overlay.pages;; esac
        if test "$panel_mode" = package; then
            echo panel
            for name in $panel_files; do echo "panel/$name"; done
        fi
    )
    if test "$(printf '%s\n' "$paths" | sort)" != "$(cd "$package" && find . -mindepth 1 | cut -c3- | sort)"; then
        reject 'unexpected package files'; return 1
    fi
    report "VERIFIED version=$version sequence=$number board=$board_type signature=ed25519 manifest=$(hash "$package/manifest") model=$model_mode panel=$panel_mode"
}

wait_for_release() {
    local slot=$1 service=$2 waited=0
    # The daemonizing launcher only confirms the fork. Require fresh health
    # evidence on every boot, including after the release has been committed.
    while test "$waited" -lt 45; do
        if release_alive "$service"; then
            if test "$slot" = legacy; then
                if legacy_ready; then
                    report 'HEALTH sequence=legacy live_pcm=running'
                    return 0
                fi
            elif test -s "$health"; then
                report "HEALTH sequence=$slot $(cat "$health")"
                return 0
            fi
        elif test "$waited" -ge 2; then
            report "START_FAILED sequence=$slot reason=process_exited"
            return 1
        fi
        sleep 1
        waited=$((waited + 1))
    done
    report "START_FAILED sequence=$slot reason=health_timeout"
    return 1
}

boot_release() {
    local slot=$1
    if test "$slot" = legacy; then
        "$legacy_boot" start 9>&- || return
        wait_for_release "$slot" "$legacy_service"
        return
    fi
    local package
    package=$(release_dir "$slot")
    prepare_platform || return
    verify_package "$package" || return
    if test "$number" != "$slot" ||
        test "$(release_info "$package/service")" != "$version $contract"; then
        reject "service contract or slot mismatch sequence=$slot"; return 1
    fi
    if ! release_alive "$package/service"; then
        rm -f "$health" || return
        start_release "$package/service" "$model" "$overlay" "$panel" 9>&- || return
    fi
    wait_for_release "$slot" "$package/service"
}

rollback() {
    local failed=$1
    stop_release "$(release_dir "$failed")/service" || { report "ERROR could not stop sequence=$failed"; return 1; }
    save_state stable "$current" "$previous" - "$floor" || return
    report "ROLLBACK failed=$failed running=$current"
    boot_release "$current"
}

current_service() {
    if test "$current" = legacy; then printf '%s\n' "$legacy_service"
    else printf '%s/service\n' "$(release_dir "$current")"; fi
}

boot_current() {
    if boot_release "$current"; then return 0; fi
    test "$current" != legacy || return 1
    stop_release "$(current_service)" || { report "ERROR could not stop sequence=$current"; return 1; }
    report "FALLBACK failed=$current previous=$previous"
    save_state stable "$previous" legacy - "$floor" || return
    boot_release "$current"
}

resume_after_upload() {
    local reason=$1
    stop_release "$(current_service)" || { report "ERROR could not stop sequence=$current"; return 1; }
    rm -rf -- "$inbox" "$checking" || return
    save_state stable "$current" "$previous" - "$floor" || return
    report "RESUME reason=$reason sequence=$current"
    boot_current
}

stage_upload() {
    if ! test -d "$inbox" || test -L "$inbox" || test -e "$checking"; then
        reject 'upload directory unavailable'; return 1
    fi
    mv -T "$inbox" "$checking" || return
    if ! test "$(free_kib)" -ge "$reserve_kib"; then reject 'insufficient NAND reserve'; return 1; fi
    verify_package "$checking" "$floor" || return
    if test "$number" != "$candidate"; then reject 'release sequence changed during upload'; return 1; fi
    mkdir -p "$releases" || return
    chmod 700 "$checking/service" || return
    sync || return
    mv -T "$checking" "$releases/$number" || return
    save_state pending "$current" "$previous" "$number" "$floor" "$upload_boot" || return
    report "PENDING version=$version sequence=$number reboot_required=1"
}

command=${1:-}
exec 9>"$root/lock"
flock -n 9 || { echo 'UPDATE BUSY'; exit 1; }
read_state
payload=$root
if test -e "$root/use-dedicated-store"; then
    if prepare_update_store; then
        payload=$root/payload
    else
        report 'STORAGE dedicated volume unavailable'
        case "$command" in prepare|begin|apply|discard) exit 1;; esac
    fi
fi
releases=$payload/releases
inbox=$payload/inbox
checking=$payload/checking

case "$command" in
    status)
        printf 'phase=%s current=%s previous=%s candidate=%s floor=%s\n' "$phase" "$current" "$previous" "$candidate" "$floor"
        if test "$current" != legacy; then sed -n '4p' "$(release_dir "$current")/manifest"; else cat "$legacy_version"; fi
        ;;
    prepare)
        requested=${2:-}
        if ! counter "$requested" || test "$phase" != stable || test -e "$inbox" ||
            ! test "$(free_kib)" -ge "$((requested + reserve_kib))"; then
            reject 'upload busy or insufficient storage'
            exit 1
        fi
        mkdir "$inbox"
        printf 'UPLOAD_DIR=%s\n' "$inbox"
        printf '%s\n' UPLOAD_BEGIN=required
        ;;
    begin)
        if test "$phase" != stable || test -e "$checking"; then
            reject 'an update is already in progress'; exit 1
        fi
        verify_signature "$inbox"
        read_header "$floor" < "$inbox/manifest"
        this_boot=$(cat "$boot_id")
        save_state receiving "$current" "$previous" "$number" "$floor" "$this_boot"
        if ! stop_release "$(current_service)" || ! capture_closed; then
            report "ERROR could not stop capture for sequence=$number"
            exit 1
        fi
        report "PAUSED current=$current candidate=$candidate"
        ;;
    cancel)
        case "$phase" in
            receiving) resume_after_upload cancelled;;
            stable) rm -rf -- "$inbox" "$checking";;
            *) reject 'release already staged or starting'; exit 1;;
        esac
        ;;
    apply)
        if test "$phase" != receiving; then reject 'call begin before transferring the payload'; exit 1; fi
        if ! stage_upload; then resume_after_upload apply_failed; exit 1; fi
        ;;
    start)
        case "$phase" in
            receiving) resume_after_upload interrupted;;
            pending)
                if test "$upload_boot" = "$(cat "$boot_id")" || release_alive "$(current_service)"; then
                    report 'PENDING waiting for reboot'; exit 0
                fi
                save_state trying "$current" "$previous" "$candidate" "$floor"
                if boot_release "$candidate"; then
                    save_state stable "$candidate" "$current" - "$candidate"
                    report "COMMIT version=$version sequence=$current previous=$previous"
                else
                    rollback "$candidate"
                fi
                ;;
            trying) rollback "$candidate";;
            stable) boot_current;;
        esac
        ;;
    stop)
        if test "$phase" = trying; then stop_release "$(release_dir "$candidate")/service"; fi
        if test "$current" = legacy; then "$legacy_boot" stop 9>&-
        else stop_release "$(release_dir "$current")/service"; fi
        ;;
    discard)
        old=${2:-}
        if ! counter "$old" || test "$phase" != stable ||
            test "$old" = "$current" || test "$old" = "$previous" || ! test -d "$(release_dir "$old")"; then
            reject 'release is protected or missing'; exit 1
        fi
        rm -rf -- "$(release_dir "$old")"
        ;;
    *) echo "Usage: $0 status|prepare KIB|begin|apply|cancel|start|stop|discard SEQUENCE" >&2; exit 2;;
esac
