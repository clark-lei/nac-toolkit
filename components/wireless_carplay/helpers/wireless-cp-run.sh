#!/bin/sh
# ============================================================================
# NAC UNCHAINED - 02 Wireless Android Auto / CarPlay - wireless-cp-run.sh
# (version 7, 14.12: our own firewall rules for wireless CarPlay while the
# hotspot is up - without the root access of the bench the stock firewall
# lets the iPhone's traffic through only on a cable;
# version 6, 11.12: no restart of mdnsd and the CarPlay service while an
# Android Auto phone of ours is in the hotspot - the Android Auto watcher's
# file /tmp/nacu02-aa-phone; bench 11.12: two such restarts while a phone with
# Android was starting Android Auto, and it stayed on a black screen;
# version 5, 10.12 evening: the NAC's Bluetooth is off while a wireless
# CarPlay session runs, as the Android Auto watcher does for its sessions;
# version 4, 09.12: the limit counts restarts in a row with no session after
# them, the drop is timed after the look, no restart while the iPhone is just
# back on Bluetooth; version 3, 07.12 night: Bonjour and the CarPlay service afresh at every
# hotspot start, a session shorter than the looks is seen too; version 2,
# 07.12: brings a dropped wireless CarPlay session back; version 1, 04.12:
# wireless CarPlay made part of the feature - before, the bench try
# cpw-try.sh version 9 did this by hand)
# Started by nacu-wireless-cp.service; runs as long as the NAC is on.
#
# Wireless CarPlay through the NAC's own hotspot needs three things besides
# our two libraries (libnacu02cpw.so in the media service, libnacu02dipo.so
# in the CarPlay service - both loaded through the shared LD_PRELOAD list):
#  1. the hotspot's name, password, channel and security in the file
#     /tmp/nacu02-cpw.wifi (root only): libnacu02cpw.so gives them to the
#     iPhone over Bluetooth, so that it joins the hotspot. They are read here,
#     on the NAC, from the NAC's own Wi-Fi service (if it does not give them:
#     from the settings file of the running hostapd - never one in the EFS),
#     every time the hotspot comes up. Never printed, never logged - the log
#     holds only how many characters they have;
#  2. the NAC's Bonjour service (mdnsd) and the CarPlay service started afresh
#     for the hotspot: mdnsd is restarted once as soon as the hotspot is up
#     with an address (the CarPlay service restarts with it - it requires
#     mdnsd - and so also loads our libraries as they are now), and again
#     while mdnsd is not in the hotspot's mDNS group (it learns network
#     interfaces only at its own start). Before version 3 only the second:
#     on the bench 07.12 mdnsd was still in the group from an earlier
#     hotspot, nothing was restarted, the CarPlay service kept running from
#     long before, and its first session died after 1.6 s (no answer to the
#     time sync of the receiver, -6722);
#  3. nothing else: the receiver of the CarPlay service does the rest
#     (besides, from version 7, our firewall rules - see below).
# When the hotspot goes down, the Wi-Fi file is removed.
#
# Version 2 - when a session does not come back by itself (bench 07.12,
# journal 5.150-5.153). The CarPlay service calls an iPhone only when its
# Bonjour service newly sees it; after a dropped session the iPhone often
# stays in the hotspot without a new session, and nothing calls it again.
# A restart of mdnsd (the CarPlay service restarts with it, starts afresh and
# looks for the iPhone again) does. So:
#  4. a session dropped (the receiver of the CarPlay service, TCP 7000, had a
#     connection and has none now) and no new one within CP_RECONNECT_WAIT
#     seconds, while a device is in the hotspot: mdnsd is restarted - at most
#     CP_RECONNECT_MAX times (version 4: in a row with no session after them;
#     before, for one hotspot);
#  5. no session at all yet in this hotspot, though a device is in it and the
#     iPhone talks to the NAC over Bluetooth (the Bluetooth copy of
#     ipod-player runs) - for CP_FIRST_WAIT seconds: mdnsd is restarted once
#     for this hotspot.
# Every restart (2, 4, 5): never while a CarPlay session runs (the receiver
# has a connection), at least CP_RESTART_GAP seconds after the one before.
# The log also notes when the Bluetooth talk of the iPhone comes and goes.
#
# Version 3 - a session shorter than the time between two looks is seen too
# (bench 07.12: 3 s, and version 2 saw nothing at all). The Bluetooth talk of
# the iPhone ends when a session starts (the CarPlay service turns it off),
# so when it ends and the receiver has no connection at that look, a session
# came and went: that counts as a drop (4). If the iPhone just left, the
# restarts that follow do no harm - no session runs.
#
# Version 4 (bench 09.12, journal 5.177 and 5.180). The drops come from the
# SDIO bus of the Wi-Fi chip standing still for about 10 s; after each one a
# restart of mdnsd brought the session back - until version 3 had used its 3
# restarts for the whole hotspot and said "left alone" 5 s after the last one.
#  - CP_RECONNECT_MAX now counts restarts IN A ROW with no session after them:
#    every time the receiver has a connection again the count starts afresh.
#    "!! ... left alone" is said no earlier than CP_RESTART_GAP after the last
#    restart (on 09.12 a session came back 10 s after that line).
#  - The drop is timed when the look has ended, not when it began: during the
#    bus stall the look itself stands (iwconfig waits for the chip), and on
#    09.12 the drop was timed 11 s too early, so the restart came 5 s after it.
#  - No restart for a drop while the Bluetooth talk of the iPhone has been
#    there less than CP_BT_GRACE seconds: the iPhone is coming back by itself
#    then. On 09.12 the restart fell 2 s after it came back on Bluetooth, the
#    CarPlay service was down just as the iPhone called it, and no session came.
#
# Version 5 - the NAC's Bluetooth off during a wireless CarPlay session
# (the user, 10.12: as for wireless Android Auto - there the bench showed the
# NAC's Bluetooth on as the cause of the late answers: 61-66 % of them late
# with it on, 4.5 % with it off; Wi-Fi and Bluetooth share the one CSR chip).
# The CarPlay service ends the iPhone's own Bluetooth link as a session starts,
# but the NAC's Bluetooth stays on. Now:
#  - a session of ours = a connection to the receiver (TCP 7000) on one of the
#    hotspot's own addresses (unifi1: its IPv4, or an IPv6 address of it in
#    /proc/net/if_inet6), none on any other link (a cable session runs on
#    usb0), and the iPhone's Bluetooth talk with the NAC is over (the CarPlay
#    service ended it - so switching Bluetooth off cuts nothing in use);
#  - such a session has started: if Bluetooth is on (GetBluetoothStatus), it
#    is switched off (Disable), and /tmp/nacu02-cp-bt-off says so. Off already,
#    or no clear answer: left as it is, and not switched on after the session;
#  - the session has ended: Bluetooth on again (Enable) BT_ON_DELAY seconds
#    later (at most a second more) - unless a session of ours is back by then;
#    a connection on another link (an iPhone on a cable): on again at once;
#    the hotspot down, or the watcher stops: on again at once;
#  - while Bluetooth is off for a session of ours (or due on again), the
#    receiver is looked at every second between the looks, so its end is seen
#    within a second; the Enable is tried 3 times, 10 s apart, then left (said
#    so: the NAC's menu, bt-bench.sh --enable or a restart of the NAC);
#  - a watcher that did not stop cleanly (the file is still there at start):
#    Bluetooth on again at once;
#  - a phone on a cable, or Android Auto: nothing here (the Android Auto
#    watcher has its own rule, with its own file /tmp/nacu02-bt-off).
# BT_OFF=0 in ./config: Bluetooth is left alone - by both watchers.
#
# An Android Auto phone in the hotspot (version 6): the Android Auto watcher
# keeps the empty file /tmp/nacu02-aa-phone while a phone that took its
# connection is in the hotspot (it counts here as a device like the iPhone).
# While it is there, none of the restarts above is made - at the hotspot
# start, for the mDNS group, after a drop, for a first session; they wait,
# and are made once it is gone if they are still due. The log says when it
# comes and goes.
#
# Our firewall rules (version 7; journal 5.213-5.214). The stock firewall
# (/var/oip/iptables, loaded at boot: INPUT and OUTPUT drop by default) lets
# CarPlay through only on usb+ - the DynamicFirewall's Dipo.rules for an
# iPhone on a cable: TCP and UDP, ports 1024-65535 both ways. On the hotspot
# (unifi1) all of that is dropped. The bench never showed it: its root access
# opens INPUT and OUTPUT every 10 s. So while the hotspot is up the watcher
# keeps the same four rules for unifi1 (IPv4; appended - after the stock
# rules, which still drop broken packets and SYN floods first):
#     INPUT  -i unifi1 -p tcp|udp --sport 1024:65535 --dport 1024:65535 -j ACCEPT
#     OUTPUT -o unifi1 -p tcp|udp --sport 1024:65535 --dport 1024:65535 -j ACCEPT
# Bonjour (5353), the receiver (7000), the iPhone's control port and the
# session's other ports are all in that range; DHCP (67, 68) and DNS (53)
# are open in the stock rules already. Checked at every look while the hotspot is
# up (iptables -C) and added again whenever they go missing; removed when the
# hotspot goes down, when the watcher stops, by --clean, and at the first
# look if the hotspot is down then (left by a watcher that did not stop
# cleanly). Not removed when the watcher dies: systemd starts it again in 5 s,
# and a session that runs keeps its way. Only unifi1, and only while it is our
# hotspot (connman never takes unifi1: --nodevice; the NAC's Wi-Fi client is
# unifi0). IPv6 stays closed, as on the bench: the sessions run on IPv4. The
# stock firewall files are never touched.
#
# Settings (./config, read at start): CP_MDNSD_RESTART=1, CP_RESTART_MAX=2,
# CP_RESTART_GAP=30, CP_STEP=5, CP_RECONNECT=1, CP_RECONNECT_WAIT=10,
# CP_RECONNECT_MAX=3, CP_BT_GRACE=10, CP_FIRST_WAIT=60 (0: no restart for a
# first session); BT_OFF=1, BT_ON_DELAY=3 (version 5; shared with the Android
# Auto watcher).
# Log: /tmp/nacu02-wireless-cp.log (states and counts only; kept under 64 KB).
#     sh wireless-cp-run.sh           run (the service does this)
#     sh wireless-cp-run.sh --clean   remove the Wi-Fi file and our firewall rules (stop / DISABLED)
# NACU_ROOT / NACU_TMP / NACU_CP_LOOPS / NACU_CP_NOSLEEP / NACU_CP_EACH /
# NACU_CP_EACH_SUB: only for tests on a PC (with NACU_CP_NOSLEEP the time is the
# looks times CP_STEP, plus the second within the pause between two looks, plus
# the seconds in $NACU_TMP/t-clock if there is such a file; NACU_CP_EACH: a
# program run with the number of each look, before it; NACU_CP_EACH_SUB: one
# run with the look's number and the second, before each look of a second).
# ============================================================================
R=${NACU_ROOT:-}
T=${NACU_TMP:-/tmp}
D=$R/opt/nac-wireless-carplay
WIFI=$T/nacu02-cpw.wifi
LOG=$T/nacu02-wireless-cp.log
LOG_MAX=65536
MDNSD_UNIT=mdnsd.service
BT_DEV=cea_iap_comm         # the device the media service gives the Bluetooth iAP2 talk
WIFIDBUS="--dest=com.contiautomotive.WIFI.MgrService /com/contiautomotive/WIFI/WIFIObject com.contiautomotive.WIFIManager"
LOOPS=${NACU_CP_LOOPS:-0}

