#!/bin/sh
# Started by nac-speed-touch.service before wayland.service opens /dev/input/localgestures0.
D=$(cd "$(dirname "$0")" && pwd)
T=${NAC_SPEED_TOUCH_TMP:-/tmp}
FAST_TOUCH=1
HOLD_FRAMES=0
[ -r "$D/config" ] && . "$D/config"
[ -e "$D/DISABLED" ] && exit 0
[ "$FAST_TOUCH" = 1 ] || exit 0
case "$HOLD_FRAMES" in
    [0-9]) ;;
    *) HOLD_FRAMES=0 ;;
esac
exec "$D/nacu05-touchd" --hold-ms $((HOLD_FRAMES * 10)) --log "$T/nacu05-touchd.log"
