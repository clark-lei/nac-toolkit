#!/bin/sh
# Boot switch, full-width QML bind-mount, and watchdog for NAC CN Wave 4 Rear Camera Tweaks.
# Modes: boot | guard | undo

set -u
LC_ALL=C
export LC_ALL
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

D=$(cd "$(dirname "$0")" && pwd)
TMPD=${NAC_CAMERA_TMP:-/tmp}
ST="$D/state"
RUN="/run/nacu08"
MARK="$RUN/applied"
FAILF="$RUN/fails"
SWITCH="$TMPD/nacu08-cam"
LOG="$TMPD/nacu08-boot.log"
QML="/media/datastore/ui/HMIApplications/Vehicle/DriveHMILib/qml/DriveHMILib/DRIVE_0158SkinLogic.qml"
OURQML="$D/DRIVE_0158SkinLogic.qml"
OURLIB="$D/libnacu08cam.so"
CAM="ovip-parking-aid.service"
APP="ovip-sys-veh-drive-app.service"
CAMREC="recovery@ovip-parking-aid:6.service"
APPREC="recovery@ovip-sys-veh-drive-app:3.service"
PROBE="/run/systemd/system/$CAM.d/zzz-nac-rear-camera.conf"
GUARD_MAX=3
FAIL_MAX=2
CONFIRM_AT=45
NAMES="on trace shader amount flat rcas hires full fullw mainx panelx panels ext zoom zoomy main panel lines bench pix mirror aas dump full40 full50 pano wins"
MODE=${1:-}

case "$MODE" in
    boot|guard|undo) ;;
    *) echo "usage: sh camera-boot.sh boot | guard | undo" >&2; exit 2 ;;
esac

up() { { read -r up_s up_r < /proc/uptime; } 2>/dev/null || { echo 0; return; }; echo "${up_s%%.*}"; }
say() { echo "$(up) $MODE: $*" >> "$LOG" 2>/dev/null; echo "rear-camera: $*"; }
qml_real() { readlink -f "$QML" 2>/dev/null || echo "$QML"; }
bound() {
    qr=$(qml_real)
    awk -v p1="$QML" -v p2="$qr" '$2 == p1 || $2 == p2 { f = 1 } END { exit !f }' /proc/mounts 2>/dev/null
}

record() {
    mkdir -p "$ST" 2>/dev/null
    { tail -n 29 "$ST/boots.log" 2>/dev/null; echo "$(date '+%F %T') up $(up) s: $*"; } > "$ST/boots.log.new" 2>/dev/null &&
        mv -f "$ST/boots.log.new" "$ST/boots.log" 2>/dev/null
}

set_pending() {
    if [ "$1" = 0 ]; then rm -f "$ST/pending"; else echo "$1" > "$ST/pending"; fi
    sync
}

trip() {
    mkdir -p "$ST" 2>/dev/null
    echo "$(date '+%F %T'): $1" > "$ST/tripped"
    sync
}

svc_pid() {
    sp=$(systemctl show --no-pager -p MainPID "$1" 2>/dev/null | sed -n 's/^MainPID=//p')
    case "$sp" in ''|0|*[!0-9]*) return 0 ;; esac
    [ -d "/proc/$sp" ] && echo "$sp"
}

stamp() {
    systemctl show --no-pager -p InactiveExitTimestampMonotonic "$1" 2>/dev/null | sed -n 's/^InactiveExitTimestampMonotonic=//p'
}

words() {
    tr -d '\r' < "$D/config" 2>/dev/null | sed -n 's/^WORDS="\([^"]*\)"[[:space:]]*$/\1/p' | tail -n 1
}

words_bad() {
    case "$1" in
        '') echo "no WORDS in config"; return 0 ;;
        *[!a-zA-Z0-9=.\ ]*) echo "invalid characters in WORDS"; return 0 ;;
    esac
    [ "${#1}" -le 500 ] || echo "WORDS longer than 500 chars"
}

