#!/bin/sh
# NAC CN Wave 4 - 11 Wi-Fi Default Route deploy script
set -u

PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export PATH

SUPPORTED_VERSIONS="NAC_SOC_SYS_41.02.29.40_NAC NAC_SOC_SYS_41.02.35.50_NAC NAC_SOC_SYS_41.02.65.40_NAC NAC_SOC_SYS_41.02.65.42_NAC NAC_SOC_SYS_41.03.05.20_NAC NAC_SOC_SYS_41.03.05.22_NAC NAC_SOC_SYS_41.03.06.16_NAC NAC_SOC_SYS_41.03.09.42_NAC"
SERVICE_NAME="nac-wifi-route.service"
WANTS_SUBDIR="multi-user.target.wants"
OPT_DIR="/opt/nac-wifi-route"
WATCH_SCRIPT="$OPT_DIR/wifi-route-watch.sh"
UNIT_FILE="/etc/systemd/system/$SERVICE_NAME"
WORK_BASE="/tmp/nac-cn-wave4-wifiroute"
TEST_DIR="/tmp/nac-wifi-route-test"
TEST_PID="/tmp/nac-wifi-route-test.pid"
LOCK_DIR="/tmp/nac-cn-wave4-wifiroute.lock"

ACTION=""
STAGE_DIR=""
BACKUP_DIR=""
NO_RESTART=0

usage() {
    cat <<'EOF'
Usage:
  deploy.sh <check|backup|install|restore|test|untest> --stage <dir> [--backup <dir>] [--no-restart]
EOF
    exit 2
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        check|backup|install|restore|test|untest)
            [ -z "$ACTION" ] || usage
            ACTION="$1"
            shift
            ;;
        --stage)
            [ "$#" -ge 2 ] || usage
            STAGE_DIR="$2"
            shift 2
            ;;
        --backup)
            [ "$#" -ge 2 ] || usage
            BACKUP_DIR="$2"
            shift 2
            ;;
        --no-restart)
            NO_RESTART=1
            shift
            ;;
        -h|--help)
            usage
            ;;
        *)
            echo "Unknown argument: $1" >&2
            usage
            ;;
    esac
done

[ -n "$ACTION" ] || usage

die() {
    echo "ERROR: $*" >&2
    exit 1
}

file_sha256() {
    sha256sum "$1" | awk '{print $1}'
}

get_firmware_version() {
    if [ -r /etc/os-release ]; then
        sed -n 's/^VERSION_ID="\?\([^"]*\)"\?$/\1/p' /etc/os-release | head -n 1
    fi
}

get_hardware_id() {
    for p in /sys/class/net/eth0/address /sys/class/net/unifi0/address /etc/machine-id; do
        if [ -r "$p" ]; then
            tr -d ' \t\r\n' < "$p"
            return 0
        fi
    done
    printf 'unknown\n'
}

verify_platform() {
    fw=$(get_firmware_version)
    [ -n "$fw" ] || die "Unable to read VERSION_ID from /etc/os-release"
    for v in $SUPPORTED_VERSIONS; do
        if [ "$fw" = "$v" ]; then
            return 0
        fi
    done
    die "Unsupported firmware version: $fw"
}

require_stage_profile() {
    [ -n "$STAGE_DIR" ] || die "--stage <dir> is required"
    [ -f "$STAGE_DIR/profile.tsv" ] || die "Missing $STAGE_DIR/profile.tsv"
}

mount_mode() {
    mp="$1"
    awk -v mp="$mp" '$1 != "rootfs" && $2 == mp {mode=$4} END {if (mode ~ /(^|,)rw(,|$)/) print "rw"; else if (mode ~ /(^|,)ro(,|$)/) print "ro"; else print "unknown"}' /proc/mounts
}

mount_is_rw() {
    [ "$(mount_mode "$1")" = "rw" ]
}

is_mounted_exact() {
    awk -v mp="$1" '$2 == mp {found=1} END {exit !found}' /proc/mounts
}

acquire_lock() {
    if ! mkdir "$LOCK_DIR" 2>/dev/null; then
        die "Another deployment operation is running ($LOCK_DIR)"
    fi
}

release_lock() {
    rmdir "$LOCK_DIR" 2>/dev/null || true
}

ROOT_REMOUNTED=0
RO_DEFERRED=0

restore_ro_mounts() {
    sync
    if [ "$ROOT_REMOUNTED" -eq 1 ]; then
        if ! mount -o remount,ro / 2>/dev/null; then
            RO_DEFERRED=1
        fi
    fi
}

