#!/bin/sh
# On-device deployer for NAC CN Wave 4 (41.02.65.42 / 41.03.05.22) Baidu CarLife Fullscreen / HD (04).
# Compatible with BusyBox ash / POSIX /bin/sh.

set -u
LC_ALL=C
export LC_ALL
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

SUPPORTED_VERSIONS="NAC_SOC_SYS_41.02.29.40_NAC NAC_SOC_SYS_41.02.35.50_NAC NAC_SOC_SYS_41.02.65.40_NAC NAC_SOC_SYS_41.02.65.42_NAC NAC_SOC_SYS_41.03.05.20_NAC NAC_SOC_SYS_41.03.05.22_NAC NAC_SOC_SYS_41.03.09.42_NAC"
SERVICE_NAME="nac-carlife-fullscreen.service"
WANTS_SUBDIR="focussed.target.wants"
WORK_BASE="/tmp/nac-cn-wave4-carlife"
LOCK_DIR="/tmp/nac-cn-wave4-carlife.lock"
TEST_DIR="/tmp/nac-carlife-test"
WIDE_DROPIN="etc/systemd/system/oip-pi-carlife.service.d/50-nac-carlife-wide.conf"
RAM_WIDE_DROPIN="/run/systemd/system/oip-pi-carlife.service.d/50-nac-carlife-wide.conf"

LIB_AL_REL="usr/lib/ovip/Conn/libCarLifeAL.so.1.0.0"
LIB_HMI_REL="usr/share/ovip/CarLifeHMILib/libCarLifeHMILib.so.1.0.0"
AL_HD_4102="2f9429111da7c0d2a007162a1e9ae1688fa0d9c2891e5dbcc74826ef563d8ebc"
AL_HD_4103="83fde077c0d2c0ef21eb54786e1588149ec2011728eb97e240d1cc716dd3c2c0"

ACTION=""
STAGE_DIR=""
BACKUP_DIR=""
CARLIFE_MODE="fullscreen"
NO_RESTART=0

usage() {
    cat <<'EOF'
Usage:
  deploy.sh <check|backup|install|restore|test|untest> --stage <dir> [--backup <dir>] [--mode <fullscreen|hd>] [--no-restart]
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
        --mode)
            [ "$#" -ge 2 ] || usage
            case "$2" in
                fullscreen|hd) CARLIFE_MODE="$2" ;;
                *) echo "Unsupported --mode: $2" >&2; usage ;;
            esac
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

get_display_mode() {
    if [ -r /sys/class/graphics/fb0/modes ]; then
        head -n 1 /sys/class/graphics/fb0/modes
    elif [ -r /sys/class/graphics/fb0/mode ]; then
        head -n 1 /sys/class/graphics/fb0/mode
    fi
}

get_hardware_id() {
    if [ -r /sys/class/net/unifi0/address ]; then
        tr -d ' \t\r\n' < /sys/class/net/unifi0/address
    elif [ -r /etc/machine-id ]; then
        tr -d ' \t\r\n' < /etc/machine-id
    else
        echo "unknown"
    fi
}

verify_platform() {
    fw=$(get_firmware_version)
    fw_ok=0
    for v in $SUPPORTED_VERSIONS; do
        case "$fw" in
            "$v"|"$v"-r*) fw_ok=1; break ;;
        esac
    done
    [ "$fw_ok" -eq 1 ] || die "Firmware mismatch: got '$fw', expected one of [$SUPPORTED_VERSIONS]"

    if [ -n "$STAGE_DIR" ] && [ -r "$STAGE_DIR/expected-firmware" ]; then
        exp_fw=$(tr -d ' \t\r\n' < "$STAGE_DIR/expected-firmware")
        case "$fw" in
            "NAC_SOC_SYS_${exp_fw}_NAC"|"NAC_SOC_SYS_${exp_fw}_NAC"-r*) ;;
            *) die "Staged profile mismatch: device is '$fw', staged profile is '$exp_fw'" ;;
        esac
    fi
}

