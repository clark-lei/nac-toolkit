#!/bin/sh
# NAC CN Wave 4 - 11 Wi-Fi Default Route Watcher
# Automatically prefers unifi0 (Wi-Fi client) as default route when connected,
# without unplugging the ATB box (usb0). Restores usb0 default route when Wi-Fi disconnects.

STOP_REQ=0
on_term() {
    STOP_REQ=1
}
trap on_term TERM INT

extract_dev_gw() {
    dev="$1"
    ip -4 addr show dev "$dev" 2>/dev/null | grep -q 'inet ' || return 1
    gw=$(ip route show dev "$dev" 2>/dev/null | awk '
        $1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && !host_gw { host_gw = $1 }
        $1 == "default" && $2 == "via" && $3 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && !def_gw { def_gw = $3 }
        END {
            if (host_gw != "") print host_gw;
            else if (def_gw != "") print def_gw;
        }
    ')
    if [ -n "$gw" ]; then
        printf '%s\n' "$gw"
        return 0
    fi
    return 1
}

get_unifi_gw() {
    extract_dev_gw unifi0
}

get_usb0_gw() {
    ip -4 addr show dev usb0 2>/dev/null | grep -q 'inet ' || return 1
    if ip route show dev usb0 2>/dev/null | awk '$1 == "192.168.193.1" || ($1 == "default" && $2 == "via" && $3 == "192.168.193.1") {f=1} END {exit !f}'; then
        printf '192.168.193.1\n'
        return 0
    fi
    extract_dev_gw usb0
}

ensure_unifi_fw() {
    iptables -C OUTPUT -o unifi0 -m state --state NEW,ESTABLISHED -j ACCEPT 2>/dev/null || \
        iptables -I OUTPUT 1 -o unifi0 -m state --state NEW,ESTABLISHED -j ACCEPT 2>/dev/null || true
    iptables -C INPUT -i unifi0 -m state --state ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || \
        iptables -I INPUT 1 -i unifi0 -m state --state ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || true
}

remove_unifi_fw() {
    iptables -D OUTPUT -o unifi0 -m state --state NEW,ESTABLISHED -j ACCEPT 2>/dev/null || true
    iptables -D INPUT -i unifi0 -m state --state ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || true
}

sync_once() {
    wifi_gw=$(get_unifi_gw 2>/dev/null)
    cur_def=$(ip route show default 2>/dev/null | head -n 1)

    if [ -n "$wifi_gw" ]; then
        ensure_unifi_fw
        case "$cur_def" in
            "default via $wifi_gw dev unifi0"*)
                return 0
                ;;
        esac
        if ip route replace default via "$wifi_gw" dev unifi0 2>/dev/null; then
            :
        fi
    else
        remove_unifi_fw
        usb_gw=$(get_usb0_gw 2>/dev/null)
        if [ -n "$usb_gw" ]; then
            case "$cur_def" in
                "default via $usb_gw dev usb0"*)
                    return 0
                    ;;
            esac
            ip route replace default via "$usb_gw" dev usb0 2>/dev/null || true
        fi
    fi
}

if [ "$1" = "--once" ]; then
    sync_once
    exit 0
fi

if [ "$1" = "--restore" ]; then
    remove_unifi_fw
    usb_gw=$(get_usb0_gw 2>/dev/null)
    [ -n "$usb_gw" ] && ip route replace default via "$usb_gw" dev usb0 2>/dev/null || true
    exit 0
fi

while [ "$STOP_REQ" -eq 0 ]; do
    sync_once
    sleep 2 &
    wait $! 2>/dev/null || true
done

remove_unifi_fw
usb_gw=$(get_usb0_gw 2>/dev/null)
[ -n "$usb_gw" ] && ip route replace default via "$usb_gw" dev usb0 2>/dev/null || true
exit 0