ensure_rw_for_rel() {
    rel="$1"
    case "$rel" in
        opt/*)
            if ! mount_is_rw /opt; then
                mount -o remount,rw /opt || die "Failed to remount /opt rw"
            fi
            ;;
        *)
            if ! mount_is_rw /; then
                mount -o remount,rw / || die "Failed to remount / rw"
                ROOT_REMOUNTED=1
            fi
            ;;
    esac
}

atomic_install_file() {
    src="$1"
    dst="$2"
    mode="$3"
    dir=$(dirname "$dst")
    mkdir -p "$dir" || die "mkdir failed for $dir"
    tmp=$(mktemp "$dir/.nac-tmp.XXXXXX") || die "mktemp failed in $dir"
    cp "$src" "$tmp" || { rm -f "$tmp"; die "cp failed for $dst"; }
    chmod "$mode" "$tmp" || { rm -f "$tmp"; die "chmod $mode failed for $dst"; }
    cmp -s "$src" "$tmp" || { rm -f "$tmp"; die "Verification cmp failed for $dst"; }
    mv -f "$tmp" "$dst" || { rm -f "$tmp"; die "mv failed for $dst"; }
}

run_check() {
    require_stage_profile
    fw=$(get_firmware_version)
    hwid=$(get_hardware_id)
    installed=0
    pending=0
    mismatch=0
    total=0
    bind_mounts=0

    while IFS="$(printf '\t')" read -r before after mode rel; do
        case "$before" in ""|\#*) continue ;; esac
        total=$((total + 1))
        dst="/$rel"
        if [ -f "$dst" ]; then
            sha=$(file_sha256 "$dst")
            if [ "$sha" = "$after" ]; then
                installed=$((installed + 1))
            elif [ "$sha" = "$before" ]; then
                pending=$((pending + 1))
            else
                mismatch=$((mismatch + 1))
            fi
        else
            if [ "$before" = "absent" ]; then
                pending=$((pending + 1))
            else
                mismatch=$((mismatch + 1))
            fi
        fi
    done < "$STAGE_DIR/profile.tsv"

    if [ -d "$TEST_DIR" ] || [ -f "$TEST_PID" ]; then
        bind_mounts=1
    fi

    svc_enabled=$(systemctl is-enabled "$SERVICE_NAME" 2>/dev/null || echo "disabled")
    svc_active=$(systemctl is-active "$SERVICE_NAME" 2>/dev/null || echo "inactive")
    root_ro=$(mount_mode /)
    mmc_ro=$(mount_mode /mnt/mmc_ovip)

    echo "CHECK_FIRMWARE=$fw"
    echo "CHECK_HARDWARE_ID=$hwid"
    echo "CHECK_TOTAL=$total"
    echo "CHECK_INSTALLED=$installed"
    echo "CHECK_PENDING=$pending"
    echo "CHECK_MISMATCH=$mismatch"
    echo "CHECK_BIND_MOUNTS=$bind_mounts"
    echo "CHECK_SERVICE_ENABLED=$svc_enabled"
    echo "CHECK_SERVICE_ACTIVE=$svc_active"
    echo "CHECK_ROOT_MOUNT=$root_ro"
    echo "CHECK_MMC_MOUNT=$mmc_ro"
}

run_backup() {
    require_stage_profile
    verify_platform

    bdir="$WORK_BASE/backup-staging"
    rm -rf "$bdir"
    mkdir -p "$bdir/files" || die "Failed to create backup staging dir"
    cp "$STAGE_DIR/profile.tsv" "$bdir/profile.tsv"
    get_hardware_id > "$bdir/device-hardware-id"
    if [ -r /etc/ssh/ssh_host_ed25519_key.pub ]; then
        cat /etc/ssh/ssh_host_ed25519_key.pub > "$bdir/device-host-key"
    elif [ -r /etc/ssh/ssh_host_rsa_key.pub ]; then
        cat /etc/ssh/ssh_host_rsa_key.pub > "$bdir/device-host-key"
    else
        echo "unavailable" > "$bdir/device-host-key"
    fi

    : > "$bdir/before.tsv"
    : > "$bdir/before-dir"
    : > "$bdir/before-link"

    while IFS="$(printf '\t')" read -r before after mode rel; do
        [ -n "$rel" ] || continue
        case "$before" in
            \#*) continue ;;
        esac
        dst="/$rel"
        pdir=$(dirname "$dst")
        if [ -d "$pdir" ]; then
            echo "exists	$pdir" >> "$bdir/before-dir"
        else
            echo "absent	$pdir" >> "$bdir/before-dir"
        fi

        if [ -f "$dst" ]; then
            got=$(file_sha256 "$dst")
            printf '%s\t%s\n' "$got" "$rel" >> "$bdir/before.tsv"
            mkdir -p "$bdir/files/$(dirname "$rel")"
            cp -p "$dst" "$bdir/files/$rel" || die "Failed to copy $dst to backup"
        else
            printf 'absent\t%s\n' "$rel" >> "$bdir/before.tsv"
        fi
    done < "$STAGE_DIR/profile.tsv"

    tar -cf "$bdir/backup.tar" -C "$bdir/files" . || die "Failed to pack backup.tar"
    rm -rf "$bdir/files"
    tar -cf - -C "$bdir" . || { rm -rf "$bdir"; die "Failed to pack backup stream"; }
    rm -rf "$bdir"
}

run_install() {
    require_stage_profile
    verify_platform
    acquire_lock
    trap 'restore_ro_mounts; release_lock' EXIT INT TERM

    while IFS="$(printf '\t')" read -r before after mode rel; do
        case "$before" in ""|\#*) continue ;; esac
        src="$STAGE_DIR/files/$rel"
        dst="/$rel"
        [ -f "$src" ] || die "Missing payload file $src"
        ensure_rw_for_rel "$rel"
        atomic_install_file "$src" "$dst" "$mode"
    done < "$STAGE_DIR/profile.tsv"

    ensure_rw_for_rel "etc/dummy"
    mkdir -p "/etc/systemd/system/$WANTS_SUBDIR" || die "mkdir failed for wants dir"
    ln -sf "../$SERVICE_NAME" "/etc/systemd/system/$WANTS_SUBDIR/$SERVICE_NAME" || die "Failed to enable $SERVICE_NAME"

    restore_ro_mounts
    systemctl daemon-reload || true
    if [ "$NO_RESTART" -eq 0 ]; then
        systemctl restart "$SERVICE_NAME" || die "Failed to start $SERVICE_NAME"
    fi
    echo "INSTALL_OK"
}

run_restore() {
    [ -n "$BACKUP_DIR" ] || die "--backup <dir> is required for restore"
    verify_platform
    acquire_lock
    trap 'restore_ro_mounts; release_lock' EXIT INT TERM

    systemctl stop "$SERVICE_NAME" 2>/dev/null || true

    ensure_rw_for_rel "etc/dummy"
    rm -f "/etc/systemd/system/$WANTS_SUBDIR/$SERVICE_NAME" "$UNIT_FILE"
    ensure_rw_for_rel "opt/dummy"
    if [ -x "$WATCH_SCRIPT" ]; then
        sh "$WATCH_SCRIPT" --restore 2>/dev/null || true
    fi
    rm -rf "$OPT_DIR"

    restore_ro_mounts
    systemctl daemon-reload || true
    echo "RESTORE_OK"
}

run_untest() {
    if [ -f "$TEST_PID" ]; then
        pid=$(cat "$TEST_PID" 2>/dev/null || true)
        if [ -n "$pid" ]; then
            kill "$pid" 2>/dev/null || true
            sleep 1
            kill -9 "$pid" 2>/dev/null || true
        fi
        rm -f "$TEST_PID"
    fi
    if [ -x "$TEST_DIR/wifi-route-watch.sh" ]; then
        sh "$TEST_DIR/wifi-route-watch.sh" --restore 2>/dev/null || true
    fi
    rm -rf "$TEST_DIR"
    echo "UNTEST_OK"
}

run_test() {
    require_stage_profile
    verify_platform
    run_untest >/dev/null 2>&1 || true

    src="$STAGE_DIR/files/opt/nac-wifi-route/wifi-route-watch.sh"
    [ -f "$src" ] || die "Missing $src"
    mkdir -p "$TEST_DIR" || die "mkdir failed for $TEST_DIR"
    cp "$src" "$TEST_DIR/wifi-route-watch.sh" || die "cp failed"
    chmod 755 "$TEST_DIR/wifi-route-watch.sh"

    nohup sh "$TEST_DIR/wifi-route-watch.sh" >/dev/null 2>&1 &
    echo $! > "$TEST_PID"
    sleep 1
    echo "TEST_OK pid=$(cat "$TEST_PID")"
}

case "$ACTION" in
    check) run_check ;;
    backup) run_backup ;;
    install) run_install ;;
    restore) run_restore ;;
    test) run_test ;;
    untest) run_untest ;;
    *) usage ;;
esac