require_stage_profile() {
    [ -n "$STAGE_DIR" ] || die "--stage <dir> is required for $ACTION"
    [ -f "$STAGE_DIR/profile.tsv" ] || die "Missing $STAGE_DIR/profile.tsv"
}

is_mounted_exact() {
    awk -v m="$1" '$2 == m {found=1; exit} END {exit !found}' /proc/mounts
}

mount_is_rw() {
    awk -v m="$1" '$1 != "rootfs" && $2 == m {
        found = 0
        n = split($4, opts, ",")
        for (i = 1; i <= n; i++) {
            if (opts[i] == "rw") { found = 1; break }
        }
    } END {exit !found}' /proc/mounts
}

list_active_target_mounts() {
    if is_mounted_exact "$TEST_DIR"; then
        echo "$TEST_DIR"
    fi
    # Persistent hd mode uses /run/nac-carlife bind mounts without $TEST_DIR; only flag RAM test mounts here.
    [ -f /run/nac-carlife/al.mounted ] && ! is_mounted_exact "$TEST_DIR" && return 0
    [ -f "$STAGE_DIR/profile.tsv" ] || return 0
    while IFS="$(printf '\t')" read -r before after mode rel; do
        [ -n "$rel" ] || continue
        case "$before" in
            \#*) continue ;;
        esac
        abs="/$rel"
        if is_mounted_exact "$abs"; then
            echo "$abs"
        fi
    done < "$STAGE_DIR/profile.tsv"
}

deactivate_boot_overlays() {
    if [ -x /opt/nac-carlife-fullscreen/carlife-boot.sh ]; then
        sh /opt/nac-carlife-fullscreen/carlife-boot.sh undo >/dev/null 2>&1 || true
    elif [ -x "$TEST_DIR/opt/nac-carlife-fullscreen/carlife-boot.sh" ]; then
        sh "$TEST_DIR/opt/nac-carlife-fullscreen/carlife-boot.sh" undo >/dev/null 2>&1 || true
    fi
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
UNDO_DIR=""
UNDO_SEQ=0
ROLLBACK_ACTIVE=0

rollback_changes() {
    [ "$ROLLBACK_ACTIVE" -eq 1 ] && return 0
    ROLLBACK_ACTIVE=1
    echo "Rolling back partial changes..." >&2
    if [ -n "$UNDO_DIR" ] && [ -f "$UNDO_DIR/log" ]; then
        awk '{lines[NR]=$0} END {for (i=NR; i>=1; i--) print lines[i]}' "$UNDO_DIR/log" | \
        while IFS="$(printf '\t')" read -r kind target saved mode; do
            case "$kind" in
                replace)
                    if [ -f "$saved" ]; then
                        cp -p "$saved" "$target" 2>/dev/null || true
                        if [ "$mode" != "preserve" ] && [ -n "$mode" ]; then
                            chmod "$mode" "$target" 2>/dev/null || true
                        fi
                    fi
                    ;;
                create|symlink)
                    rm -f "$target" 2>/dev/null || true
                    ;;
                mkdir)
                    rmdir "$target" 2>/dev/null || true
                    ;;
            esac
        done
    fi
}

restore_ro_mounts() {
    sync
    if [ "$ROOT_REMOUNTED" -eq 1 ]; then
        if ! mount -o remount,ro / 2>/dev/null; then
            RO_DEFERRED=1
        fi
    fi
}

