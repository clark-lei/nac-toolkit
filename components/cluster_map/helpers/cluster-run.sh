#!/bin/sh
# NAC CN Wave 4 - 06 CarPlay Instrument Cluster runner
# (init-cp | cpdecoder | display)
#
# init-cp       writes /tmp/nacu06-cpalt: tells libnacu06cpalt.so (preloaded
#               into the DIPO service) how to offer the iPhone the cluster
#               screen (crop, fps, physical size).
# This runner must never reload the systemd manager.  The shared
# zz-nacu-preload.conf is rebuilt only by deploy.sh during install / restore,
# outside the systemd start transaction of oip-pi-dipo.service.
# cpdecoder     nacu06-cpdec: H.264 from libnacu06cpalt.so -> frames for the
#               display program.
# display       waits for the window manager, then START_PAUSE seconds (the
#               NAC navigation rebuilds the cluster framebuffer in that
#               window - drawing too early caused hangs), then draws the
#               decoded frames with ./config until the NAC stops.

set -u
ACTION="${1:-}"
BASE_DIR="${2:-/opt/nac-cluster-map}"
CFG="$BASE_DIR/config"

CLUSTER_MAP_ENABLED="1"
CLUSTER="cirocco"
SRC_FULL="0,80,800,396"
SRC_WINDOW="120,80,560,342"
FULL_HEIGHT="354"
EXTRA="--popup --src-popup 184,62,432,354"
CARPLAY_CLUSTER_FPS="15"
CARPLAY_MAIN_FPS="25"
CARPLAY_PW="310"
CARPLAY_PH="186"
CARPLAY_W="800"
CARPLAY_H="480"
CARPLAY_NOVIEWS="0"
CARPLAY_URL=""
START_PAUSE="10"
HIDE_UNMAPPED="1"
ONLY_OFF_SCREEN="0"
CARD_MODE="long"

[ -r "$CFG" ] && . "$CFG"

full_height_ok() {
    case "$1" in ''|0*|*[!0-9]*|????*) return 1 ;; esac
    case "$1" in *[02468]) ;; *) return 1 ;; esac
    [ "$1" -ge 16 ] && [ "$1" -le 480 ]
}