CP_MDNSD_RESTART=1
CP_RESTART_MAX=2
CP_RESTART_GAP=30
CP_STEP=5
CP_RECONNECT=1
CP_RECONNECT_WAIT=10
CP_RECONNECT_MAX=3
CP_BT_GRACE=10
CP_FIRST_WAIT=60
BT_OFF=1
BT_ON_DELAY=3
[ -r "$D/config" ] && . "$D/config"
case "$CP_RESTART_MAX" in ''|*[!0-9]*) CP_RESTART_MAX=2 ;; esac
case "$CP_RESTART_GAP" in ''|*[!0-9]*) CP_RESTART_GAP=30 ;; esac
case "$CP_STEP" in ''|*[!0-9]*|0) CP_STEP=5 ;; esac
case "$CP_RECONNECT_WAIT" in ''|*[!0-9]*) CP_RECONNECT_WAIT=10 ;; esac
case "$CP_RECONNECT_MAX" in ''|*[!0-9]*) CP_RECONNECT_MAX=3 ;; esac
case "$CP_BT_GRACE" in ''|*[!0-9]*) CP_BT_GRACE=10 ;; esac
case "$CP_FIRST_WAIT" in ''|*[!0-9]*) CP_FIRST_WAIT=60 ;; esac
[ "$BT_OFF" = 0 ] || BT_OFF=1
case "$BT_ON_DELAY" in ''|*[!0-9]*) BT_ON_DELAY=3 ;; esac
NBMARK=$T/nacu02-cp-bt-off      # Bluetooth is off because this watcher switched it off (version 5)
AAPHONE=$T/nacu02-aa-phone      # an Android Auto phone of ours is in the hotspot (the Android Auto watcher's, version 6)
NB_DEST=com.contiautomotive.Bluetooth.MgrService
NB_OBJ=/com/contiautomotive/Bluetooth/BtObject
NB_IF=com.contiautomotive.Bluetooth.Manager

