#!/bin/sh
# NAC CN Wave 4 (41.02.65.42 / 41.03.05.22) True Fullscreen projection watcher (03-fullscreen, shared with 04-carlife / 08-camera).
# Reads Qt shared memory shm.items.zones.uifwk.ovip and writes /tmp/nacu-projection:
#   1  Projection fills the screen (CarPlay INTERNET_0008, CarLife INTERNET_4033 when /tmp/nacu04-carlife-panels exists,
#      or rear camera 08 claims full-width via /tmp/nacu08-cam-panels) -> hide sidebars & click-through
#   2  NAC menu / non-full rear camera overlays active projection -> show sidebars with NAC background copy
#   0  Otherwise -> restore stock sidebars

T=${NACU_TMP:-/tmp}
FLAG="$T/nacu-projection"
LOG="$T/nacu-projection.log"
ZT="$T/nacu-projection.zt"
REF="$T/nacu-projection.zref"
REQ04="$T/nacu04-carlife-panels"
REQ08="$T/nacu08-cam-panels"
PROC=${NACU_PROC:-/proc}
UPF="$PROC/uptime"
KEYDIR=${NACU_KEYDIR:-/tmp}
MON="$KEYDIR/ovip.uifwk.zones.monitor"
CARPLAY=${NACU_CARPLAY:-1}
MAXLOG=65536
STEP=${NACU_STEP:-200000}
FAST=15
SLOW=5
HOLD=6
MENUOUT=5

log() {
    if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt "$MAXLOG" ]; then
        mv -f "$LOG" "$LOG.1"
    fi
    lg_u=""
    { read -r lg_u lg_r < "$UPF"; } 2>/dev/null
    echo "$(date '+%Y-%m-%d %H:%M:%S') +${lg_u:-?}s $*" >> "$LOG"
}

setflag() {
    echo "$1" > "$FLAG.new" && mv -f "$FLAG.new" "$FLAG"
}

put() {
    st=$1
    setflag "$1"
    log "state $1 ($2)"
}

