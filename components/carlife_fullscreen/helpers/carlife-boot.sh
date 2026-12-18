#!/bin/sh
# Runtime mode controller for NAC CN Wave 4 (41.02.65.42 / 41.03.05.22) Baidu CarLife (04).
# Compatible with BusyBox ash / POSIX /bin/sh.

set -u
LC_ALL=C
export LC_ALL
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

T=${NACU_TMP:-/tmp}
REQ04="$T/nacu04-carlife-panels"
TEST_MODE_FILE="$T/nac-carlife-mode"
OPT_DIR="/opt/nac-carlife-fullscreen"
OPT_CFG="$OPT_DIR/config"
OPT_MODE_FILE="$OPT_DIR/mode"
RUN_DIR="/run/nac-carlife"

LIB_AL="/usr/lib/ovip/Conn/libCarLifeAL.so.1.0.0"
LIB_HMI="/usr/share/ovip/CarLifeHMILib/libCarLifeHMILib.so.1.0.0"
SIDEBAR_AWK="/opt/nac-carplay-fullscreen/sidebar-state.awk"
SIDEBAR_SVC="nac-carplay-sidebar-picking.service"

# Patched 1920x720 HMI hashes (41.02.65.42 and 41.03.05.22)
HMI_FS_4102="b73d05ec212faf7fd96eb2dbd14cfac9f8539056d3e17d2af03c255f7b9b4dbe"
HMI_FS_4103="32b4375b326bf68c54ff3d475d9662d9c44984b5f19d7ed7af497bfa193f523d"

is_mounted_exact() {
    awk -v m="$1" '$2 == m {found=1; exit} END {exit !found}' /proc/mounts
}

unmount_run_overlays() {
    if [ -f "$RUN_DIR/al.mounted" ] && is_mounted_exact "$LIB_AL"; then
        umount "$LIB_AL" 2>/dev/null || umount -l "$LIB_AL" 2>/dev/null || true
    fi
    if [ -f "$RUN_DIR/hmi.mounted" ] && is_mounted_exact "$LIB_HMI"; then
        umount "$LIB_HMI" 2>/dev/null || umount -l "$LIB_HMI" 2>/dev/null || true
    fi
    if [ -f "$RUN_DIR/awk.mounted" ] && is_mounted_exact "$SIDEBAR_AWK"; then
        umount "$SIDEBAR_AWK" 2>/dev/null || umount -l "$SIDEBAR_AWK" 2>/dev/null || true
        if systemctl is-active "$SIDEBAR_SVC" >/dev/null 2>&1; then
            systemctl restart "$SIDEBAR_SVC" 2>/dev/null || true
        fi
    fi
    rm -rf "$RUN_DIR"
}

read_mode_from_file() {
    f="$1"
    [ -r "$f" ] || return 1
    m=$(sed -n 's/^[[:space:]]*CARLIFE_MODE[[:space:]]*=[[:space:]]*\([^[:space:]#]*\).*/\1/p' "$f" | head -n 1)
    case "$m" in
        fullscreen|hd)
            echo "$m"
            return 0
            ;;
    esac
    return 1
}

resolve_mode() {
    for f in "$TEST_MODE_FILE" "$OPT_MODE_FILE" "$OPT_CFG"; do
        m=$(read_mode_from_file "$f" 2>/dev/null || true)
        if [ -n "$m" ]; then
            echo "$m"
            return 0
        fi
    done
    echo "fullscreen"
}

write_hex4() {
    file="$1"
    off="$2"
    oct="$3"
    printf "$oct" | dd of="$file" bs=1 count=4 seek="$off" conv=notrunc 2>/dev/null
}

apply_hd_overlays() {
    mkdir -p "$RUN_DIR" || return 1

    # Always prepare libCarLifeAL in /run/nac-carlife with height=720 (0x2d0) and width=1280 (0x500).
    cp -p "$LIB_AL" "$RUN_DIR/libCarLifeAL.so.1.0.0" || return 1
    write_hex4 "$RUN_DIR/libCarLifeAL.so.1.0.0" 638596 '\055\176\240\343' || return 1
    write_hex4 "$RUN_DIR/libCarLifeAL.so.1.0.0" 638612 '\005\274\240\343' || return 1
    mount --bind "$RUN_DIR/libCarLifeAL.so.1.0.0" "$LIB_AL" || return 1
    : > "$RUN_DIR/al.mounted"

    # If on-flash libCarLifeHMILib was patched to 1920x720, restore stock (x=r5, w=w+r9+1) in RAM for 1280x720 centered view.
    if [ -f "$LIB_HMI" ]; then
        hmi_sha=$(sha256sum "$LIB_HMI" | awk '{print $1}')
        hmi_w=""
        hmi_x=""
        case "$hmi_sha" in
            "$HMI_FS_4102") hmi_w=76972; hmi_x=77132 ;;
            "$HMI_FS_4103") hmi_w=76988; hmi_x=77148 ;;
        esac
        if [ -n "$hmi_w" ]; then
            cp -p "$LIB_HMI" "$RUN_DIR/libCarLifeHMILib.so.1.0.0" || return 1
            write_hex4 "$RUN_DIR/libCarLifeHMILib.so.1.0.0" "$hmi_w" '\001\240\211\342' || return 1
            write_hex4 "$RUN_DIR/libCarLifeHMILib.so.1.0.0" "$hmi_x" '\005\060\240\341' || return 1
            mount --bind "$RUN_DIR/libCarLifeHMILib.so.1.0.0" "$LIB_HMI" || return 1
            : > "$RUN_DIR/hmi.mounted"
        fi
    fi
}

bridge_legacy_sidebar_picking() {
    # Only bridge if legacy 01 sidebar-picking is installed WITHOUT 03 projection-watch.sh.
    [ -f /opt/nac-true-fullscreen/projection-watch.sh ] && return 0
    [ -f /tmp/nac-true-fullscreen-test/opt/nac-true-fullscreen/projection-watch.sh ] && return 0
    [ -f "$SIDEBAR_AWK" ] || return 0
    grep -q 'INTERNET_4033' "$SIDEBAR_AWK" 2>/dev/null && return 0

    mkdir -p "$RUN_DIR" || return 0
    sed 's/INTERNET_0008/(INTERNET_0008|INTERNET_4033)/g' "$SIDEBAR_AWK" > "$RUN_DIR/sidebar-state.awk" || return 0
    chmod 644 "$RUN_DIR/sidebar-state.awk" 2>/dev/null || true
    if mount --bind "$RUN_DIR/sidebar-state.awk" "$SIDEBAR_AWK" 2>/dev/null; then
        : > "$RUN_DIR/awk.mounted"
        if systemctl is-active "$SIDEBAR_SVC" >/dev/null 2>&1; then
            systemctl restart "$SIDEBAR_SVC" 2>/dev/null || true
        fi
    fi
}

do_boot() {
    unmount_run_overlays
    mode=$(resolve_mode)
    if [ "$mode" = "hd" ]; then
        rm -f "$REQ04"
        apply_hd_overlays
    else
        echo 1 > "$REQ04.new" && mv -f "$REQ04.new" "$REQ04"
        bridge_legacy_sidebar_picking
    fi
}

do_undo() {
    rm -f "$REQ04"
    unmount_run_overlays
}

case "${1:-}" in
    boot) do_boot ;;
    undo) do_undo ;;
    mode) resolve_mode ;;
    *)
        echo "Usage: $0 {boot|undo|mode}" >&2
        exit 2
        ;;
esac