# ---- our firewall rules for wireless CarPlay on the hotspot (version 7) ----
CFW_SAID=""; CFW_RE=0; CX_GONE=0; CR=""
cfw_rule() {    # 1-4 -> CR: that rule, as the words for iptables after -C / -A / -D
    case "$1" in
    1) CR="INPUT -i unifi1 -p tcp --sport 1024:65535 --dport 1024:65535 -j ACCEPT" ;;
    2) CR="INPUT -i unifi1 -p udp --sport 1024:65535 --dport 1024:65535 -j ACCEPT" ;;
    3) CR="OUTPUT -o unifi1 -p tcp --sport 1024:65535 --dport 1024:65535 -j ACCEPT" ;;
    4) CR="OUTPUT -o unifi1 -p udp --sport 1024:65535 --dport 1024:65535 -j ACCEPT" ;;
    esac
}
cfw_on() {      # add whichever of the four is missing (appended: after the stock rules)
    co_new=0; co_bad=0
    for co_c in 1 2 3 4; do
        cfw_rule $co_c
        # shellcheck disable=SC2086
        iptables -w -C $CR 2>/dev/null && continue
        # shellcheck disable=SC2086
        if iptables -w -A $CR 2>/dev/null; then co_new=$((co_new + 1)); else co_bad=1; fi
    done
    if [ "$co_bad" = 1 ]; then
        [ "$CFW_SAID" = bad ] || log "!! firewall: a rule of ours for wireless CarPlay on the hotspot could not be added (iptables) - without root access the iPhone may not reach the NAC"
        CFW_SAID=bad
    elif [ "$CFW_SAID" != ok ]; then
        CFW_SAID=ok
        log "firewall: our four rules for wireless CarPlay on the hotspot are in place (unifi1, TCP and UDP, ports 1024-65535 both ways; kept as long as the hotspot runs, added again whenever they go missing)"
    elif [ "$co_new" != 0 ]; then
        CFW_RE=$((CFW_RE + 1))
    fi
}
cfw_off() {     # remove ours, every copy (at most 5 of each); CX_GONE: how many went
    CX_GONE=0
    for cx_c in 1 2 3 4; do
        cfw_rule $cx_c; cx_n=0
        # shellcheck disable=SC2086
        while [ "$cx_n" -lt 5 ] && iptables -w -C $CR 2>/dev/null; do
            # shellcheck disable=SC2086
            iptables -w -D $CR 2>/dev/null && CX_GONE=$((CX_GONE + 1))
            cx_n=$((cx_n + 1))
        done
    done
}

if [ "$1" = "--clean" ]; then
    rm -f "$WIFI" "$T/nacu02-cpw.ap" "$T/nacu02-cpw.np"
    cfw_off
    exit 0