ZW_PID=""
find_table() {
    ft_f=$(ls "$KEYDIR"/qipc_sharedmemory_shmitemszonesuifwkovip* 2>/dev/null | head -n 1)
    [ -n "$ft_f" ] || return 1
    set -- $(ls -i "$ft_f")
    ft_low=$(printf %04x $(( $1 & 65535 )))
    ft_l=$(grep -H "/SYSV51[0-9a-f][0-9a-f]$ft_low " "$PROC"/[0-9]*/maps 2>/dev/null | head -n 1)
    [ -n "$ft_l" ] || return 1
    ft_m=${ft_l%%/maps:*}
    ZW_PID=${ft_m##*/}
    ft_r=${ft_l#*/maps:}
    ft_r=${ft_r%% *}
    ft_s=${ft_r%-*}
    ft_e=${ft_r#*-}
    ZW_SKIP=$(( 0x$ft_s / 4096 ))
    ZW_PAGES=$(( (0x$ft_e - 0x$ft_s) / 4096 ))
    [ "$ZW_PAGES" -gt 0 ] || { ZW_PID=""; return 1; }
    return 0
}

words() {
    if [ -n "${NACU_OD:-}" ]; then
        od -An -v -tu4 -w4 "$1"
    else
        hexdump -v -e '1/4 "%u\n"' "$1"
    fi
}

AWKPROG='
{ w[NR - 1] = $1 + 0 }
END {
    if (NR < 2) { print "unreadable"; exit }
    n = w[0]
    if (n > 36) n = 36
    if (NR < 2 + n * R) { print "more"; exit }
    top = ""; menu = ""; pop = ""; cam = ""; toppid = 0; poppid = 0; under = 0; camz = 0
    for (i = 0; i < n; i++) {
        b = 2 + i * R
        z = w[b + 5]
        if (z > 2147483647) z -= 4294967296
        s = txt(b + 39, 32)
        if (z == 0) {
            if (top == "") { top = s; toppid = w[b] }
            else if (proj(s)) under = 1
        }
        if (z == 1 && menu == "") menu = s
        if (z == 7 && pop == "") { pop = s; poppid = w[b] }
        if (cam == "" && iscam(s)) { cam = s; camz = z }
    }
    state = 0; pid = 0; why = "zone 0: " (top == "" ? "nothing" : top)
    pic = 0
    if (proj(top)) { pic = 1; pid = toppid }
    else if (pop ~ /^INTERNET_6003/) { pic = 1; pid = poppid; why = why ", CarPlay in " pop }
    if (pic == 1) {
        state = 1; under = 0
        if (menu != "") { state = 2; why = why ", over it " menu }
    }
    camon = 0
    if (cam != "") {
        camon = 1
        if (cam ~ /^DRIVE_0158/) camon = 2
        why = why ", zone " camz ": " cam " (the rear camera)"
    }
    printf "S %d %d %d %d %s\n", state, under, pid, camon, why
}
function proj(s) { return ((cp03 == 1 && s ~ /^INTERNET_0008/) || (cl04 == 1 && s ~ /^INTERNET_4033/)) ? 1 : 0 }
function iscam(s) { return (s ~ /^DRIVE_(0158|0166|0167|3644|3783|0108|0109|0162|0164)/) ? 1 : 0 }
function txt(o, l,   r, k, v, j, c) {
    r = ""
    for (k = 0; k < l; k++) {
        v = w[o + k]
        for (j = 0; j < 4; j++) {
            c = v % 256
            v = int(v / 256)
            if (c == 0) return r
            r = r sprintf("%c", c)
        }
    }
    return r
}'

LPID=""
LOK=0
cp_live() {
    [ "$1" = "$LPID" ] && return $LOK
    LPID=$1
    LOK=0
    if grep -q -e 'libCarPlayAL\.so\.1\.0\.0 (deleted)' -e 'libCarPlayHMILib\.so\.1\.0\.0 (deleted)' -e 'libCarLifeAL\.so\.1\.0\.0 (deleted)' -e 'libCarLifeHMILib\.so\.1\.0\.0 (deleted)' "$PROC/$1/maps" 2>/dev/null; then
        LOK=1
        log "Projection (pid $1) started before its libraries were patched - keeping stock panels until reboot"
    fi
    return $LOK
}

decide() {
    n=$tn; under=$tunder; pid=$tpid; why=$twhy
    if [ "$tcam" != 0 ]; then
        if [ "$tcam" = 2 ] && [ "$rq" = 1 ]; then
            n=1; why="$why - full-width rear camera active"
        elif [ "$n" != 0 ] || [ "$under" = 1 ]; then
            n=2; why="$why - showing NAC sidebar backdrop over CarPlay"
        else
            n=0; why="$why - stock sidebars"
        fi
        [ "$tslow" = 1 ] && [ "$n" != "$st" ] && why="$why; safety check"
        want=$n; pend=0; mwait=0
        [ "$n" != "$st" ] && put "$n" "$why"
        return 0
    elif [ "$n" != 0 ] && [ "$pid" != 0 ] && ! cp_live "$pid"; then
        n=0; under=0; why="$why - CarPlay process running stock libraries"
    fi
    [ "$tslow" = 1 ] && [ "$n" != "$st" ] && why="$why; safety check"
    want=$n
    [ "$n" = 2 ] && mwhy=$why
    [ "$n" = 2 ] || mwait=0
    if [ "$n" = 0 ] && [ "$st" != 0 ] && [ "$under" = 1 ]; then
        if [ "$pend" = 0 ]; then
            pend=$HOLD; pwhy="$why, CarPlay still under top screen"
        fi
    elif [ "$n" = 2 ] && [ "$st" = 0 ]; then
        pend=0; mwait=$MENUOUT; put 1 "$why - menu leaving"
    elif [ "$n" = 2 ] && [ "$mwait" -gt 0 ]; then
        pend=0
    else
        pend=0
        [ "$n" != "$st" ] && put "$n" "$why"
    fi
    return 0
}

if [ -z "${NACU_TMP:-}" ]; then
    until grep -q " /tmp tmpfs " /proc/mounts 2>/dev/null; do usleep 100000; done
fi
rm -f "$ZT" "$ZT.new" "$REF"
st=$(cat "$FLAG" 2>/dev/null)
case "$st" in
    1|2) setflag "$st"; log "state $st (watcher started, state preserved)" ;;
    *) st=0; setflag 0; log "state 0 (watcher started)" ;;
esac
trap 'trap "" INT TERM; setflag 0; log "state 0 (watcher stopped)"; exit 0' INT TERM
log "watching UIFramework zone table (CarPlay 1920x720)"

fast=$FAST; slow=0; pend=0; mwait=0; want=$st; RD=1; hadtable=0
rq=0; rq4=0; tok=0; tslow=0
while :; do
    if [ ! -e "$MON" ]; then
        fast=$FAST
    elif [ ! -e "$REF" ] || [ "$MON" -nt "$REF" ] || [ "$REF" -nt "$MON" ]; then
        touch -r "$MON" "$REF" 2>/dev/null
        fast=$FAST
    fi
    if [ -e "$REQ08" ]; then r8=1; else r8=0; fi
    if [ "$r8" != "$rq" ]; then
        rq=$r8
        if [ "$rq" = 1 ]; then log "rear-camera component requests full-width panels hidden"
        else log "rear-camera component released panel hide request"; fi
        if [ "$tok" = 1 ]; then tslow=0; decide; fi
        setflag "$st"
    fi
    if [ -e "$REQ04" ]; then r4=1; else r4=0; fi
    if [ "$r4" != "$rq4" ]; then
        rq4=$r4
        if [ "$rq4" = 1 ]; then log "carlife component enabled full-width panel hiding"
        else log "carlife component disabled full-width panel hiding"; fi
        rm -f "$ZT"; fast=$FAST
    fi
    how=""
    if [ "$fast" -gt 0 ]; then
        fast=$((fast - 1)); how=fast
    else
        slow=$((slow + 1))
        if [ "$slow" -ge "$SLOW" ]; then slow=0; how=slow; fi
    fi
    if [ -n "$how" ]; then
        if [ -z "$ZW_PID" ] || [ ! -r "$PROC/$ZW_PID/mem" ]; then
            if find_table; then
                RD=1; rm -f "$ZT"; hadtable=1
                log "zone table found in pid $ZW_PID ($ZW_PAGES pages)"
            else
                ZW_PID=""; want=0; mwait=0; tok=0
                if [ "$st" != 0 ]; then pend=0; put 0 "no zone table"; fi
                if [ "$hadtable" = 1 ]; then hadtable=0; log "zone table disappeared"; fi
                usleep 500000
                continue
            fi
        fi
        dd if="$PROC/$ZW_PID/mem" bs=4096 skip="$ZW_SKIP" count="$RD" of="$ZT.new" 2>/dev/null
        if [ ! -s "$ZT.new" ]; then
            ZW_PID=""
        elif ! cmp -s "$ZT.new" "$ZT" 2>/dev/null; then
            mv -f "$ZT.new" "$ZT"
            line=$(words "$ZT" | awk -v R=106 -v cp03="$CARPLAY" -v cl04="$rq4" "$AWKPROG")
            case "$line" in
                more) RD=$ZW_PAGES; rm -f "$ZT"; continue ;;
                "S "*)
                    r=${line#S }; tn=${r%% *}
                    r=${r#* }; tunder=${r%% *}
                    r=${r#* }; tpid=${r%% *}
                    r=${r#* }; tcam=${r%% *}
                    twhy=${r#* }; tok=1
                    tslow=0; [ "$how" = slow ] && tslow=1
                    decide
                    ;;
                *) ZW_PID="" ;;
            esac
        fi
    fi
    if [ "$pend" -gt 0 ]; then
        pend=$((pend - 1))
        [ "$pend" = 0 ] && put 0 "$pwhy"
    fi
    if [ "$mwait" -gt 0 ]; then
        mwait=$((mwait - 1))
        [ "$mwait" = 0 ] && [ "$want" = 2 ] && [ "$st" = 1 ] && put 2 "$mwhy - stayed"
    fi
    usleep "$STEP"
done
