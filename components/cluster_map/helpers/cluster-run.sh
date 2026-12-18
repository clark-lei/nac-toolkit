#!/bin/sh
# NAC CN Wave 4 - 06 CarPlay Instrument Cluster runner (cpdecoder | display | init-cp)

set -u
ACTION="${1:-}"
BASE_DIR="${2:-/opt/nac-cluster-map}"
CFG="$BASE_DIR/config"

CLUSTER="cirocco"
SRC_FULL="0,80,800,396"
SRC_WINDOW="120,80,560,342"
FULL_HEIGHT="354"
EXTRA="--popup --src-popup 184,62,432,354"
CARPLAY_CLUSTER_FPS="15"
CARPLAY_MAIN_FPS="25"
CARPLAY_PW="310"
CARPLAY_PH="186"
CARPLAY_NOVIEWS="0"

[ -r "$CFG" ] && . "$CFG"

case "$ACTION" in
    init-cp)
        old_ifs=$IFS
        IFS=,
        # shellcheck disable=SC2086
        set -- $SRC_FULL
        IFS=$old_ifs
        sx="${1:-0}"; sy="${2:-80}"; sw="${3:-800}"; sh="${4:-396}"
        cp_cfg="on sx=$sx sy=$sy sw=$sw sh=$sh fps=${CARPLAY_CLUSTER_FPS:-15}"
        [ -n "${CARPLAY_PW:-}" ] && cp_cfg="$cp_cfg pw=$CARPLAY_PW"
        [ -n "${CARPLAY_PH:-}" ] && cp_cfg="$cp_cfg ph=$CARPLAY_PH"
        [ "${CARPLAY_NOVIEWS:-0}" = "1" ] && cp_cfg="$cp_cfg noviews"
        [ "${CARPLAY_MAIN_FPS:-25}" != "0" ] && cp_cfg="$cp_cfg mfps=${CARPLAY_MAIN_FPS:-25}"
        umask 022
        printf '%s\n' "$cp_cfg" > /tmp/nacu06-cpalt.new && chmod 644 /tmp/nacu06-cpalt.new && mv -f /tmp/nacu06-cpalt.new /tmp/nacu06-cpalt
        : > /tmp/nacu06-cpalt.log
        chmod 666 /tmp/nacu06-cpalt.log
        ;;
    cpdecoder)
        [ -x "$BASE_DIR/nacu06-cpdec" ] || { echo "cluster-run: missing $BASE_DIR/nacu06-cpdec" >&2; sleep 30; exit 1; }
        [ -f /tmp/nacu06-cpdec.log ] && mv -f /tmp/nacu06-cpdec.log /tmp/nacu06-cpdec.log.1 2>/dev/null || true
        umask 000
        exec "$BASE_DIR/nacu06-cpdec" --listen /tmp/nacu06-cp.sock --frame /tmp/nacu06-cluster-frame > /tmp/nacu06-cpdec.log 2>&1
        ;;
    display)
        [ -x "$BASE_DIR/nacu06-clustermap" ] || { echo "cluster-run: missing $BASE_DIR/nacu06-clustermap" >&2; sleep 30; exit 1; }
        while [ ! -e /tmp/window_manager_started ]; do
            usleep 200000
        done
        set -- --seconds 0 --frame-file /tmp/nacu06-cluster-frame --log /tmp/nacu06-clustermap.log
        [ -n "$SRC_FULL" ] && set -- "$@" --src "$SRC_FULL"
        [ -n "$SRC_WINDOW" ] && set -- "$@" --src-window "$SRC_WINDOW"
        [ "${FULL_HEIGHT:-354}" != "354" ] && set -- "$@" --full-height "$FULL_HEIGHT"
        # shellcheck disable=SC2086
        exec "$BASE_DIR/nacu06-clustermap" "$@" $EXTRA
        ;;
    *)
        echo "usage: sh $0 <init-cp|cpdecoder|display> [base_dir]" >&2
        exit 2
        ;;
esac