case "$ACTION" in
    init-cp)
        if [ "${CLUSTER_MAP_ENABLED:-1}" = "0" ]; then
            rm -f /tmp/nacu06-cpalt /tmp/nacu06-cpalt.new
            exit 0
        fi
        crop="${CARPLAY_PICTURE:-}"
        old_ifs=$IFS
        IFS=,
        # shellcheck disable=SC2086
        set -- $SRC_FULL
        IFS=$old_ifs
        sx="${1:-0}"; sy="${2:-80}"; sw="${3:-800}"; sh="${4:-396}"
        if [ -n "$crop" ]; then
            cp_cfg="on $crop"
        else
            cp_cfg="on sx=$sx sy=$sy sw=$sw sh=$sh"
        fi
        cp_cfg="$cp_cfg fps=${CARPLAY_CLUSTER_FPS:-15}"
        # w/h are the CarPlay second display's pixel size.  pw/ph are only its
        # physical size.
        [ -n "${CARPLAY_W:-}" ] && cp_cfg="$cp_cfg w=$CARPLAY_W"
        [ -n "${CARPLAY_H:-}" ] && cp_cfg="$cp_cfg h=$CARPLAY_H"
        [ -n "${CARPLAY_PW:-}" ] && cp_cfg="$cp_cfg pw=$CARPLAY_PW"
        [ -n "${CARPLAY_PH:-}" ] && cp_cfg="$cp_cfg ph=$CARPLAY_PH"
        [ "${CARPLAY_NOVIEWS:-0}" = "1" ] && cp_cfg="$cp_cfg noviews"
        [ "${CARPLAY_MAIN_FPS:-25}" != "0" ] && cp_cfg="$cp_cfg mfps=${CARPLAY_MAIN_FPS:-25}"
        [ -n "${CARPLAY_URL:-}" ] && cp_cfg="$cp_cfg url=$CARPLAY_URL"
        umask 022
        printf '%s\n' "$cp_cfg" > /tmp/nacu06-cpalt.new && chmod 644 /tmp/nacu06-cpalt.new && mv -f /tmp/nacu06-cpalt.new /tmp/nacu06-cpalt
        : > /tmp/nacu06-cpalt.log
        chmod 666 /tmp/nacu06-cpalt.log
        ;;
    cpdecoder)
        if [ "${CLUSTER_MAP_ENABLED:-1}" = "0" ]; then
            while :; do sleep 3600; done
        fi
        [ -x "$BASE_DIR/nacu06-cpdec" ] || { echo "cluster-run: missing $BASE_DIR/nacu06-cpdec" >&2; sleep 30; exit 1; }
        [ -f /tmp/nacu06-cpdec.log ] && mv -f /tmp/nacu06-cpdec.log /tmp/nacu06-cpdec.log.1 2>/dev/null || true
        umask 000
        exec "$BASE_DIR/nacu06-cpdec" --listen /tmp/nacu06-cp.sock --frame /tmp/nacu06-cluster-frame > /tmp/nacu06-cpdec.log 2>&1
        ;;
    display)
        if [ "${CLUSTER_MAP_ENABLED:-1}" = "0" ]; then
            rm -f /tmp/nacu06-nomap
            while :; do sleep 3600; done
        fi
        [ -x "$BASE_DIR/nacu06-clustermap" ] || { echo "cluster-run: missing $BASE_DIR/nacu06-clustermap" >&2; sleep 30; exit 1; }
        while [ ! -e /tmp/window_manager_started ]; do
            usleep 200000
        done
        # START_PAUSE: about a second after the window manager says "started"
        # the NAC navigation makes its own window on the cluster and the
        # kernel moves the cluster fb memory; drawing before that drew into
        # memory that was no longer the cluster's (the hangs of older builds).
        case "$START_PAUSE" in ''|*[!0-9]*) START_PAUSE=10 ;; esac
        if [ -r /proc/uptime ] && awk '{exit ($1 >= 60 ? 0 : 1)}' /proc/uptime; then
            [ "$START_PAUSE" -gt 1 ] && START_PAUSE=1
        fi
        p=0
        while [ "$p" -lt "$START_PAUSE" ]; do sleep 1; p=$((p + 1)); done
        frame_file="/tmp/nacu06-cluster-frame"
        set -- --seconds 0 --frame-file "$frame_file" --log /tmp/nacu06-clustermap.log
        [ -n "$SRC_FULL" ] && set -- "$@" --src "$SRC_FULL"
        [ -n "$SRC_WINDOW" ] && set -- "$@" --src-window "$SRC_WINDOW"
        full_height_ok "$FULL_HEIGHT" || FULL_HEIGHT=354
        [ "$FULL_HEIGHT" -eq 354 ] || set -- "$@" --full-height "$FULL_HEIGHT"
        [ "$ONLY_OFF_SCREEN" = 1 ] && set -- "$@" --away
        rm -f /tmp/nacu06-nomap
        [ "$HIDE_UNMAPPED" = 1 ] && set -- "$@" --nomap-flag /tmp/nacu06-nomap
        if [ -x "$BASE_DIR/nacu06-nav-cn" ] && [ "${CN_ETA:-1}" = "1" ]; then
            "$BASE_DIR/nacu06-nav-cn" --card-mode "${CARD_MODE:-long}" > /tmp/nacu06-nav-cn.log 2>&1 &
        fi
        if [ -x "$BASE_DIR/nacu06-dlt-bridge" ]; then
            mkdir -p /tmp/nacu06-bridge-bin && ln -sf "$BASE_DIR/nacu06-dlt-bridge" /tmp/nacu06-bridge-bin/dlt-receive
            export DBUS_SYSTEM_BUS_ADDRESS="${DBUS_SYSTEM_BUS_ADDRESS:-unix:path=/run/dbus/system_bus_socket}"
            export PATH="/tmp/nacu06-bridge-bin:$PATH"
        fi
        # shellcheck disable=SC2086
        exec "$BASE_DIR/nacu06-clustermap" "$@" $EXTRA
        ;;
    *)
        echo "usage: sh $0 <init-cp|cpdecoder|display> [base_dir]" >&2
        exit 2
        ;;
esac
