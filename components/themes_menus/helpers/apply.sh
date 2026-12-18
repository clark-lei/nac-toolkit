#!/bin/sh
# Boot/test applier for NAC CN Wave 4 Themes & Menus (non-destructive bind-mount overlays).
# Modes: boot | undo

set -u
LC_ALL=C
export LC_ALL
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

D=$(cd "$(dirname "$0")" && pwd)
TMPD=${NAC_THEMES_TMP:-/tmp}
ST="$D/state"
COPY="$D/stock/libUniversePlugin_Pixel.so"
PLUGIN="/usr/lib/ovip/Universes/libUniversePlugin_Pixel.so"
QML="/media/datastore/ui/HMIApplications/Settings/qml/SettingsHMILib/SETTINGS_0013SkinLogic.qml"
IMAGES="/media/datastore/ui/HMIResources/Universes/Pixel_hd/assets/images"
ORIGIMG="/run/nacu09/orig-images"
OURIMG="$D/images"
PROBE="FOND_trame_whd.png"
WRAPLOG="$TMPD/nacu09-pixelwrap.log"
GUARD_MAX=3
MODE=${1:-}

case "$MODE" in
    boot|undo) LOG="$TMPD/nac-themes-apply.log" ;;
    *) echo "usage: sh apply.sh boot | undo" >&2; exit 2 ;;
esac

up() { cut -d' ' -f1 /proc/uptime 2>/dev/null; }
say() { echo "$(up) $*" >> "$LOG"; echo "themes-menus: $*"; }
ui_pid() { pidof UIFwkMasterProcess 2>/dev/null; }
mounted() { awk -v m="$1" '$2 == m {found=1; exit} END {exit !found}' /proc/mounts; }
ours() { grep -E 'nac-themes-menus|nacu09|libUniversePlugin_Pixel|SETTINGS_0013SkinLogic|Pixel_hd/assets/images' /proc/mounts 2>/dev/null; }

record() {
    mkdir -p "$ST" 2>/dev/null
    { tail -n 29 "$ST/boots.log" 2>/dev/null; echo "$(date '+%F %T') up $(up) s: $*"; } > "$ST/boots.log.new" 2>/dev/null &&
        mv -f "$ST/boots.log.new" "$ST/boots.log" 2>/dev/null
}

set_pending() {
    if [ "$1" = 0 ]; then rm -f "$ST/pending"; else echo "$1" > "$ST/pending"; fi
    sync
}

undo() {
    for m in "$IMAGES" "$QML" "$PLUGIN" "$ORIGIMG"; do
        k=0
        while mounted "$m" && [ "$k" -lt 4 ]; do
            umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null || true
            k=$((k + 1))
        done
    done
    [ -z "$(ours)" ] && return 0
    return 1
}

if [ "$MODE" = undo ]; then
    undo
    exit $?
fi

mkdir -p "$TMPD" 2>/dev/null
say "start (boot, pid $$)"

if [ -e "$D/DISABLED" ]; then
    say "DISABLED - stock"
    record "DISABLED - stock"
    exit 0
fi

if [ -e "$ST/tripped" ]; then
    say "!! boot guard tripped - stock"
    record "guard: off - stock"
    exit 0
fi

n=$(cat "$ST/pending" 2>/dev/null || echo 0)
case "$n" in ''|*[!0-9]*) n=0 ;; esac
if [ "$n" -ge "$GUARD_MAX" ]; then
    mkdir -p "$ST" 2>/dev/null
    echo "$(date '+%F %T'): $n boots in a row with themes-menus were not confirmed" > "$ST/tripped"
    sync
    say "!! boot guard tripped at $n unconfirmed boots - stock"
    record "guard: tripped ($n) - stock"
    exit 0
fi

p=$(ui_pid)
if [ -n "$p" ]; then
    say "!! UIFwkMasterProcess already running (pid $p) - too late"
    record "too late - stock"
    exit 0
fi

fail=
[ -f "$PLUGIN" ] || fail="$fail missing-plugin"
[ -f "$QML" ] || fail="$fail missing-qml"
[ -f "$COPY" ] || fail="$fail missing-stock-copy"
[ -f "$D/nacu09-pixelwrap.so" ] || fail="$fail missing-wrapper"
[ -f "$D/SETTINGS_0013SkinLogic.qml" ] || fail="$fail missing-our-qml"
[ -f "$OURIMG/ambiance_7/$PROBE" ] || fail="$fail missing-ambiance-7"
[ -f "$OURIMG/ambiance_8/$PROBE" ] || fail="$fail missing-ambiance-8"
{ [ -e "$IMAGES/ambiance_7" ] || [ -e "$IMAGES/ambiance_8" ]; } && fail="$fail stock-has-7-or-8"
[ -n "$(ours)" ] && fail="$fail already-mounted"

if [ -n "$fail" ]; then
    say "!! checks failed:$fail - stock"
    record "checks failed:$fail - stock"
    exit 0
fi

[ -e "$WRAPLOG" ] || { : > "$WRAPLOG" && chmod 666 "$WRAPLOG"; } 2>/dev/null

set_pending $((n + 1))
trap 'say "!! stopped by signal"; undo; set_pending "$n"; record "signal - stock"; exit 1' TERM INT HUP

giveup() {
    say "!! $1 - reverting mounts"
    undo
    set_pending "$n"
    record "$1 - stock"
    exit 0
}

mkdir -p "$ORIGIMG" 2>/dev/null
mount --bind "$IMAGES" "$ORIGIMG" || giveup "cannot bind stock images"
mount --make-private "$ORIGIMG" || giveup "cannot make stock images private"
[ -f "$ORIGIMG/ambiance_1/$PROBE" ] || giveup "private stock images unreadable"

mount -o bind "$D/nacu09-pixelwrap.so" "$PLUGIN" || giveup "cannot bind wrapper"
mount -o bind "$D/SETTINGS_0013SkinLogic.qml" "$QML" || giveup "cannot bind QML"
mount -o bind "$OURIMG" "$IMAGES" || giveup "cannot bind theme images"

if ! cmp -s "$PLUGIN" "$D/nacu09-pixelwrap.so" || ! cmp -s "$QML" "$D/SETTINGS_0013SkinLogic.qml" || [ ! -f "$IMAGES/ambiance_7/$PROBE" ] || [ ! -f "$IMAGES/ambiance_8/$PROBE" ] || [ ! -f "$IMAGES/ambiance_1/$PROBE" ]; then
    giveup "post-mount verification failed"
fi

trap - TERM INT HUP
say "applied (4 mounts active)"
record "applied (unconfirmed boots: $((n + 1)))"
exit 0
