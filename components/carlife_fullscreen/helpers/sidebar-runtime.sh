#!/bin/sh
# CarLife owns these bind mounts only while 03 has no sidebar patch loaded.
set -eu
base=$(dirname "$0")
run=${NACU_SIDEBAR_RUN:-/run/nac-carlife-sidebar}
root=${NACU_SIDEBAR_ROOT:-}
tmp=${NACU_TMP:-/tmp}

mounted() {
    awk -v p="$1" '$2 == p { found=1 } END { exit !found }' "${NACU_SIDEBAR_MOUNTS:-/proc/mounts}"
}

stop() {
    if [ -f "$run/pid" ]; then
        read -r pid < "$run/pid"
        if [ -r "/proc/$pid/cmdline" ] &&
            tr '\000' '\n' < "/proc/$pid/cmdline" | grep -Fxq "$base/sidebar-watch.sh"; then
            kill "$pid" 2>/dev/null || true
            while kill -0 "$pid" 2>/dev/null &&
                [ "$(awk '{ print $3 }' "/proc/$pid/stat" 2>/dev/null)" != Z ]; do
                sleep 0.05
            done
        fi
        rm -f "$run/pid" "$tmp/nacu-projection" "$tmp/nacu-projection.zt" "$tmp/nacu-projection.zref"
    fi
    [ -d "$run" ] || return 0
    for marker in "$run"/*.qml; do
        [ -f "$marker" ] || continue
        target=$(cat "$marker")
        if mounted "$target"; then
            umount "$target" || return 1
        fi
        rm -f "$marker"
    done
    rm -rf "$run/files"
    rmdir "$run"
}

start() {
    [ -f "$tmp/nacu04-carlife-panels" ] || return 0
    [ ! -d "$run" ] || return 0
    stock=0
    patched=0
    tab=$(printf '\t')
    while IFS="$tab" read -r rel before after offset; do
        target="$root/$rel"
        got=$(sha256sum "$target")
        case "${got%% *}" in
            "$before") stock=$((stock + 1)) ;;
            "$after") patched=$((patched + 1)) ;;
            *) echo "Unexpected sidebar QML: $target" >&2; return 1 ;;
        esac
    done < "$base/sidebar.tsv"
    # Live 03 owns the patched files and already watches the CarLife request.
    [ "$patched" -ne 4 ] || return 0
    [ "$stock" -eq 4 ] || { echo "Mixed sidebar QML state" >&2; return 1; }
    mkdir "$run" || return 1
    mkdir "$run/files" || { stop; return 1; }
    while IFS="$tab" read -r rel before after offset; do
        target="$root/$rel"
        name=${rel##*/}
        # Record the actual mount point for aliases under /mnt/mmc_ovip.
        target=$(readlink -f "$target")
        payload="$run/files/$name"
        if ! (
            head -c "$offset" "$target" &&
            cat "$base/$name" &&
            tail -c "+$((offset + 1))" "$target"
        ) > "$payload"; then
            stop
            return 1
        fi
        got=$(sha256sum "$payload")
        if [ "${got%% *}" != "$after" ] || mounted "$target" ||
            ! mount --bind "$payload" "$target"; then
            stop
            return 1
        fi
        printf '%s\n' "$target" > "$run/$name"
    done < "$base/sidebar.tsv"
    NACU_CARPLAY=0 /bin/sh "$base/sidebar-watch.sh" </dev/null >/dev/null 2>&1 &
    echo "$!" > "$run/pid"
}

case "${1:-}" in
    start) start ;;
    stop) stop ;;
    *) exit 2 ;;
esac