fi

log() {
    if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt "$LOG_MAX" ]; then
        tail -n 200 "$LOG" > "$LOG.new" 2>/dev/null && mv -f "$LOG.new" "$LOG"
    fi
    echo "$(date -u '+%H:%M:%S') $*" >> "$LOG"
}
mono() {    # seconds since the NAC started (they never jump as the clock may); a PC test: the looks times CP_STEP
    if [ -n "$NACU_CP_NOSLEEP" ]; then
        mo_o=; { read -r mo_o < "$T/t-clock"; } 2>/dev/null
        case "$mo_o" in ''|*[!0-9]*) mo_o=0 ;; esac
        echo $((n * CP_STEP + NB_SUB + mo_o)); return
    fi
    mo_u=; { read -r mo_u mo_rest < "$R/proc/uptime"; } 2>/dev/null
    mo_u=${mo_u%%.*}
    case "$mo_u" in ''|*[!0-9]*) date +%s ;; *) echo "$mo_u" ;; esac
}
num() {     # METHOD -> the number the Wi-Fi service answers (it gets 2 s)
    dbus-send --system --print-reply --reply-timeout=2000 $WIFIDBUS.$1 2>/dev/null | awk '$1 == "uint32" { print $2; exit }'
}
chan_of() { # FREQUENCY in GHz (2.412) -> channel; nothing if unknown
    awk -v f="$1" 'BEGIN { m = int(f * 1000 + 0.5); if (m == 2484) print 14; else if (m >= 2412 && m <= 2472) print (m - 2407) / 5 }'
}
ap_mode() { # the mode of unifi1 as iwconfig shows it (Master = an access point is up)
    iwconfig unifi1 2>/dev/null | awk '{ s = s " " $0 } END { if (match(s, /Mode[:=][A-Za-z-]+/)) print substr(s, RSTART + 5, RLENGTH - 5) }'
}
ap_chan() { # the channel unifi1 shows now (nothing if unknown)
    ac_f=$(iwconfig unifi1 2>/dev/null | sed -n 's/.*Frequency[:=]\([0-9.]*\) *GHz.*/\1/p' | head -n 1)
    chan_of "${ac_f:-0}"
}
unifi1_ipv4() { ifconfig unifi1 2>/dev/null | grep -q 'inet addr:'; }
mdnsd_on_unifi1() {     # is the Bonjour service in the mDNS group on unifi1? (IPv4 224.0.0.251)
    awk '/^[0-9]/ { dev = $2 } $1 == "FB0000E0" && dev == "unifi1" { f = 1 } END { exit !f }' "$R/proc/net/igmp" 2>/dev/null
}
receiver_conns() {      # connections to the receiver of the CarPlay service (TCP 7000): a session runs
    awk '$1 != "sl" { n = split($2, a, ":"); if (a[n] == "1B58" && $4 == "01") c++ } END { print c + 0 }' "$R/proc/net/tcp" "$R/proc/net/tcp6" 2>/dev/null
}
devices() {             # devices the NAC knows in the hotspot (ARP, complete) - a count only
    awk 'NR > 1 && $3 == "0x2" && $6 == "unifi1" { n++ } END { print n + 0 }' "$R/proc/net/arp" 2>/dev/null || echo 0
}
bt_player() {           # 1 if the Bluetooth copy of ipod-player runs ("-u cea_iap_comm"), else 0
    for bp_d in "$R"/proc/[0-9]*; do
        bp_c=; { read -r bp_c < "$bp_d/comm"; } 2>/dev/null
        [ "$bp_c" = ipod-player ] || continue
        if tr '\000' '\n' < "$bp_d/cmdline" 2>/dev/null | awk -v d="$BT_DEV" 'p == "-u" && $0 == d { f = 1 } { p = $0 } END { exit !f }'; then
            echo 1; return 0
        fi
    done
    echo 0
}
hostapd_conf() {        # the settings file the running hostapd was started with
    for hc_d in "$R"/proc/[0-9]*; do
        hc_c=; { read -r hc_c < "$hc_d/comm"; } 2>/dev/null
        [ "$hc_c" = hostapd ] || continue
        tr '\000' '\n' < "$hc_d/cmdline" 2>/dev/null | grep '\.conf$' | tail -n 1
        return 0
    done
}
wifi_read() {   # writes $WIFI: name, password, channel, security. 0 = written
    umask 077
    dbus-send --system --print-reply --reply-timeout=3000 $WIFIDBUS.ApReadConfig 2>/dev/null |
        awk '$1 == "uint32" { print "u " $2 } $1 == "string" { s = $0; sub(/^[^"]*"/, "", s); sub(/"[^"]*$/, "", s); print "s " s }' \
        > "$T/nacu02-cpw.ap" 2>/dev/null
    # ApReadConfig = (channel, security, password, hidden, ?, name)
    if [ "$(sed -n '3s/^\(.\).*/\1/p' "$T/nacu02-cpw.ap" 2>/dev/null)" = s ] && [ "$(sed -n '6s/^\(.\).*/\1/p' "$T/nacu02-cpw.ap")" = s ]; then
        wr_chan=$(sed -n '1s/^u //p' "$T/nacu02-cpw.ap")
        wr_sec=$(sed -n '2s/^u //p' "$T/nacu02-cpw.ap")
        wr_hid=$(sed -n '4s/^u //p' "$T/nacu02-cpw.ap")
        { sed -n '6s/^s //p' "$T/nacu02-cpw.ap"; sed -n '3s/^s //p' "$T/nacu02-cpw.ap"; } > "$T/nacu02-cpw.np"
        wr_from="the Wi-Fi service"
    else
        wr_conf=$(hostapd_conf)
        case "$wr_conf" in */efs*|*efsBkp*|*.efs*) wr_conf= ;; esac
        if [ -n "$wr_conf" ] && [ -r "$R$wr_conf" ] && grep -q '^ssid=.' "$R$wr_conf"; then
            wr_chan=$(sed -n 's/^channel=\([0-9]*\).*/\1/p' "$R$wr_conf" | head -n 1)
            wr_wpa=$(sed -n 's/^wpa=\([0-9]*\).*/\1/p' "$R$wr_conf" | head -n 1)
            if [ "${wr_wpa:-0}" != 0 ]; then wr_sec=2
            elif grep -q '^wep_key' "$R$wr_conf"; then wr_sec=1
            else wr_sec=0; fi
            wr_hid=$(sed -n 's/^ignore_broadcast_ssid=\([0-9]*\).*/\1/p' "$R$wr_conf" | head -n 1)
            { sed -n 's/^ssid=//p' "$R$wr_conf" | head -n 1; sed -n 's/^wpa_passphrase=//p' "$R$wr_conf" | head -n 1; } > "$T/nacu02-cpw.np"
            wr_from="the settings of the running hostapd"
        else
            rm -f "$T/nacu02-cpw.ap" "$T/nacu02-cpw.np"
            umask 022
            return 1
        fi
    fi
    if [ "${wr_chan:-0}" = 0 ]; then wr_chan=$(ap_chan); fi
    { cat "$T/nacu02-cpw.np"; echo "${wr_chan:-0}"; echo "${wr_sec:-2}"; } > "$WIFI.new" && mv -f "$WIFI.new" "$WIFI"
    chgrp media "$WIFI" 2>/dev/null && chmod 640 "$WIFI" 2>/dev/null || chmod 644 "$WIFI" 2>/dev/null
    rm -f "$T/nacu02-cpw.ap" "$T/nacu02-cpw.np"
    umask 022
    log "hotspot settings written for the iPhone (from $wr_from): name $(sed -n 1p "$WIFI" | awk '{ print length($0) }') characters, password $(sed -n 2p "$WIFI" | awk '{ print length($0) }') characters, channel ${wr_chan:-0}, security ${wr_sec:-2}$([ "${wr_hid:-0}" = 0 ] || echo '; the hotspot is HIDDEN - an iPhone may not find it')"
    return 0
}
gap_ok() {      # may mdnsd be restarted now (CP_RESTART_GAP since the last restart of any kind)?
    [ "$last" = 0 ] || [ $((now - last)) -ge "$CP_RESTART_GAP" ]
}
mdnsd_restart() {       # WHY: restart mdnsd now, log it
    last=$now
    if systemctl restart "$MDNSD_UNIT" > /dev/null 2>&1; then mr_r=done; else mr_r="FAILED (code $?)"; fi
    log "mdnsd restarted $1 (the CarPlay service restarts with it): $mr_r"
}
yesno() { [ "$1" = 1 ] && echo "there" || echo "not there"; }