full_of() {
    set -f
    fo=0
    for fo_w in $1; do
        case "$fo_w" in
            full=*)
                fo_v=${fo_w#full=}
                fo_v=${fo_v%%[!0-9]*}
                fo=0
                case "$fo_v" in *[1-9]*) fo=1 ;; esac
                ;;
        esac
    done
    set +f
    echo "$fo"
}

qml_off() {
    qo_k=0
    qr=$(qml_real)
    while bound && [ "$qo_k" -lt 4 ]; do
        umount "$qr" 2>/dev/null || umount "$QML" 2>/dev/null || umount -l "$qr" 2>/dev/null || umount -l "$QML" 2>/dev/null || true
        qo_k=$((qo_k + 1))
    done
    ! bound
}

if [ "$MODE" = undo ]; then
    rm -f "$SWITCH" "$SWITCH.new" "$TMPD/nacu08-cam-panels" "$TMPD/nacu08-cam-layout" "$TMPD/nacu08-cam-aas" "$MARK"
    qml_off || exit 1
    exit 0
fi

mkdir -p "$TMPD" 2>/dev/null

if [ "$MODE" = boot ]; then
    say "start (pid $$)"

    if [ -e "$D/DISABLED" ]; then
        say "DISABLED - stock"
        record "DISABLED - stock"
        exit 0
    fi
    if [ -e "$ST/tripped" ]; then
        say "!! tripped: $(cat "$ST/tripped" 2>/dev/null) - stock"
        record "tripped - stock"
        exit 0
    fi
    if [ -e "$MARK" ]; then
        say "already applied on this boot"
        exit 0
    fi

    n=$(cat "$ST/pending" 2>/dev/null || echo 0)
    case "$n" in ''|*[!0-9]*) n=0 ;; esac
    if [ "$n" -ge "$GUARD_MAX" ]; then
        trip "$n boots in a row with rear-camera were not confirmed"
        say "!! boot guard tripped at $n unconfirmed boots - stock"
        record "guard tripped ($n) - stock"
        exit 0
    fi

    W=$(words)
    bad=$(words_bad "$W")
    if [ -n "$bad" ]; then
        say "!! $bad ($D/config) - stock"
        record "bad config - stock"
        exit 0
    fi
    FULL=$(full_of "$W")

    late=""
    [ -n "$(svc_pid "$CAM")" ] && late="parkaid"
    [ "$FULL" = 1 ] && [ -n "$(svc_pid "$APP")" ] && late="$late${late:+ and }DriveApplication"
    if [ -n "$late" ]; then
        say "!! $late already running - too late"
        record "too late - stock"
        exit 0
    fi

    fail=
    [ -f "$OURLIB" ] || fail="$fail missing-library"
    if [ "$FULL" = 1 ]; then
        [ -f "$OURQML" ] || fail="$fail missing-our-qml"
        [ -f "$QML" ] || fail="$fail missing-stock-qml"
        bound && fail="$fail qml-already-mounted"
    fi
    if [ -n "$fail" ]; then
        say "!! checks failed:$fail - stock"
        record "checks failed:$fail - stock"
        exit 0
    fi

    set_pending $((n + 1))
    undo() {
        rm -f "$SWITCH" "$SWITCH.new" "$MARK"
        qml_off || return 1
        return 0
    }
    trap 'say "!! signal"; undo; set_pending "$n"; record "signal - stock"; exit 1' TERM INT HUP
    giveup() {
        say "!! $1 - reverting"
        undo
        set_pending "$n"
        record "$1 - stock"
        exit 0
    }

    if [ "$FULL" = 1 ]; then
        mount -o bind "$OURQML" "$QML" || giveup "cannot bind QML"
        bound || giveup "QML mount missing"
        cmp -s "$QML" "$OURQML" || giveup "QML post-mount mismatch"
    fi

    if ! { printf 'on %s\n' "$W" > "$SWITCH.new" && chmod 644 "$SWITCH.new" && mv -f "$SWITCH.new" "$SWITCH"; }; then
        rm -f "$SWITCH.new"
        giveup "cannot write $SWITCH"
    fi

    mkdir -p "$RUN" 2>/dev/null && echo "full=$FULL at $(up) s: on $W" > "$MARK" || giveup "cannot write $MARK"
    trap - TERM INT HUP
    say "applied (full=$FULL)"
    record "applied (full=$FULL; unconfirmed boots: $((n + 1)))"
    exit 0
