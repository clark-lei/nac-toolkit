#!/bin/sh
# Runtime mode controller for NAC CN Wave 4 (41.02.65.42 / 41.03.05.22) Baidu CarLife (04).
# Compatible with BusyBox ash / POSIX /bin/sh.

set -u
LC_ALL=C
export LC_ALL
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

BASE_DIR=$(dirname "$0")
T=${NACU_TMP:-/tmp}
REQ04="$T/nacu04-carlife-panels"
TEST_MODE_FILE="$T/nac-carlife-mode"
OPT_DIR="/opt/nac-carlife-fullscreen"
OPT_CFG="$OPT_DIR/config"
OPT_MODE_FILE="$OPT_DIR/mode"
RUN_DIR="/run/nac-carlife"
WIDE_ENV="/run/nac-carlife-wide.env"

LIB_AL="/usr/lib/ovip/Conn/libCarLifeAL.so.1.0.0"
LIB_HMI="/usr/share/ovip/CarLifeHMILib/libCarLifeHMILib.so.1.0.0"

# Stock and patched (1920x720) libCarLifeAL hashes
AL_41022940_STOCK="64f2448d9e343691ef4b8ab77e6d55027a81d14ecf3b903bfab2c9554a92c53a"
AL_41022940_FS="0a978092472870f1a643d6be3b316e98fa93097cfeb738502a84ec0d2f872e12"
AL_41026540_STOCK="6d18576b65774aaf92ff8e10d6beeda4597c05f55bb82649296871efda87d5e4"
AL_41026540_FS="2f0099382729bced168089093b1d67045820a290eb2a4c5aef13bb2698d9e131"
AL_41026542_STOCK="cf523c13787fe132e37989ee1f0976f6f4994d94cd58a33c7c86ac18d6c4f19d"
AL_41026542_FS="881dbdccfe4e4b545fd72f1cb4ab4cb94e1bab2d72aea7336dcf1fb32c056304"
AL_41030520_STOCK="96f34f8bcf08001db801517c98e8cff00e68c8d1a7ef615ea6abf4458d012de0"
AL_41030520_FS="00c2b8cd9fb425f651c2922c9843aff1a9e5ca6e19f5e5af14e77a4252f29b90"
AL_41030522_STOCK="225b705e1f06ff1902882a7bd9a9e7c3fc68226e8ad649e81229cf7e5b3ad524"
AL_41030522_FS="1b3855dd3aaab1b4600cb56217ba1962b41c66fed86d95ee76e811e7aba6826b"
AL_41030942_STOCK="12fe06e46b90dad7bb675add20567ee725293cb862d9213ae8e46f79ef6586bc"
AL_41030942_FS="d2e6f5a36722794cc130585110d9c2ef1d4d498b15d78e7259b1d9bdde286d7b"

# Patched 1920x720 HMI hashes (41.02.29.40, 41.02.65.42, 41.03.05.20, 41.03.05.22 and 41.03.09.42)
HMI_FS_41022940="00a6c5bab3d1f57e308d7eacf9fbd85047e3524703d67619cdc20acd0f01096f"
HMI_FS_4102="b73d05ec212faf7fd96eb2dbd14cfac9f8539056d3e17d2af03c255f7b9b4dbe"
HMI_FS_41030520="b2d196bfe87fd5d28fd2938b0d50134cc2501494c801a2706cc5206e518a1d9d"
HMI_FS_4103="32b4375b326bf68c54ff3d475d9662d9c44984b5f19d7ed7af497bfa193f523d"
HMI_FS_41030942="f0fba17054888ce5e22c765fa7b50fece211c883009aabbf0ad9359cf7f87d5e"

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
    # NAC BusyBox dd lacks conv=notrunc. Preserve all bytes around the edit.
    patched="$file.new"
    if (
        head -c "$off" "$file" &&
        printf "$oct" &&
        tail -c "+$((off + 5))" "$file"
    ) > "$patched" && [ "$(wc -c < "$patched")" -eq "$(wc -c < "$file")" ]; then
        mv -f "$patched" "$file"
    else
        rm -f "$patched"
        return 1
    fi
}

apply_hd_overlays() {
    mkdir -p "$RUN_DIR" || return 1

    # Prepare libCarLifeAL in /run/nac-carlife with height=720 (0x2d0) and width=1280 (0x500) only for known hashes.
    if [ -f "$LIB_AL" ]; then
        al_sha=$(sha256sum "$LIB_AL" | awk '{print $1}')
        al_h=""
        al_w=""
        case "$al_sha" in
            "$AL_41022940_STOCK"|"$AL_41022940_FS")
                al_h=594728; al_w=594744 ;;
            "$AL_41026540_STOCK"|"$AL_41026540_FS"|"$AL_41026542_STOCK"|"$AL_41026542_FS"|"$AL_41030520_STOCK"|"$AL_41030520_FS"|"$AL_41030522_STOCK"|"$AL_41030522_FS"|"$AL_41030942_STOCK"|"$AL_41030942_FS")
                al_h=638596; al_w=638612 ;;
        esac
        if [ -n "$al_h" ]; then
            cp -p "$LIB_AL" "$RUN_DIR/libCarLifeAL.so.1.0.0" || return 1
            write_hex4 "$RUN_DIR/libCarLifeAL.so.1.0.0" "$al_h" '\055\176\240\343' || return 1
            write_hex4 "$RUN_DIR/libCarLifeAL.so.1.0.0" "$al_w" '\005\274\240\343' || return 1
            mount --bind "$RUN_DIR/libCarLifeAL.so.1.0.0" "$LIB_AL" || return 1
            : > "$RUN_DIR/al.mounted"
        else
            echo "carlife-boot: unknown libCarLifeAL sha256 ($al_sha); skipping AL overlay" >&2
        fi
    fi

    # If on-flash libCarLifeHMILib was patched to 1920x720, restore stock (x=r5, w=w+r9+1) in RAM for 1280x720 centered view.
    if [ -f "$LIB_HMI" ]; then
        hmi_sha=$(sha256sum "$LIB_HMI" | awk '{print $1}')
        hmi_w=""
        hmi_x=""
        case "$hmi_sha" in
            "$HMI_FS_41022940"|"$HMI_FS_4102") hmi_w=76972; hmi_x=77132 ;;
            "$HMI_FS_41030520"|"$HMI_FS_4103"|"$HMI_FS_41030942") hmi_w=76988; hmi_x=77148 ;;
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

do_boot() {
    rm -f "$WIDE_ENV"
    sh "$BASE_DIR/sidebar-runtime.sh" stop || return 1
    unmount_run_overlays
    mode=$(resolve_mode)
    if [ "$mode" = "hd" ]; then
        rm -f "$REQ04"
        apply_hd_overlays
    else
        echo 1 > "$REQ04.new" && mv -f "$REQ04.new" "$REQ04"
        sh "$BASE_DIR/sidebar-runtime.sh" start || return 1
        [ -r "$BASE_DIR/libnac-carlife-wide.so" ] || return 1
        printf 'LD_PRELOAD=%s/libnac-carlife-wide.so\n' "$BASE_DIR" > "$WIDE_ENV.new" &&
            mv -f "$WIDE_ENV.new" "$WIDE_ENV"
    fi
}

do_undo() {
    rm -f "$WIDE_ENV" "$WIDE_ENV.new"
    sh "$BASE_DIR/sidebar-runtime.sh" stop || return 1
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