# ---- the NAC's Bluetooth while a wireless CarPlay session of ours runs (version 5) ----
# ("bt" above is the iPhone's Bluetooth talk with the NAC; "NB" here is the NAC's own Bluetooth)
NB_OURS=0; NB_MINE=0; NB_WAIT=0; NB_ON_AT=""; NB_WHY=""; NB_TRIES=0; NB_SUB=0; NB_A4=""; NB_A6=""
hotspot_addrs() {       # the hotspot's own addresses, in the order /proc/net/tcp* shows them after turning: NB_A4, NB_A6
    ha_4=$(ifconfig unifi1 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p' | head -n 1)
    NB_A4=$(echo "$ha_4" | awk -F. 'NF == 4 { printf "%02X%02X%02X%02X", $1, $2, $3, $4 }')
    NB_A6=$(awk '$6 == "unifi1" { printf "%s ", toupper($1) }' "$R/proc/net/if_inet6" 2>/dev/null)
}
receiver_links() {      # the receiver's connections (TCP 7000, established): "ON-THE-HOTSPOT ELSEWHERE" (the loopback not counted)
    awk -v a4="$NB_A4" -v a6=" $NB_A6" '
        $1 == "sl" { next }
        { n = split($2, a, ":"); if (a[n] != "1B58" || $4 != "01") next
          l = a[1]; w = ""
          # each 32-bit word is shown in the byte order of the processor: turned into the network order
          for (i = 0; i < length(l); i += 8) { g = substr(l, i + 1, 8); w = w substr(g, 7, 2) substr(g, 5, 2) substr(g, 3, 2) substr(g, 1, 2) }
          if (length(w) == 32 && substr(w, 1, 24) == "00000000000000000000FFFF") w = substr(w, 25)
          if (w == "7F000001" || w == "00000000000000000000000000000001") next
          if ((a4 != "" && w == a4) || (length(w) == 32 && index(a6, " " w " "))) h++; else o++ }
        END { print h + 0, o + 0 }' "$R/proc/net/tcp" "$R/proc/net/tcp6" 2>/dev/null
}
nb_call() { DBUS_SYSTEM_BUS_ADDRESS="${DBUS_SYSTEM_BUS_ADDRESS:-unix:path=/run/dbus/system_bus_socket}" dbus-send --system --print-reply --reply-timeout=8000 --dest="$NB_DEST" "$NB_OBJ" "$NB_IF.$1" 2>&1; }
nb_start() {    # a session of ours has started: the NAC's Bluetooth off, if it is on
    if [ -n "$NB_ON_AT" ]; then NB_ON_AT=""; log "Bluetooth stays off: the wireless CarPlay session is back before it was to be switched on again"; fi
    [ "$BT_OFF" = 1 ] || return 0
    [ "$NB_MINE" = 1 ] && return 0
    ns_r=$(nb_call GetBluetoothStatus)
    case "$ns_r" in
    *"boolean true"*) ;;
    *"boolean false"*) log "Bluetooth is off already - left so, and not switched on after the session"; return 0 ;;
    *) log "the Bluetooth manager gave no clear answer - Bluetooth is left as it is during this session"; return 0 ;;
    esac
    # CN NAC btsvc can reject/ignore Disable right after iAP2/BT teardown; retry up to 5 times and verify status becomes false
    ns_try=1
    while [ "$ns_try" -le 5 ]; do
        ns_r=$(nb_call Disable)
        case "$ns_r" in
        *"method return"*)
            sleep 2
            ns_chk=$(nb_call GetBluetoothStatus)
            case "$ns_chk" in
            *"boolean false"*)
                NB_MINE=1; mono > "$NBMARK"
                log "Bluetooth switched off for the wireless CarPlay session (try $ns_try; on again $BT_ON_DELAY s after its end)"
                return 0 ;;
            *)
                log "Bluetooth Disable returned ok on try $ns_try but status is still not false - retrying" ;;
            esac ;;
        *)
            log "Bluetooth Disable failed on try $ns_try ($ns_r) - retrying" ;;
        esac
        ns_try=$((ns_try + 1))
        [ "$ns_try" -le 5 ] && sleep 2
    done
    log "the Bluetooth manager did not switch Bluetooth off after 5 tries - it stays on during this session"
}
nb_due() {      # WHY SECONDS: Bluetooth (if we switched it off) is to be switched on again in so many
    [ "$NB_MINE" = 1 ] || return 0
    NB_WHY=$1; NB_TRIES=0; NB_ON_AT=$(( $(mono) + $2 ))
}
nb_on() {       # WHY: Bluetooth on again now, if we switched it off. 1 = the manager did not do it
    [ "$NB_MINE" = 1 ] || return 0
    no_r=$(nb_call Enable)
    case "$no_r" in *"method return"*) ;; *) return 1 ;; esac
    NB_MINE=0; NB_ON_AT=""; rm -f "$NBMARK"
    log "Bluetooth switched on again ($1)"
}
nb_tick() {     # Bluetooth on again once it is due; 3 tries, 10 s apart
    [ -n "$NB_ON_AT" ] || return 0
    [ "$(mono)" -ge "$NB_ON_AT" ] || return 0
    nb_on "$NB_WHY" && return 0
    NB_TRIES=$((NB_TRIES + 1))
    if [ "$NB_TRIES" -ge 3 ]; then
        NB_ON_AT=""; NB_MINE=0; rm -f "$NBMARK"
        log "!! the Bluetooth manager did not switch Bluetooth on in 3 tries - it stays off: switch it on in the NAC's menu (or with bt-bench.sh --enable; a restart of the NAC does it too)"
    else
        NB_ON_AT=$(( $(mono) + 10 )); log "the Bluetooth manager did not switch Bluetooth on - asked again in 10 s"
    fi
}
nb_look() {     # TALK: is a session of ours running? (TALK 1: the iPhone's Bluetooth talk with the NAC runs)
    [ "$BT_OFF" = 1 ] || [ "$NB_OURS" = 1 ] || return 0
    nl_r=$(receiver_links)
    case "$nl_r" in [0-9]*" "[0-9]*) ;; *) return 0 ;; esac      # no clear answer: nothing changes now
    set -- "$1" $nl_r
    if [ "$2" != 0 ] && [ "$3" = 0 ]; then
        [ "$NB_OURS" = 1 ] && return 0
        if [ "$1" = 1 ]; then
            [ "$NB_WAIT" = 1 ] || { NB_WAIT=1; log "a CarPlay session on the hotspot, but the iPhone still talks to the NAC over Bluetooth - Bluetooth is switched off once that talk has ended"; }
            return 0
        fi
        NB_OURS=1; NB_WAIT=0; nb_start
    else
        NB_WAIT=0
        [ "$NB_OURS" = 1 ] || return 0
        NB_OURS=0
        if [ "$3" != 0 ]; then nb_due "an iPhone is on a cable" 0
        else nb_due "$BT_ON_DELAY s after the end of the wireless CarPlay session" $((BT_ON_DELAY + 1)); fi
        nb_tick
    fi
}
pause() {       # to the next look: CP_STEP seconds; while Bluetooth is off for a session of ours (or due on), the receiver every second
    if [ "$NB_MINE" = 1 ] || [ -n "$NB_ON_AT" ]; then
        pk=1
        while [ "$pk" -lt "$CP_STEP" ] && [ "$STOP" = 0 ]; do
            [ -n "$NACU_CP_NOSLEEP" ] || sleep 1
            NB_SUB=$pk
            [ -n "$NACU_CP_EACH_SUB" ] && "$NACU_CP_EACH_SUB" "$n" "$pk"
            [ "$up" = 1 ] && nb_look "$bt"
            nb_tick
            pk=$((pk + 1))
        done
        [ -n "$NACU_CP_NOSLEEP" ] || sleep 1
        NB_SUB=0
    else
        [ -n "$NACU_CP_NOSLEEP" ] || sleep "$CP_STEP"
    fi
}