fi

# ---- guard mode ----------------------------------------------------------------
[ -f "$MARK" ] || exit 0
FULL=0
case "$(cat "$MARK" 2>/dev/null)" in full=1*) FULL=1 ;; esac
SLEEP=${NAC_CAMERA_SLEEP:-1}
say "watching parkaid${FULL:+ and DriveApplication} (pid $$)"

cp=""; ap=""
cq=0; aq=0
cs=""; as=""
fails=0; afails=0; decided=0; told=0

failed() {
    fails=$((fails + 1))
    echo "$fails" > "$FAILF" 2>/dev/null
    say "!! failure $fails of $FAIL_MAX: $1"
    record "failure $fails: $1"
}

while :; do
    U=$(up)
    PRB=0; [ -e "$PROBE" ] && PRB=1

    if [ -z "$cp" ] || [ ! -d "/proc/$cp" ]; then
        cq=$((cq + 1))
        if [ "$cq" -le 15 ] || [ $((cq % 10)) -eq 0 ]; then
            np=$(svc_pid "$CAM")
            if [ -n "$np" ] && [ "$np" != "$cp" ]; then
                ns=$(stamp "$CAMREC")
                case "$ns" in ''|*[!0-9]*) ns=$cs ;; esac
                if [ -z "$cp" ]; then
                    say "parkaid running (pid $np)"
                elif [ "$PRB" = 1 ]; then
                    say "parkaid restarted during probe ($cp -> $np)"
                elif [ -n "$cs" ] && [ "$ns" != "$cs" ]; then
                    failed "parkaid recovered by systemd at $U s ($cp -> $np)"
                fi
                cp=$np; cs=$ns; cq=0
            fi
        fi
    fi

    if [ "$FULL" = 1 ] && { [ -z "$ap" ] || [ ! -d "/proc/$ap" ]; }; then
        aq=$((aq + 1))
        if [ "$aq" -le 15 ] || [ $((aq % 10)) -eq 0 ]; then
            np=$(svc_pid "$APP")
            if [ -n "$np" ] && [ "$np" != "$ap" ]; then
                ns=$(stamp "$APPREC")
                case "$ns" in ''|*[!0-9]*) ns=$as ;; esac
                if [ -z "$ap" ]; then
                    say "DriveApplication running (pid $np)"
                elif [ "$PRB" = 1 ]; then
                    say "DriveApplication restarted during probe ($ap -> $np)"
                elif [ -n "$as" ] && [ "$ns" != "$as" ]; then
                    afails=$((afails + 1))
                    failed "DriveApplication recovered by systemd at $U s ($ap -> $np)"
                fi
                ap=$np; as=$ns; aq=0
            fi
        fi
    fi

    if [ "$fails" -ge "$FAIL_MAX" ]; then
        trip "$fails failures on one boot"
        rm -f "$SWITCH" "$SWITCH.new" "$TMPD/nacu08-cam-panels"
        if [ "$afails" -gt 0 ] && [ "$PRB" = 0 ] && bound; then
            qml_off || true
        fi
        say "!! tripped at $fails failures - switched off"
        record "tripped at $fails failures"
        exit 0
    fi

    if [ "$decided" = 0 ] && [ "$U" -ge "$CONFIRM_AT" ]; then
        if [ "$fails" -gt 0 ]; then
            decided=1
            record "not confirmed: $fails failure(s)"
        elif [ -n "$cp" ] && [ -d "/proc/$cp" ] && { [ "$FULL" = 0 ] || { [ -n "$ap" ] && [ -d "/proc/$ap" ]; }; }; then
            decided=1
            set_pending 0
            say "healthy at $U s (parkaid=$cp${ap:+, drive=$ap})"
            record "confirmed"
        elif [ "$U" -ge 180 ] && [ "$told" = 0 ]; then
            told=1
            say "!! still waiting at $U s"
        fi
    fi
    sleep "$SLEEP"
done
