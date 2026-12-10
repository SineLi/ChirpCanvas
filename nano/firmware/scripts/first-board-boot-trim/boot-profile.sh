#!/bin/sh
# Run with sh from the staged package. The optional root is for offline fixtures.
set -eu
umask 077

action=${1:-}
case "$action" in
    check|install|rollback) ;;
    *) echo "Usage: sh boot-profile.sh {check|install|rollback} [root]" >&2; exit 2 ;;
esac
root=${2:-/}
root=${root%/}
case "$root" in
    ''|/*) ;;
    *) echo 'The fixture root must be absolute' >&2; exit 2 ;;
esac
package=$(CDPATH='' cd "$(dirname "$0")" && pwd)/candidate
manifest=$package/manifest.txt

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

file_hash() {
    sha256sum "$1" | awk '{ print $1 }'
}

exists() {
    [ -e "$1" ] || [ -L "$1" ]
}

is_original() {
    [ -f "$1" ] && [ ! -L "$1" ] && [ "$(file_hash "$1")" = "$old_hash" ]
}

read_entry() {
    case "$path" in /*|*..*|'') fail "Invalid manifest path: $path" ;; esac
    target=$root/$path
    backup=${target%/*}/.chirpcanvas-boot-trim-${target##*/}.orig
    if exists "$backup"; then
        is_original "$backup" || fail "Unexpected backup: $path"
        saved=1
    else
        saved=0
    fi
    if is_original "$target"; then
        state=original
    elif [ "$saved" -eq 1 ] && [ "$kind" = disable ] && ! exists "$target"; then
        state=disabled
    elif [ "$saved" -eq 1 ] && [ "$kind" = replace ] && [ -f "$target" ] &&
        [ ! -L "$target" ] && [ "$(file_hash "$target")" = "$new_hash" ]; then
        state=trimmed
    else
        fail "Unexpected input or missing original: $path"
    fi
}

preflight() {
    [ -s "$manifest" ] || fail 'Missing profile manifest'
    while read -r kind path old_hash new_hash; do
        if [ "$action:$kind" = rollback:verify ]; then continue; fi
        read_entry
        case "$kind" in
            replace)
                if [ "$action" != rollback ]; then
                    source=$package/$path
                    [ -f "$source" ] && [ "$(file_hash "$source")" = "$new_hash" ] ||
                        fail "Candidate hash mismatch: $path"
                    sh -n "$source" || fail "Invalid shell script: $path"
                fi
                ;;
            disable) [ "$state" != original ] || [ "$saved" -eq 0 ] || fail "Unexpected duplicate: $path" ;;
            verify) [ "$saved" -eq 0 ] || fail "Unexpected backup for preserved file: $path" ;;
            *) fail "Invalid manifest action: $kind" ;;
        esac
        printf '%-8s %-8s /%s\n' "$kind" "$state" "$path"
    done < "$manifest"
}

if [ "$action" = check ]; then
    preflight
    exit 0
fi

lock=$root/run/chirpcanvas-boot-profile.lock
mkdir "$lock" 2>/dev/null || fail "Could not acquire profile lock: $lock"
temp=
cleanup() {
    if [ -n "$temp" ]; then rm -f "$temp"; fi
    rmdir "$lock"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
preflight

install_entry() {
    case "$kind:$state" in
        replace:original)
            if [ "$saved" -eq 0 ]; then
                temp=$(mktemp "$backup.XXXXXX")
                cp -p "$target" "$temp"
                mv -f "$temp" "$backup"
                temp=
                sync
            fi
            temp=$(mktemp "$backup.XXXXXX")
            cp -p "$target" "$temp"
            cat "$package/$path" > "$temp"
            sync
            mv -f "$temp" "$target"
            temp=
            ;;
        disable:original) mv "$target" "$backup" ;;
    esac
}

if [ "$action" = install ]; then
    while read -r kind path old_hash new_hash; do
        if [ "$kind" = verify ]; then continue; fi
        read_entry
        install_entry
    done < "$manifest"
else
    # Reverse install order so the OEM module loader is restored last.
    awk '{ line[NR] = $0 } END { for (i = NR; i > 0; i--) print line[i] }' "$manifest" |
        while read -r kind path old_hash new_hash; do
            if [ "$kind" = verify ]; then continue; fi
            read_entry
            if [ "$saved" -eq 1 ]; then mv -f "$backup" "$target"; fi
        done
fi
sync
printf 'Profile %s complete. Changes take effect at the next boot.\n' "$action"