cleanup_install() {
    rc=$?
    if [ "$rc" -ne 0 ]; then
        rollback_changes
    fi
    restore_ro_mounts
    [ -n "$UNDO_DIR" ] && rm -rf "$UNDO_DIR" 2>/dev/null || true
    release_lock
    if [ "$rc" -eq 0 ] && [ "$RO_DEFERRED" -eq 1 ]; then
        echo "RO_DEFERRED=1"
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

ensure_dir_tracked() {
    dir="$1"
    [ -d "$dir" ] && return 0
    parent=$(dirname "$dir")
    if [ "$parent" != "/" ] && [ ! -d "$parent" ]; then
        ensure_dir_tracked "$parent"
    fi
    mkdir "$dir" || die "Failed to create directory $dir"
    if [ -n "$UNDO_DIR" ]; then
        printf 'mkdir\t%s\t-\t-\n' "$dir" >> "$UNDO_DIR/log"
    fi
}

atomic_install_file() {
    src="$1"
    dst="$2"
    mode="$3"
    dst_dir=$(dirname "$dst")
    ensure_dir_tracked "$dst_dir"

    if [ -e "$dst" ] && [ -n "$UNDO_DIR" ]; then
        UNDO_SEQ=$((UNDO_SEQ + 1))
        bak="$UNDO_DIR/bak.$UNDO_SEQ"
        cp -p "$dst" "$bak" || die "Failed to snapshot $dst for rollback"
        printf 'replace\t%s\t%s\t%s\n' "$dst" "$bak" "$mode" >> "$UNDO_DIR/log"
    elif [ -n "$UNDO_DIR" ]; then
        printf 'create\t%s\t-\t-\n' "$dst" >> "$UNDO_DIR/log"
    fi

    tmp=$(mktemp "$dst_dir/.nac-tmp.XXXXXX") || die "mktemp failed in $dst_dir"
    if [ "$mode" = "preserve" ] && [ -e "$dst" ]; then
        cp -p "$dst" "$tmp" || { rm -f "$tmp"; die "cp -p template failed for $dst"; }
        cat "$src" > "$tmp" || { rm -f "$tmp"; die "write failed for $dst"; }
    else
        cp "$src" "$tmp" || { rm -f "$tmp"; die "cp failed for $dst"; }
        if [ "$mode" = "preserve" ]; then
            chmod 644 "$tmp" || { rm -f "$tmp"; die "chmod 644 failed for $dst"; }
        else
            chmod "$mode" "$tmp" || { rm -f "$tmp"; die "chmod $mode failed for $dst"; }
        fi
    fi
    cmp -s "$src" "$tmp" || { rm -f "$tmp"; die "Verification cmp failed for $dst"; }
    mv -f "$tmp" "$dst" || { rm -f "$tmp"; die "mv failed for $dst"; }
}

run_check() {
    require_stage_profile
    fw=$(get_firmware_version)
    disp=$(get_display_mode)
    hwid=$(get_hardware_id)
    installed=0
    pending=0
    mismatch=0
    total=0
    bind_mounts=$(list_active_target_mounts | wc -l | tr -d ' ')
    hd_active=0
    [ -f /run/nac-carlife/al.mounted ] && hd_active=1

    while IFS="$(printf '\t')" read -r before after mode rel; do
        [ -n "$rel" ] || continue
        case "$before" in
            \#*) continue ;;
        esac
        total=$((total + 1))
        dst="/$rel"
        if [ -f "$dst" ]; then
            got=$(file_sha256 "$dst")
            if [ "$got" = "$after" ]; then
                installed=$((installed + 1))
            elif [ "$hd_active" -eq 1 ] && [ "$rel" = "$LIB_AL_REL" ] && { [ "$got" = "$AL_HD_4102" ] || [ "$got" = "$AL_HD_4103" ]; }; then
                installed=$((installed + 1))
            elif [ "$hd_active" -eq 1 ] && [ "$rel" = "$LIB_HMI_REL" ] && [ "$got" = "$before" ]; then
                installed=$((installed + 1))
            elif [ "$got" = "$before" ]; then
                pending=$((pending + 1))
            else
                mismatch=$((mismatch + 1))
                echo "MISMATCH $dst got=$got before=$before after=$after"
            fi
        elif [ "$before" = "absent" ]; then
            pending=$((pending + 1))
        else
            mismatch=$((mismatch + 1))
            echo "MISMATCH $dst got=absent before=$before after=$after"
        fi
    done < "$STAGE_DIR/profile.tsv"

    svc_enabled=$(systemctl is-enabled "$SERVICE_NAME" 2>/dev/null || true)
    [ -n "$svc_enabled" ] || svc_enabled="disabled"
    svc_active=$(systemctl is-active "$SERVICE_NAME" 2>/dev/null || true)
    [ -n "$svc_active" ] || svc_active="inactive"
    root_ro="ro"
    mount_is_rw / && root_ro="rw"
    mmc_ro="ro"
    mount_is_rw /mnt/mmc_ovip && mmc_ro="rw"

    cur_mode="fullscreen"
    if [ -x /opt/nac-carlife-fullscreen/carlife-boot.sh ]; then
        cur_mode=$(sh /opt/nac-carlife-fullscreen/carlife-boot.sh mode 2>/dev/null || echo fullscreen)
    elif [ -x "$TEST_DIR/opt/nac-carlife-fullscreen/carlife-boot.sh" ]; then
        cur_mode=$(sh "$TEST_DIR/opt/nac-carlife-fullscreen/carlife-boot.sh" mode 2>/dev/null || echo fullscreen)
    fi

    echo "CHECK_FIRMWARE=$fw"
    echo "CHECK_DISPLAY=$disp"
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
    echo "CHECK_CARLIFE_MODE=$cur_mode"
    echo "CHECK_CARLIFE=$(systemctl is-active ovip-sys-conn-carlifeapplication.service 2>/dev/null || echo unknown)"
    echo "CHECK_HMI=$(systemctl is-active ovip-sys-hmi-uifwkappprocess.service 2>/dev/null || echo unknown)"
}

run_backup() {
    require_stage_profile
    verify_platform
    mounts=$(list_active_target_mounts)
    [ -z "$mounts" ] || die "Active bind mounts found; unmount/untest before backup: $mounts"
    deactivate_boot_overlays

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

        if [ -L "$dst" ]; then
            target=$(readlink "$dst")
            echo "$rel	$target" >> "$bdir/before-link"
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
    tar -cf - -C "$bdir" .
    rm -rf "$bdir"
}

run_install() {
    require_stage_profile
    verify_platform
    mounts=$(list_active_target_mounts)
    [ -z "$mounts" ] || die "Active test mounts detected; run untest first: $mounts"
    deactivate_boot_overlays

    acquire_lock
    UNDO_DIR=$(mktemp -d /tmp/nac-undo.XXXXXX) || { release_lock; die "Failed to create undo dir"; }
    : > "$UNDO_DIR/log"
    trap cleanup_install EXIT INT TERM

    need_root_rw=0
    pending_count=0

    while IFS="$(printf '\t')" read -r before after mode rel; do
        [ -n "$rel" ] || continue
        case "$before" in
            \#*) continue ;;
        esac

        dst="/$rel"
        if [ "$before" = "$after" ]; then
            [ -f "$dst" ] || die "Guard target $dst is missing"
            got=$(file_sha256 "$dst")
            [ "$got" = "$after" ] || die "Guard target $dst SHA mismatch: got $got, expected $after"
            continue
        fi

        staged="$STAGE_DIR/files/$rel"
        [ -f "$staged" ] || die "Missing staged payload file: $staged"
        staged_sha=$(file_sha256 "$staged")
        [ "$staged_sha" = "$after" ] || die "Staged file SHA mismatch for $rel"

        if [ -f "$dst" ]; then
            got=$(file_sha256 "$dst")
            if [ "$got" = "$after" ]; then
                continue
            elif [ "$got" != "$before" ]; then
                die "Target $dst does not match stock ($before) or patched ($after): got $got"
            fi
        elif [ "$before" != "absent" ]; then
            die "Target $dst is absent, expected stock SHA $before"
        fi

        pending_count=$((pending_count + 1))
        case "$rel" in
            opt/*) ;;
            *) need_root_rw=1 ;;
        esac
    done < "$STAGE_DIR/profile.tsv"

    if [ "$need_root_rw" -eq 1 ]; then
        ensure_rw_for_rel "etc/dummy"
    fi

    while IFS="$(printf '\t')" read -r before after mode rel; do
        [ -n "$rel" ] || continue
        case "$before" in
            \#*) continue ;;
        esac
        dst="/$rel"
        staged="$STAGE_DIR/files/$rel"
        if [ -f "$dst" ]; then
            got=$(file_sha256 "$dst")
            [ "$got" = "$after" ] && continue
        fi
        ensure_rw_for_rel "$rel"
        atomic_install_file "$staged" "$dst" "$mode"
    done < "$STAGE_DIR/profile.tsv"

    ensure_rw_for_rel "opt/dummy"
    if [ "$CARLIFE_MODE" = "hd" ]; then
        printf 'CARLIFE_MODE=hd\n' > /opt/nac-carlife-fullscreen/mode
    else
        rm -f /opt/nac-carlife-fullscreen/mode
    fi

    legacy_link="/etc/systemd/system/multi-user.target.wants/$SERVICE_NAME"
    if [ -L "$legacy_link" ] || [ -e "$legacy_link" ]; then
        ensure_rw_for_rel "etc/dummy"
        rm -f "$legacy_link" || die "Failed to remove legacy $legacy_link"
    fi

    wants_dir="/etc/systemd/system/$WANTS_SUBDIR"
    wants_link="$wants_dir/$SERVICE_NAME"
    if [ ! -L "$wants_link" ]; then
        ensure_rw_for_rel "etc/dummy"
        ensure_dir_tracked "$wants_dir"
        ln -s "../$SERVICE_NAME" "$wants_link" || die "Failed to enable $SERVICE_NAME symlink"
        printf 'symlink\t%s\t-\t-\n' "$wants_link" >> "$UNDO_DIR/log"
    fi

    while IFS="$(printf '\t')" read -r before after mode rel; do
        [ -n "$rel" ] || continue
        case "$before" in
            \#*) continue ;;
        esac
        dst="/$rel"
        [ -f "$dst" ] || die "Post-install verification failed: missing $dst"
        got=$(file_sha256 "$dst")
        [ "$got" = "$after" ] || die "Post-install SHA mismatch on $dst: $got != $after"
    done < "$STAGE_DIR/profile.tsv"

    systemctl daemon-reload || true
    echo "INSTALL_PENDING_APPLIED=$pending_count"
    echo "INSTALL_CARLIFE_MODE=$CARLIFE_MODE"
    echo "INSTALL_OK=1"
}

run_restore() {
    [ -n "$BACKUP_DIR" ] || die "--backup <dir> is required for restore"
    [ -f "$BACKUP_DIR/before.tsv" ] || die "Missing $BACKUP_DIR/before.tsv"
    [ -f "$BACKUP_DIR/backup.tar" ] || die "Missing $BACKUP_DIR/backup.tar"
    verify_platform

    if [ -f "$BACKUP_DIR/device-hardware-id" ]; then
        expected_id=$(tr -d ' \t\r\n' < "$BACKUP_DIR/device-hardware-id")
        actual_id=$(get_hardware_id)
        if [ -n "$expected_id" ] && [ "$expected_id" != "unknown" ] && [ "$expected_id" != "$actual_id" ]; then
            die "Backup hardware ID ($expected_id) does not match this device ($actual_id)"
        fi
    fi

    acquire_lock
    UNDO_DIR=$(mktemp -d /tmp/nac-restore-undo.XXXXXX) || { release_lock; die "Failed to create undo dir"; }
    : > "$UNDO_DIR/log"
    EXTRACT_DIR=$(mktemp -d /tmp/nac-restore-files.XXXXXX) || { release_lock; die "Failed to create extract dir"; }
    trap 'cleanup_install; rm -rf "$EXTRACT_DIR" 2>/dev/null || true' EXIT INT TERM

    tar -xf "$BACKUP_DIR/backup.tar" -C "$EXTRACT_DIR" || die "Failed to extract backup.tar"

    while IFS="$(printf '\t')" read -r bsha rel; do
        [ -n "$rel" ] || continue
        if [ "$bsha" != "absent" ]; then
            src="$EXTRACT_DIR/$rel"
            [ -f "$src" ] || die "Missing $rel in backup.tar"
            got=$(file_sha256 "$src")
            [ "$got" = "$bsha" ] || die "Corrupt backup file $rel: $got != $bsha"
        fi
    done < "$BACKUP_DIR/before.tsv"

    systemctl stop "$SERVICE_NAME" 2>/dev/null || true
    deactivate_boot_overlays
    rm -f /opt/nac-carlife-fullscreen/mode 2>/dev/null || true

    while IFS="$(printf '\t')" read -r bsha rel; do
        [ -n "$rel" ] || continue
        [ "$rel" != usr/lib/libCarlifeService.so ] || continue
        dst="/$rel"
        ensure_rw_for_rel "$rel"
        if [ "$bsha" = "absent" ]; then
            if [ -e "$dst" ] || [ -L "$dst" ]; then
                UNDO_SEQ=$((UNDO_SEQ + 1))
                bak="$UNDO_DIR/bak.$UNDO_SEQ"
                cp -p "$dst" "$bak" 2>/dev/null || true
                printf 'replace\t%s\t%s\t644\n' "$dst" "$bak" >> "$UNDO_DIR/log"
                rm -f "$dst" || die "Failed to remove $dst"
            fi
        else
            src="$EXTRACT_DIR/$rel"
            mode="644"
            [ -x "$src" ] && mode="755"
            atomic_install_file "$src" "$dst" "$mode"
        fi
    done < "$BACKUP_DIR/before.tsv"

    # Older 04 backups predate the native-wide and sidebar runtime files.
    while IFS="$(printf '\t')" read -r before after mode rel; do
        case "$rel" in
            "$WIDE_DROPIN"|opt/nac-carlife-fullscreen/libnac-carlife-wide.so|opt/nac-carlife-fullscreen/sidebar-*.sh|opt/nac-carlife-fullscreen/sidebar.tsv|opt/nac-carlife-fullscreen/*WHDScreenUILogicZ5*.qml)
                [ "$before" = absent ] || continue
                if ! awk -F '\t' -v p="$rel" '$2 == p { found=1 } END { exit !found }' "$BACKUP_DIR/before.tsv"; then
                    dst="/$rel"
                    if [ -f "$dst" ]; then
                        ensure_rw_for_rel "$rel"
                        UNDO_SEQ=$((UNDO_SEQ + 1))
                        bak="$UNDO_DIR/bak.$UNDO_SEQ"
                        cp -p "$dst" "$bak" || die "Failed to save $dst for rollback"
                        printf 'replace\t%s\t%s\t%s\n' "$dst" "$bak" "$mode" >> "$UNDO_DIR/log"
                        rm -f "$dst" || die "Failed to remove $dst"
                    fi
                fi
                ;;
        esac
    done < "$STAGE_DIR/profile.tsv"

    for wants_sub in "$WANTS_SUBDIR" "multi-user.target.wants"; do
        wants_link="/etc/systemd/system/$wants_sub/$SERVICE_NAME"
        if [ -L "$wants_link" ] || [ -e "$wants_link" ]; then
            ensure_rw_for_rel "etc/dummy"
            rm -f "$wants_link" || die "Failed to remove $wants_link"
        fi
        rmdir "/etc/systemd/system/$wants_sub" 2>/dev/null || true
    done

    if [ -f "$BACKUP_DIR/before-dir" ]; then
        sort -u "$BACKUP_DIR/before-dir" | while IFS="$(printf '\t')" read -r status dpath; do
            if [ "$status" = "absent" ] && [ -d "$dpath" ]; then
                rmdir "$dpath" 2>/dev/null || true
            fi
        done
    fi
    rmdir /opt/nac-carlife-fullscreen 2>/dev/null || true

    systemctl daemon-reload || true
    echo "RESTORE_OK=1"
}

run_untest() {
    require_stage_profile
    echo "Stopping CarLife test service and unmounting RAM overlays..."
    systemctl stop "$SERVICE_NAME" 2>/dev/null || true
    deactivate_boot_overlays
    rm -f "/run/systemd/system/$SERVICE_NAME" "$RAM_WIDE_DROPIN" /tmp/nac-carlife-mode /tmp/nacu04-carlife-panels /run/nac-carlife-wide.env

    while IFS="$(printf '\t')" read -r before after mode rel; do
        [ -n "$rel" ] || continue
        case "$before" in
            \#*) continue ;;
        esac
        abs="/$rel"
        if is_mounted_exact "$abs"; then
            umount "$abs" || umount -l "$abs" || true
        fi
    done < "$STAGE_DIR/profile.tsv"

    if is_mounted_exact "$TEST_DIR"; then
        umount "$TEST_DIR" || umount -l "$TEST_DIR" || true
    fi
    rm -rf "$TEST_DIR" /run/nac-carlife

    systemctl daemon-reload || true
    if [ "${1:-}" != switching ] && systemctl is-enabled "$SERVICE_NAME" >/dev/null 2>&1; then
        systemctl start "$SERVICE_NAME" || die "Failed to restore installed CarLife runtime"
    fi
    if [ "$NO_RESTART" -eq 0 ]; then
        systemctl stop ovip-sys-conn-carlifeapplication.service 2>/dev/null || true
        sleep 1
        systemctl restart oip-pi-carlife.service
        systemctl restart ovip-sys-hmi-uifwkappprocess.service || true
        sleep 2
        systemctl restart ovip-sys-conn-carlifeapplication.service || true
    fi
    echo "UNTEST_OK=1"
}

run_test() {
    require_stage_profile
    verify_platform
    while IFS="$(printf '\t')" read -r before after mode rel; do
        [ "$rel" = usr/lib/libCarlifeService.so ] || continue
        [ "$(file_sha256 "/$rel")" = "$before" ] || die "CarLife service library SHA mismatch"
    done < "$STAGE_DIR/profile.tsv"
    run_untest switching >/dev/null 2>&1 || die "Failed to remove the previous CarLife RAM test"

    mkdir -p "$TEST_DIR" || die "Failed to create $TEST_DIR"
    mount -t tmpfs -o size=8M tmpfs "$TEST_DIR" || die "Failed to mount tmpfs at $TEST_DIR"
    cp -a "$STAGE_DIR/files/." "$TEST_DIR/" || die "Failed to copy payload to tmpfs"

    chmod 755 "$TEST_DIR/opt/nac-carlife-fullscreen/carlife-boot.sh"
    chmod 644 "$TEST_DIR/opt/nac-carlife-fullscreen/config"
    printf 'CARLIFE_MODE=%s\n' "$CARLIFE_MODE" > /tmp/nac-carlife-mode

    if [ "$CARLIFE_MODE" = "fullscreen" ]; then
        for rel in "$LIB_AL_REL" "$LIB_HMI_REL"; do
            dst="/$rel"
            src="$TEST_DIR/$rel"
            [ -f "$dst" ] || die "Cannot bind-mount missing file $dst"
            [ -f "$src" ] || die "Missing test source $src"
            if [ -x "$dst" ]; then
                chmod 755 "$src"
            else
                chmod 644 "$src"
            fi
            mount --bind "$src" "$dst" || die "mount --bind failed for $dst"
        done
    fi

    mkdir -p /run/systemd/system/oip-pi-carlife.service.d
    cp "$TEST_DIR/$WIDE_DROPIN" "$RAM_WIDE_DROPIN" || die "Failed to stage the CarLife video service drop-in"
    cat > "/run/systemd/system/$SERVICE_NAME" <<EOF
[Unit]
Description=NAC CN Wave 4 CarLife runtime setup (RAM test)
ConditionPathExists=!/run/prohibit_service_start
DefaultDependencies=no

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh $TEST_DIR/opt/nac-carlife-fullscreen/carlife-boot.sh boot
ExecStop=/bin/sh $TEST_DIR/opt/nac-carlife-fullscreen/carlife-boot.sh undo
EOF

    systemctl daemon-reload
    if ! systemctl start "$SERVICE_NAME"; then
        run_untest >&2 || true
        die "Failed to set up CarLife RAM mode"
    fi
    if [ "$NO_RESTART" -eq 0 ]; then
        systemctl stop ovip-sys-conn-carlifeapplication.service 2>/dev/null || true
        sleep 1
        systemctl restart oip-pi-carlife.service
        systemctl restart ovip-sys-hmi-uifwkappprocess.service
        sleep 2
        systemctl restart ovip-sys-conn-carlifeapplication.service
    fi
    echo "TEST_OK=1"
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
