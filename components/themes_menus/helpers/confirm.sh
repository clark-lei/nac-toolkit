#!/bin/sh
# Boot guard confirmation for nac-themes-menus.service (clears pending boot count once UI master survives 45 s).

set -u
LC_ALL=C
export LC_ALL

D=$(cd "$(dirname "$0")" && pwd)
TMPD=${NAC_THEMES_TMP:-/tmp}
ST="$D/state"
CONFIRM_AT=45
LOG="$TMPD/nac-themes-apply.log"

up() { cut -d' ' -f1 /proc/uptime 2>/dev/null | cut -d. -f1; }
say() { echo "$(up) confirm: $*" >> "$LOG"; echo "themes-menus: confirm: $*"; }
ours() { grep -E 'nac-themes-menus|libUniversePlugin_Pixel|SETTINGS_0013SkinLogic|Pixel_hd/assets/images' /proc/mounts 2>/dev/null; }
record() {
    mkdir -p "$ST" 2>/dev/null
    { tail -n 29 "$ST/boots.log" 2>/dev/null; echo "$(date '+%F %T') up $(up) s: $*"; } > "$ST/boots.log.new" 2>/dev/null &&
        mv -f "$ST/boots.log.new" "$ST/boots.log" 2>/dev/null
}

[ -d "$ST" ] || exit 0
[ -n "$(ours)" ] || exit 0
[ -e "$ST/pending" ] || exit 0

k=0
while [ "$(up)" -lt "$CONFIRM_AT" ] 2>/dev/null && [ "$k" -lt 200 ]; do
    sleep "${NAC_THEMES_SLEEP:-5}"
    k=$((k + 1))
done

p=$(pidof UIFwkMasterProcess 2>/dev/null)
if [ -z "$p" ]; then
    say "!! no UIFwkMasterProcess at $(up) s - boot not confirmed"
    record "not confirmed"
    exit 0
fi

rm -f "$ST/pending"
sync
say "confirmed healthy at $(up) s (UIFwkMasterProcess pid ${p%% *})"
record "confirmed"
exit 0
