#!/bin/sh
# On-device deployer for NAC CN Wave 4 (41.02.65.42 / 41.03.05.22) Themes & Menus.
# Compatible with BusyBox ash / POSIX /bin/sh.

set -u
LC_ALL=C
export LC_ALL
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

SUPPORTED_VERSIONS="NAC_SOC_SYS_41.02.65.42_NAC NAC_SOC_SYS_41.03.05.22_NAC"
SERVICE_NAME="nac-themes-menus.service"
CONFIRM_SERVICE="nac-themes-confirm.service"
WANTS_SUBDIR="focussed.target.wants"
OPT_DIR="/opt/nac-themes-menus"
WORK_BASE="/tmp/nac-cn-wave4-themes"
LOCK_DIR="/tmp/nac-cn-wave4-themes.lock"
TEST_DIR="/tmp/nac-themes-menus-test"

PLUGIN="/usr/lib/ovip/Universes/libUniversePlugin_Pixel.so"
QML="/media/datastore/ui/HMIApplications/Settings/qml/SettingsHMILib/SETTINGS_0013SkinLogic.qml"
QML_RAW="/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Settings/qml/SettingsHMILib/SETTINGS_0013SkinLogic.qml"
QML_PATCHED_SHA="a3066b813f33c733067e57cacbd3b28a6cd31dadc8dee2925e1a2d21edc09f85"
IMAGES="/media/datastore/ui/HMIResources/Universes/Pixel_hd/assets/images"
IMAGES_RAW="/mnt/mmc_ovip/media/datastore/ui/HMIResources/Universes/Pixel_hd/assets/images"
ORIGIMG="/run/nacu09/orig-images"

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
            if [ -n "$ACTION" ]; then
                usage
            fi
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
    if [ -L "$OPT_DIR" ]; then
        echo "$OPT_DIR"
    fi
    if [ ! -d "$OPT_DIR" ] || [ -L "$OPT_DIR" ]; then
        for m in "$IMAGES" "$IMAGES_RAW" "$QML" "$QML_RAW" "$PLUGIN" "$ORIGIMG"; do
            if is_mounted_exact "$m"; then
                echo "$m"
            fi
        done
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
MMC_REMOUNTED=0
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
    if [ "$MMC_REMOUNTED" -eq 1 ]; then
        if ! mount -o remount,ro /mnt/mmc_ovip 2>/dev/null; then
            RO_DEFERRED=1
        fi
    fi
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
        media/*)
            if ! mount_is_rw /mnt/mmc_ovip; then
                mount -o remount,rw /mnt/mmc_ovip || die "Failed to remount /mnt/mmc_ovip rw"
                MMC_REMOUNTED=1
            fi
            ;;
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
    cp "$src" "$tmp" || { rm -f "$tmp"; die "cp failed for $dst"; }
    chmod "$mode" "$tmp" || { rm -f "$tmp"; die "chmod $mode failed for $dst"; }
    cmp -s "$src" "$tmp" || { rm -f "$tmp"; die "Verification cmp failed for $dst"; }
    mv -f "$tmp" "$dst" || { rm -f "$tmp"; die "mv failed for $dst"; }
}

resolve_guard_path_for_check() {
    dst="$1"
    if [ "$dst" = "$PLUGIN" ] && is_mounted_exact "$PLUGIN" && [ -f "$OPT_DIR/stock/libUniversePlugin_Pixel.so" ]; then
        echo "$OPT_DIR/stock/libUniversePlugin_Pixel.so"
    elif [ "$dst" = "$QML" ] && { is_mounted_exact "$QML" || is_mounted_exact "$QML_RAW"; } && [ -f "$QML_RAW" ]; then
        echo "$QML_RAW"
    else
        echo "$dst"
    fi
}

run_check() {
    require_stage_profile
    fw=$(get_firmware_version)
    hwid=$(get_hardware_id)
    installed=0
    pending=0
    mismatch=0
    total=0
    bind_mounts=$(list_active_target_mounts | wc -l | tr -d ' ')

    while IFS="$(printf '\t')" read -r before after mode rel; do
        [ -n "$rel" ] || continue
        case "$before" in
            \#*) continue ;;
        esac
        total=$((total + 1))
        dst="/$rel"
        check_src="$dst"
        if [ "$before" = "$after" ]; then
            check_src=$(resolve_guard_path_for_check "$dst")
        fi
        if [ -f "$check_src" ]; then
            got=$(file_sha256 "$check_src")
            if [ "$got" = "$after" ]; then
                installed=$((installed + 1))
            elif [ "$dst" = "$QML" ] && [ "$got" = "$QML_PATCHED_SHA" ] && \
                 { is_mounted_exact "$QML" || is_mounted_exact "$QML_RAW"; } && \
                 { [ -d "$OPT_DIR" ] || is_mounted_exact "$TEST_DIR"; }; then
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
    echo "CHECK_UI_MASTER=$(systemctl is-active ovip-sys-hmi-uifwkmasterprocess.service 2>/dev/null || echo unknown)"
}

run_backup() {
    require_stage_profile
    verify_platform
    mounts=$(list_active_target_mounts)
    [ -z "$mounts" ] || die "Active test mounts found; unmount/untest before backup: $mounts"
    if [ -d "$OPT_DIR" ] && [ ! -L "$OPT_DIR" ] && [ -x "$OPT_DIR/apply.sh" ]; then
        sh "$OPT_DIR/apply.sh" undo 2>/dev/null || true
    fi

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

        src_for_backup="$dst"
        if [ "$before" = "$after" ]; then
            src_for_backup=$(resolve_guard_path_for_check "$dst")
        fi

        if [ -f "$src_for_backup" ]; then
            got=$(file_sha256 "$src_for_backup")
            printf '%s\t%s\n' "$got" "$rel" >> "$bdir/before.tsv"
            mkdir -p "$bdir/files/$(dirname "$rel")"
            cp -p "$src_for_backup" "$bdir/files/$rel" || die "Failed to copy $src_for_backup to backup"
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
    if [ -d "$OPT_DIR" ] && [ ! -L "$OPT_DIR" ] && [ -x "$OPT_DIR/apply.sh" ]; then
        sh "$OPT_DIR/apply.sh" undo 2>/dev/null || true
    fi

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
            check_src=$(resolve_guard_path_for_check "$dst")
            [ -f "$check_src" ] || die "Guard target $dst is missing"
            got=$(file_sha256 "$check_src")
            [ "$got" = "$after" ] || die "Guard target $dst SHA mismatch: got $got, expected $after"
            continue
        fi

        staged="$STAGE_DIR/files/$rel"
        [ -f "$staged" ] || die "Missing staged payload file: $staged"
        staged_sha=$(file_sha256 "$staged")
        [ "$staged_sha" = "$after" ] || die "Staged file SHA mismatch for $rel"

        if [ -f "$dst" ]; then
            got=$(file_sha256 "$dst")
            [ "$got" = "$after" ] && continue
            [ "$got" = "$before" ] || die "Target $dst mismatch: got $got"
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
        [ "$before" = "$after" ] && continue
        dst="/$rel"
        if [ -f "$dst" ]; then
            got=$(file_sha256 "$dst")
            [ "$got" = "$after" ] && continue
        fi
        ensure_rw_for_rel "$rel"
        atomic_install_file "$STAGE_DIR/files/$rel" "$dst" "$mode"
    done < "$STAGE_DIR/profile.tsv"

    ensure_rw_for_rel "opt/dummy"
    ensure_dir_tracked "$OPT_DIR/stock"
    stock_copy="$OPT_DIR/stock/libUniversePlugin_Pixel.so"
    if [ ! -f "$stock_copy" ]; then
        raw_plug=$(resolve_guard_path_for_check "$PLUGIN")
        cp -p "$raw_plug" "$stock_copy" || die "Failed to copy stock $PLUGIN to $stock_copy"
    fi
    if [ ! -f "$OPT_DIR/images/ambiance_7/FOND_trame_whd.png" ] || [ ! -f "$OPT_DIR/images/ambiance_8/FOND_trame_whd.png" ]; then
        rm -rf "$OPT_DIR/images"
        tar -xf "$OPT_DIR/themes09.tar" -C "$OPT_DIR" || die "Failed to unpack themes09.tar into $OPT_DIR"
    fi

    wants_dir="/etc/systemd/system/$WANTS_SUBDIR"
    for svc in "$SERVICE_NAME" "$CONFIRM_SERVICE"; do
        wants_link="$wants_dir/$svc"
        if [ ! -L "$wants_link" ]; then
            ensure_rw_for_rel "etc/dummy"
            ensure_dir_tracked "$wants_dir"
            ln -s "../$svc" "$wants_link" || die "Failed to enable $svc symlink"
            printf 'symlink\t%s\t-\t-\n' "$wants_link" >> "$UNDO_DIR/log"
        fi
    done

    while IFS="$(printf '\t')" read -r before after mode rel; do
        [ -n "$rel" ] || continue
        case "$before" in
            \#*) continue ;;
        esac
        dst="/$rel"
        check_src="$dst"
        [ "$before" = "$after" ] && check_src=$(resolve_guard_path_for_check "$dst")
        [ -f "$check_src" ] || die "Post-install verification failed: missing $check_src"
        got=$(file_sha256 "$check_src")
        [ "$got" = "$after" ] || die "Post-install SHA mismatch on $dst: $got != $after"
    done < "$STAGE_DIR/profile.tsv"

    systemctl daemon-reload || true
    echo "INSTALL_PENDING_APPLIED=$pending_count"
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

    systemctl stop "$CONFIRM_SERVICE" 2>/dev/null || true
    systemctl stop "$SERVICE_NAME" 2>/dev/null || true
    if [ -x "$OPT_DIR/apply.sh" ]; then
        sh "$OPT_DIR/apply.sh" undo 2>/dev/null || true
    fi
    for m in "$QML" "$QML_RAW" "$IMAGES" "$IMAGES_RAW" "$PLUGIN" "$ORIGIMG"; do
        while is_mounted_exact "$m"; do
            umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null || break
        done
    done

    while IFS="$(printf '\t')" read -r bsha rel; do
        [ -n "$rel" ] || continue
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

    wants_dir="/etc/systemd/system/$WANTS_SUBDIR"
    for svc in "$SERVICE_NAME" "$CONFIRM_SERVICE"; do
        wants_link="$wants_dir/$svc"
        if [ -L "$wants_link" ] || [ -e "$wants_link" ]; then
            ensure_rw_for_rel "etc/dummy"
            rm -f "$wants_link" || die "Failed to remove $wants_link"
        fi
    done
    rmdir "$wants_dir" 2>/dev/null || true

    rm -rf "$OPT_DIR/stock" "$OPT_DIR/images" "$OPT_DIR/state" 2>/dev/null || true
    rmdir "$OPT_DIR" 2>/dev/null || true

    systemctl daemon-reload || true
    echo "RESTORE_OK=1"
}

run_untest() {
    require_stage_profile
    echo "Unmounting Themes & Menus RAM test overlays and restarting UI master..."
    for m in "$IMAGES_RAW" "$IMAGES" "$QML_RAW" "$QML" "$PLUGIN" "$ORIGIMG"; do
        k=0
        while is_mounted_exact "$m" && [ "$k" -lt 8 ]; do
            umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null || true
            k=$((k + 1))
        done
    done
    if [ -L "$OPT_DIR" ]; then
        rm -f "$OPT_DIR"
    fi
    if is_mounted_exact "$TEST_DIR"; then
        umount "$TEST_DIR" || umount -l "$TEST_DIR" || true
    fi
    rm -rf "$TEST_DIR"
    if [ "$NO_RESTART" -eq 0 ]; then
        systemctl restart ovip-sys-hmi-uifwkmasterprocess.service || true
    fi
    echo "UNTEST_OK=1"
}

run_test() {
    require_stage_profile
    verify_platform
    run_untest >/dev/null 2>&1 || true

    [ ! -d "$OPT_DIR" ] || die "Permanent $OPT_DIR exists; uninstall/restore before running --test"

    mkdir -p "$TEST_DIR" || die "Failed to create $TEST_DIR"
    mount -t tmpfs -o size=64M tmpfs "$TEST_DIR" || die "Failed to mount tmpfs at $TEST_DIR"
    cp -a "$STAGE_DIR/files/." "$TEST_DIR/" || die "Failed to copy payload to tmpfs"

    topt="$TEST_DIR/opt/nac-themes-menus"
    chmod 755 "$topt/nacu09-pixelwrap.so" "$topt/apply.sh" "$topt/confirm.sh"
    mkdir -p "$topt/stock"
    cp -p "$PLUGIN" "$topt/stock/libUniversePlugin_Pixel.so" || die "Failed to copy stock $PLUGIN"
    tar -xf "$topt/themes09.tar" -C "$topt" || die "Failed to unpack themes09.tar in tmpfs"

    ln -s "$topt" "$OPT_DIR" || die "Failed to link $OPT_DIR -> $topt for test"

    mkdir -p "$ORIGIMG"
    mount --bind "$IMAGES" "$ORIGIMG" || die "mount --bind failed for $ORIGIMG"
    mount --make-private "$ORIGIMG" || die "mount --make-private failed for $ORIGIMG"
    mount -o bind "$topt/nacu09-pixelwrap.so" "$PLUGIN" || die "mount --bind failed for $PLUGIN"
    mount -o bind "$topt/SETTINGS_0013SkinLogic.qml" "$QML" || die "mount --bind failed for $QML"
    mount -o bind "$topt/images" "$IMAGES" || die "mount --bind failed for $IMAGES"

    if [ "$NO_RESTART" -eq 0 ]; then
        systemctl restart ovip-sys-hmi-uifwkmasterprocess.service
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