STOP=0
trap 'STOP=1' TERM INT
trap '' HUP
log "started (version 7): mdnsd restart at the hotspot start and for its group $([ "$CP_MDNSD_RESTART" = 1 ] && echo "on, at most $CP_RESTART_MAX" || echo off); after a dropped session $([ "$CP_RECONNECT" = 1 ] && echo "on, after $CP_RECONNECT_WAIT s, at most $CP_RECONNECT_MAX in a row with no session after them, not within $CP_BT_GRACE s after the iPhone is back on Bluetooth" || echo off); for a first session $([ "$CP_FIRST_WAIT" != 0 ] && echo "after $CP_FIRST_WAIT s, once" || echo off); restarts at least $CP_RESTART_GAP s apart; a look every $CP_STEP s"
log "Bluetooth: $([ "$BT_OFF" = 1 ] && echo "off while a wireless CarPlay session of ours runs, on again $BT_ON_DELAY s after its end (an iPhone on a cable changes nothing)" || echo "left alone (BT_OFF=0 in the config)")"
up=0; n=0; bt=0
if [ -e "$NBMARK" ]; then NB_MINE=1; nb_due "a watcher that did not stop cleanly had switched it off" 0; nb_tick; fi
while [ "$STOP" = 0 ]; do
    n=$((n + 1))
    [ -n "$NACU_CP_EACH" ] && "$NACU_CP_EACH" "$n"
    nb_tick
    if [ "$(ap_mode)" = Master ] && unifi1_ipv4; then
        if [ "$up" = 0 ]; then
            up=1; have=0; restarts=0; last=0; said_busy=0; said_max=0; said_fail=0; fresh=0
            sess=0; ever=0; drops=0; lost_at=0; rc_n=0; said_nodev=0; first_at=0; first_done=0; bt=0
            bt_at=0; said_grace=0; aa=0
            log "the hotspot is up"
        fi
        # (version 7) our firewall rules for it - before the iPhone gets the hotspot settings and
        # before mdnsd restarts; at every look, added again whenever they go missing
        cfw_on
        if [ "$have" = 0 ]; then
            if wifi_read; then have=1
            elif [ "$said_fail" = 0 ]; then said_fail=1; log "!! the hotspot settings could not be read (neither the Wi-Fi service nor the running hostapd gave them) - asked again at every look"; fi
        fi
        c=$(receiver_conns)
        b=$(bt_player)
        # (version 4) the time once the look has seen everything: while the SDIO bus of the
        # chip stands, iwconfig above waits for it, and a drop seen now happened now
        now=$(mono)
        bt_gone=0
        if [ "$b" != "$bt" ]; then
            if [ "$b" = 0 ]; then bt_gone=1; else bt_at=$now; fi
            bt=$b
            log "the Bluetooth talk of the iPhone (ipod-player of $BT_DEV) is $(yesno "$bt") now"
        fi
        # the receiver's connection (from the authentication on: a session starts or runs): there, gone, back
        if [ "$c" != 0 ]; then
            if [ "$sess" = 0 ]; then
                sess=1; ever=1; said_busy=0
                if [ "$lost_at" != 0 ]; then log "the CarPlay receiver has a connection again, $((now - lost_at)) s after the drop"
                else log "the CarPlay receiver has a connection (a session starts or runs)"; fi
                lost_at=0; said_nodev=0; said_grace=0; rc_n=0    # (version 4) the restarts in a row start afresh
            fi
        elif [ "$sess" = 1 ]; then
            sess=0; drops=$((drops + 1)); lost_at=$now; said_nodev=0; said_grace=0
            log "the CarPlay receiver has lost its connection (drop $drops in this hotspot; devices in the hotspot $(devices), the Bluetooth talk $(yesno "$bt"))$([ "$CP_RECONNECT" = 1 ] && echo " - mdnsd is restarted if no new one comes within $CP_RECONNECT_WAIT s")"
        elif [ "$bt_gone" = 1 ]; then
            # (version 3) the Bluetooth talk ends when a session starts: with no connection seen, a
            # session came and went between two looks - or the iPhone left
            ever=1; drops=$((drops + 1)); lost_at=$now; said_nodev=0; said_grace=0
            log "the Bluetooth talk of the iPhone ended with no CarPlay session seen: a session shorter than the looks that dropped, or the iPhone left (drop $drops in this hotspot; devices in the hotspot $(devices))$([ "$CP_RECONNECT" = 1 ] && echo " - mdnsd is restarted if no session comes within $CP_RECONNECT_WAIT s")"
        fi
        # (version 5) the NAC's Bluetooth: off while a session of ours runs
        hotspot_addrs; nb_look "$b"
        # (version 6) an Android Auto phone of ours in the hotspot: no restart while it is there
        a=0
        if [ "$a" != "$aa" ]; then
            aa=$a
            if [ "$aa" = 1 ]; then log "an Android Auto phone of ours is in the hotspot (the Android Auto watcher's mark) - mdnsd and the CarPlay service are not restarted while it is there"
            else log "no Android Auto phone of ours in the hotspot now - restarts allowed again"; fi
        fi
        # 2. Bonjour and the CarPlay service afresh for this hotspot: once as it comes up (version 3),
        #    and again while mdnsd is not in its mDNS group
        if [ "$CP_MDNSD_RESTART" = 1 ]; then
            why=
            if [ "$fresh" = 0 ]; then why="at the start of the hotspot, so that Bonjour and the CarPlay service begin afresh"
            elif ! mdnsd_on_unifi1; then why="so that it joins the hotspot"; fi
            if [ -z "$why" ]; then
                :
            elif [ "$c" != 0 ]; then
                if [ "$fresh" = 0 ]; then
                    fresh=1; log "a CarPlay session already runs as the hotspot comes up - mdnsd is not restarted for the start"
                else
                    [ "$said_busy" = 1 ] || { said_busy=1; log "mdnsd is not in the hotspot's mDNS group, but a CarPlay session runs - not restarted now"; }
                fi
            elif [ "$aa" = 1 ]; then :      # (version 6) an Android Auto phone of ours: the restart for the start / the group waits until it is gone
            elif [ "$restarts" -ge "$CP_RESTART_MAX" ]; then
                if [ "$fresh" = 0 ]; then fresh=1
                else [ "$said_max" = 1 ] || { said_max=1; log "!! mdnsd is still not in the hotspot's mDNS group after $restarts restart(s) - left alone for this hotspot"; }; fi
            elif gap_ok; then
                restarts=$((restarts + 1)); fresh=1; said_busy=0
                mdnsd_restart "$why (restart $restarts of at most $CP_RESTART_MAX)"
            fi
        fi
        # 4. a dropped session that did not come back
        if [ "$CP_RECONNECT" = 1 ] && [ "$c" = 0 ] && [ "$lost_at" != 0 ] && [ $((now - lost_at)) -ge "$CP_RECONNECT_WAIT" ]; then
            if [ "$rc_n" -ge "$CP_RECONNECT_MAX" ]; then
                # (version 4) only once the last restart has had its time
                if gap_ok; then
                    log "!! no CarPlay session again after $rc_n restart(s) in a row since the last session - left alone until a session comes back"
                    lost_at=0
                fi
            elif [ "$(devices)" = 0 ]; then
                [ "$said_nodev" = 1 ] || { said_nodev=1; log "no device in the hotspot after the drop - nothing restarted while there is none"; }
            elif [ "$bt" = 1 ] && [ $((now - bt_at)) -lt "$CP_BT_GRACE" ]; then
                # (version 4) the iPhone is back on Bluetooth: it is coming back by itself now
                [ "$said_grace" = 1 ] || { said_grace=1; log "the iPhone is back on Bluetooth $((now - bt_at)) s ago - no restart within $CP_BT_GRACE s of that, it may be coming back by itself"; }
            elif [ "$aa" = 1 ]; then :      # (version 6) an Android Auto phone of ours: the restart for the drop waits until it is gone
            elif gap_ok; then
                rc_n=$((rc_n + 1))
                mdnsd_restart "because no CarPlay session came back $((now - lost_at)) s after the drop (devices in the hotspot $(devices), the Bluetooth talk $(yesno "$bt"); restart $rc_n of at most $CP_RECONNECT_MAX in a row with no session) - the CarPlay service looks for the iPhone again"
            fi
        fi
        # 5. no first session though the iPhone is there
        if [ "$CP_FIRST_WAIT" != 0 ] && [ "$ever" = 0 ] && [ "$first_done" = 0 ] && [ "$c" = 0 ]; then
            if [ "$bt" = 1 ] && [ "$(devices)" != 0 ]; then
                [ "$first_at" != 0 ] || first_at=$now
                if [ $((now - first_at)) -ge "$CP_FIRST_WAIT" ] && [ "$aa" = 0 ] && gap_ok; then
                    first_done=1
                    mdnsd_restart "because no CarPlay session came $((now - first_at)) s after the iPhone was in the hotspot and on Bluetooth (once for this hotspot) - the CarPlay service looks for it again"
                fi
            else
                first_at=0
            fi
        fi
    elif [ "$up" = 1 ]; then
        up=0; have=0
        rm -f "$WIFI"; cfw_off
        log "the hotspot is down - the hotspot settings file removed, our firewall rules for it too$([ "$CFW_RE" = 0 ] || echo " (while it was up they had gone missing and were added again $CFW_RE time(s))")"
        CFW_SAID=""; CFW_RE=0
        if [ "$NB_OURS" = 1 ]; then NB_OURS=0; nb_due "the hotspot is down, and with it the wireless CarPlay session" 0; nb_tick; fi
        NB_WAIT=0
    elif [ "$n" = 1 ]; then
        # (version 7) the hotspot is down as the watcher starts: rules of ours left by one that did not stop cleanly go
        cfw_off
        [ "$CX_GONE" = 0 ] || log "firewall: $CX_GONE rule(s) of ours left from before (a watcher that did not stop cleanly) - removed, no hotspot now"
    fi
    [ "$LOOPS" != 0 ] && [ "$n" -ge "$LOOPS" ] && break
    pause
done
if [ "$STOP" = 1 ]; then
    rm -f "$WIFI"; cfw_off; log "stopped - the hotspot settings file removed, our firewall rules too"
    nb_on "the watcher stops" || log "!! the Bluetooth manager did not switch Bluetooth on as the watcher stops - the next start of the watcher tries again"
fi
exit 0
