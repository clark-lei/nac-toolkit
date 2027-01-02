#!/bin/sh
# On-device deployer for NAC CN Wave 4 (41.02.65.42 / 41.03.05.22) CarPlay Cluster Map (06).
# Compatible with BusyBox ash / POSIX /bin/sh.

set -u
LC_ALL=C
export LC_ALL
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

SUPPORTED_VERSIONS="NAC_SOC_SYS_41.02.29.40_NAC NAC_SOC_SYS_41.02.35.50_NAC NAC_SOC_SYS_41.02.65.40_NAC NAC_SOC_SYS_41.02.65.42_NAC NAC_SOC_SYS_41.03.05.20_NAC NAC_SOC_SYS_41.03.05.22_NAC NAC_SOC_SYS_41.03.06.16_NAC NAC_SOC_SYS_41.03.09.42_NAC"
SERVICE_NAME="nac-cluster-map.service"
CPDEC_SERVICE="nac-cluster-cpdec.service"
AMAP_SERVICE="nac-cluster-amap-restore.service"
UI_SERVICE="nac-cluster-ui.service"
DIPO_DROPIN_NAME="40-nac-cluster-map-dipo.conf"
ETA_DROPIN_NAME="99-nacu06-eta.conf"
WORK_BASE="/tmp/nac-cn-wave4-cluster"
LOCK_DIR="/tmp/nac-cn-wave4-cluster.lock"
TEST_DIR="/tmp/nac-cluster-map-test"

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

guard_sha_matches() {
    [ "$4" = "$3" ] && return 0
    if [ "$1" = "usr/lib/libiap.so" ] && [ -f "$2" ]; then
        _tmp_iap="/tmp/.nac_guard_libiap.$$"
        if cp "$2" "$_tmp_iap" 2>/dev/null; then
            _b=$(dd if="$_tmp_iap" bs=1 skip=34456 count=1 2>/dev/null | od -tx1 | head -n 1 | awk '{print $2}')
            if [ "$_b" = "01" ]; then
                printf '\000' | dd bs=1 seek=34456 1<>"$_tmp_iap" 2>/dev/null
                _norm_sha=$(file_sha256 "$_tmp_iap")
                if [ "$_norm_sha" = "$3" ]; then
                    rm -f "$_tmp_iap"
                    return 0
                fi
            fi
            rm -f "$_tmp_iap"
        fi
    fi
    return 1
}

get_firmware_version() {
    if [ -r /etc/os-release ]; then
        sed -n 's/^VERSION_ID="\?\([^"]*\)"\?$/\1/p' /etc/os-release | head -n 1
    fi
}

get_display_mode() {
    if [ -r /sys/class/graphics/fb2/mode ]; then
        head -n 1 /sys/class/graphics/fb2/mode
    elif [ -r /sys/class/graphics/fb0/modes ]; then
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

cleanup_runtime_state() {
    rm -f /tmp/nacu06-cpalt /tmp/nacu06-cp.sock /tmp/nacu06-cluster-frame \
          /tmp/nacu06-cluster-frame-800 \
          /tmp/nacu06-nomap /tmp/nacu06-cpalt.h264 2>/dev/null || true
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

sync_preload() {
    # Installer-only helper: rebuild the shared LD_PRELOAD list outside any
    # systemd start transaction.  The caller must run daemon-reload afterwards.
    # Never invoke this from oip-pi-dipo.service ExecStartPre.
    zz=/etc/systemd/system/oip-pi-dipo.service.d/zz-nacu-preload.conf
    libs=""
    [ -f /opt/nac-cluster-map/libnacu06cpalt.so ] && libs="/opt/nac-cluster-map/libnacu06cpalt.so"
    if [ -f /opt/nac-wireless-carplay/libnacu02dipo.so ]; then
        libs="${libs:+$libs:}/opt/nac-wireless-carplay/libnacu02dipo.so"
        if [ -f /opt/nac-wireless-carplay/libfdk_eld_enc.so ]; then
            libs="$libs:/opt/nac-wireless-carplay/libfdk_eld_enc.so"
        fi
    fi
    if [ -n "$libs" ]; then
        mkdir -p /etc/systemd/system/oip-pi-dipo.service.d 2>/dev/null || true
        printf '[Service]\nEnvironment="LD_PRELOAD=%s"\n' "$libs" > "$zz.new" 2>/dev/null \
            && mv -f "$zz.new" "$zz" 2>/dev/null
    else
        rm -f "$zz" 2>/dev/null || true
    fi
}

read_bin_hex() {
    dd if="$1" bs=1 skip="$2" count="$3" 2>/dev/null | hexdump -v -e '1/1 "%02x"'
}

verify_eta_bridge_compat() {
    ipod_bin="/usr/bin/ipod-player"
    if [ ! -f "$ipod_bin" ]; then
        echo "[cluster_eta] 跳过转向/ETA 桥接：未找到 $ipod_bin"
        return 1
    fi

    # Verify non-PIE ET_EXEC (e_type == 0x0002 at offset 16)
    e_type=$(read_bin_hex "$ipod_bin" 16 2)
    if [ "$e_type" != "0200" ]; then
        echo "[cluster_eta] 跳过转向/ETA 桥接：$ipod_bin 不是固定地址可执行文件 (e_type=$e_type)"
        return 1
    fi

    # Verify OPS_DATA_ADDR (0x3ab0c -> file offset 0x2ab0c = 174860):
    # {0, FUNC_WRITE (0x0002439c), FUNC_READ (0x000244a4)}
    ops_hex=$(read_bin_hex "$ipod_bin" 174860 12)
    if [ "$ops_hex" != "000000009c430200a4440200" ]; then
        echo "[cluster_eta] 跳过转向/ETA 桥接：$ipod_bin 通信表 @0x3ab0c 不匹配 (实际=${ops_hex:-空})"
        return 1
    fi

    # Verify FUNC_WRITE (0x2439c -> file offset 0x1c39c = 115612) prologue
    wr_hex=$(read_bin_hex "$ipod_bin" 115612 16)
    if [ "$wr_hex" != "ff412de90080a0e1d8309fe50150a0e1" ]; then
        echo "[cluster_eta] 跳过转向/ETA 桥接：$ipod_bin FUNC_WRITE @0x2439c 指令不匹配 (实际=${wr_hex:-空})"
        return 1
    fi

    # Verify FUNC_READ (0x244a4 -> file offset 0x1c4a4 = 115876) prologue
    rd_hex=$(read_bin_hex "$ipod_bin" 115876 16)
    if [ "$rd_hex" != "f04f2de914d04de230719fe500b0a0e1" ]; then
        echo "[cluster_eta] 跳过转向/ETA 桥接：$ipod_bin FUNC_READ @0x244a4 指令不匹配 (实际=${rd_hex:-空})"
        return 1
    fi

    # Verify nacu06-nav-cn target shared libraries and required C++ symbols
    qt_so="/usr/lib/libQt5Core.so.5"
    sf_so="/usr/lib/ovip/AppFwk/Domains/libAfwSensorFwService.so"
    ne_so="/usr/lib/ovip/AppFwk/Domains/libAfwNavExport.so.1.0.0"
    for so_f in "$qt_so" "$sf_so" "$ne_so"; do
        if [ ! -f "$so_f" ]; then
            echo "[cluster_eta] 跳过转向/ETA 桥接：缺少导航依赖库 $so_f"
            return 1
        fi
    done

    for sym in _ZN16QCoreApplicationC1ERiPPci; do
        if ! grep -Fq "$sym" "$qt_so"; then
            echo "[cluster_eta] 跳过转向/ETA 桥接：$qt_so 缺少符号 $sym"
            return 1
        fi
    done
    for sym in _ZN13SensorPrivateC1EP7QObject _ZN20SensorFwkServiceImplC1EP7QObjectP13SensorPrivate; do
        if ! grep -Fq "$sym" "$sf_so"; then
            echo "[cluster_eta] 跳过转向/ETA 桥接：$sf_so 缺少符号 $sym"
            return 1
        fi
    done
    for sym in _ZN10InfoNavMsgC1EP16SensorFwkService _ZN10InfoNavMsg4sendEv _ZN12NavRosaceMsgC1EP16SensorFwkService _ZN12NavRosaceMsg4sendEv; do
        if ! grep -Fq "$sym" "$ne_so"; then
            echo "[cluster_eta] 跳过转向/ETA 桥接：$ne_so 缺少符号 $sym"
            return 1
        fi
    done

    echo "[cluster_eta] 校验通过：ipod-player 地址与导航库符号匹配，已启用转向/ETA 桥接"
    return 0
}

sync_mms_eta_dropin() {
    eta_dir="/etc/systemd/system/mms-device-monitor.service.d"
    eta_conf="$eta_dir/$ETA_DROPIN_NAME"
    if [ -f /opt/nac-cluster-map/libnacu06cpturns_cn.so ]; then
        if verify_eta_bridge_compat; then
            ensure_rw_for_rel "etc/dummy"
            ensure_dir_tracked "$eta_dir"
            cat > "$eta_conf" <<'EOF'
[Service]
Environment=LD_PRELOAD=/opt/nac-cluster-map/libnacu06cpturns_cn.so
Environment=NAC_IAP2_RG=1
EOF
            chmod 644 "$eta_conf" || true
            return 0
        fi
    fi
    if [ -f "$eta_conf" ]; then
        ensure_rw_for_rel "etc/dummy"
        rm -f "$eta_conf" 2>/dev/null || true
    fi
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

    while IFS="$(printf '\t')" read -r before after mode rel; do
        [ -n "$rel" ] || continue
        case "$before" in
            \#*) continue ;;
        esac
        total=$((total + 1))
        dst="/$rel"
        if [ -f "$dst" ]; then
            got=$(file_sha256 "$dst")
            if [ "$before" = "$after" ] && guard_sha_matches "$rel" "$dst" "$after" "$got"; then
                installed=$((installed + 1))
            elif [ "$got" = "$after" ]; then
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
    echo "CHECK_CPDEC=$(systemctl is-active "$CPDEC_SERVICE" 2>/dev/null || echo unknown)"
    echo "CHECK_DIPO=$(systemctl is-active oip-pi-dipo.service 2>/dev/null || echo unknown)"
    echo "CHECK_CARPLAY=$(systemctl is-active ovip-sys-conn-carplayapplication.service 2>/dev/null || echo unknown)"
    echo "CHECK_FB2=$([ -e /dev/fb2 ] && echo present || echo absent)"
}

run_backup() {
    require_stage_profile
    verify_platform
    mounts=$(list_active_target_mounts)
    [ -z "$mounts" ] || die "Active test mounts found; unmount/untest before backup: $mounts"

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
    [ -e /dev/fb2 ] || die "Missing /dev/fb2 on this NAC (no instrument cluster framebuffer)"
    [ -e /dev/mxc_ipu ] || die "Missing /dev/mxc_ipu on this NAC"
    mounts=$(list_active_target_mounts)
    [ -z "$mounts" ] || die "Active test mounts detected; run untest first: $mounts"

    acquire_lock
    UNDO_DIR=$(mktemp -d /tmp/nac-undo.XXXXXX) || { release_lock; die "Failed to create undo dir"; }
    : > "$UNDO_DIR/log"
    trap cleanup_install EXIT INT TERM

    need_root_rw=0
    need_mmc_rw=0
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
            guard_sha_matches "$rel" "$dst" "$after" "$got" || die "Guard target $dst SHA mismatch: got $got, expected $after"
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
            media/*) need_mmc_rw=1 ;;
            opt/*) ;;
            *) need_root_rw=1 ;;
        esac
    done < "$STAGE_DIR/profile.tsv"

    if [ "$need_root_rw" -eq 1 ]; then
        ensure_rw_for_rel "etc/dummy"
    fi
    if [ "$need_mmc_rw" -eq 1 ]; then
        ensure_rw_for_rel "media/dummy"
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

    wants_dir="/etc/systemd/system/multi-user.target.wants"
    for svc in "$CPDEC_SERVICE" "$SERVICE_NAME" "$AMAP_SERVICE" "$UI_SERVICE"; do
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
        [ -f "$dst" ] || die "Post-install verification failed: missing $dst"
        got=$(file_sha256 "$dst")
        [ "$got" = "$after" ] || die "Post-install SHA mismatch on $dst: $got != $after"
    done < "$STAGE_DIR/profile.tsv"

    # Keep the shared LD_PRELOAD of oip-pi-dipo.service in sync (the wireless
    # feature shares this drop-in file with us).
    sync_preload
    sync_mms_eta_dropin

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

    systemctl stop "$SERVICE_NAME" 2>/dev/null || true
    systemctl stop "$CPDEC_SERVICE" 2>/dev/null || true
    systemctl stop "$AMAP_SERVICE" 2>/dev/null || true
    systemctl stop "$UI_SERVICE" 2>/dev/null || true
    cleanup_runtime_state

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

    for svc in "$SERVICE_NAME" "$CPDEC_SERVICE" "$AMAP_SERVICE" "$UI_SERVICE"; do
        wants_link="/etc/systemd/system/multi-user.target.wants/$svc"
        if [ -L "$wants_link" ] || [ -e "$wants_link" ]; then
            ensure_rw_for_rel "etc/dummy"
            rm -f "$wants_link" || die "Failed to remove $wants_link"
        fi
    done

    if [ -f "$BACKUP_DIR/before-dir" ]; then
        sort -u "$BACKUP_DIR/before-dir" | while IFS="$(printf '\t')" read -r status dpath; do
            if [ "$status" = "absent" ] && [ -d "$dpath" ]; then
                rmdir "$dpath" 2>/dev/null || true
            fi
        done
    fi
    rmdir /opt/nac-cluster-map 2>/dev/null || true

    # Our files are gone: rebuild the shared LD_PRELOAD drop-in so the
    # wireless feature (if installed) keeps working through the same file.
    sync_preload
    sync_mms_eta_dropin
    rmdir /etc/systemd/system/oip-pi-dipo.service.d 2>/dev/null || true

    systemctl daemon-reload || true
    echo "RESTORE_OK=1"
}

run_untest() {
    require_stage_profile
    echo "Stopping CarPlay Cluster Map test services and removing RAM overlays..."
    systemctl stop "$SERVICE_NAME" 2>/dev/null || true
    systemctl stop "$CPDEC_SERVICE" 2>/dev/null || true
    systemctl stop "$UI_SERVICE" 2>/dev/null || true
    pkill -f "$TEST_DIR/opt/nac-cluster-map/nacu06-clustermap" 2>/dev/null || true
    pkill -f "$TEST_DIR/opt/nac-cluster-map/nacu06-cpdec" 2>/dev/null || true
    pkill -f "$TEST_DIR/opt/nac-cluster-map/nacu06-ui" 2>/dev/null || true
    pkill -f "$TEST_DIR/opt/nac-cluster-map/nacu06-nav-cn" 2>/dev/null || true

    rm -f "/run/systemd/system/$SERVICE_NAME" \
          "/run/systemd/system/$CPDEC_SERVICE" \
          "/run/systemd/system/$UI_SERVICE" \
          "/run/systemd/system/oip-pi-dipo.service.d/$DIPO_DROPIN_NAME" \
          "/run/systemd/system/mms-device-monitor.service.d/$ETA_DROPIN_NAME"
    rmdir "/run/systemd/system/oip-pi-dipo.service.d" "/run/systemd/system/mms-device-monitor.service.d" 2>/dev/null || true

    cleanup_runtime_state

    if is_mounted_exact /opt/nac-cluster-map/config; then
        umount /opt/nac-cluster-map/config || umount -l /opt/nac-cluster-map/config || true
    fi
    if is_mounted_exact "$TEST_DIR"; then
        umount "$TEST_DIR" || umount -l "$TEST_DIR" || true
    fi
    rm -rf "$TEST_DIR"

    sh "$STAGE_DIR/dipo-ram-preload.sh" || die "Failed to reconcile DIPO RAM preload"
    systemctl daemon-reload || true
    if [ -f "/etc/systemd/system/$SERVICE_NAME" ]; then
        systemctl start "$CPDEC_SERVICE" "$SERVICE_NAME" "$UI_SERVICE" 2>/dev/null || true
    fi
    if [ "$NO_RESTART" -eq 0 ]; then
        systemctl stop ovip-sys-conn-carplayapplication.service 2>/dev/null || true
        systemctl restart oip-pi-dipo.service || true
        sleep 1
        systemctl start ovip-sys-conn-carplayapplication.service 2>/dev/null || true
    fi
    echo "UNTEST_OK=1"
}

run_test() {
    require_stage_profile
    verify_platform
    [ -e /dev/fb2 ] || die "Missing /dev/fb2 on this NAC (no instrument cluster framebuffer)"
    [ -e /dev/mxc_ipu ] || die "Missing /dev/mxc_ipu on this NAC"
    run_untest >/dev/null 2>&1 || die "Failed to remove previous RAM overlays"

    mkdir -p "$TEST_DIR" || die "Failed to create $TEST_DIR"
    mount -t tmpfs -o size=12M tmpfs "$TEST_DIR" || die "Failed to mount tmpfs at $TEST_DIR"
    cp -a "$STAGE_DIR/files/." "$TEST_DIR/" || die "Failed to copy payload to tmpfs"

    base="$TEST_DIR/opt/nac-cluster-map"
    chmod 755 "$base/libnacu06cpalt.so" "$base/nacu06-cpdec" "$base/nacu06-clustermap" "$base/cluster-run.sh" "$base/nacu06-ui" "$base/libnacu06cpturns_cn.so" "$base/nacu06-nav-cn"
    chmod 644 "$base/config"

    mkdir -p /run/systemd/system /run/systemd/system/oip-pi-dipo.service.d /run/systemd/system/mms-device-monitor.service.d
    if verify_eta_bridge_compat; then
        cat > "/run/systemd/system/mms-device-monitor.service.d/$ETA_DROPIN_NAME" <<EOF
[Service]
Environment=LD_PRELOAD=$base/libnacu06cpturns_cn.so
Environment=NAC_IAP2_RG=1
EOF
    fi

    sh "$base/cluster-run.sh" init-cp "$base"

    cat > "/run/systemd/system/$CPDEC_SERVICE" <<EOF
[Unit]
Description=NAC CN Wave 4 06 CarPlay Cluster Decoder (RAM test)
After=dlt.service

[Service]
UMask=0000
ExecStart=/bin/sh $base/cluster-run.sh cpdecoder $base
ExecStopPost=-/bin/sh -c '$base/nacu06-cpdec --restore --frame /tmp/nacu06-cluster-frame >> /tmp/nacu06-cpdec.log 2>&1'
Nice=5
TimeoutStopSec=8
Restart=always
RestartSec=3
EOF

    cat > "/run/systemd/system/$SERVICE_NAME" <<EOF
[Unit]
Description=NAC CN Wave 4 06 CarPlay Instrument Cluster Display (RAM test)
Wants=$CPDEC_SERVICE
After=dlt.service $CPDEC_SERVICE

[Service]
ExecStart=/bin/sh $base/cluster-run.sh display $base
TimeoutStopSec=8
Restart=always
RestartSec=5
EOF

    cat > "/run/systemd/system/$UI_SERVICE" <<EOF
[Unit]
Description=NAC CN Wave 4 06 On-Screen Cluster Calibration UI (RAM test)
After=wayland.service $SERVICE_NAME

[Service]
ExecStart=$base/nacu06-ui
ExecStopPost=-/bin/sh -c 'echo 4 > /sys/class/graphics/fb1/blank 2>/dev/null || true'
TimeoutStopSec=5
StandardOutput=null
Restart=always
RestartSec=3
EOF

    cat > "/run/systemd/system/oip-pi-dipo.service.d/$DIPO_DROPIN_NAME" <<EOF
[Service]
ExecStartPre=-/bin/sh $base/cluster-run.sh init-cp $base
EOF

    sh "$STAGE_DIR/dipo-ram-preload.sh" || die "Failed to reconcile DIPO RAM preload"
    systemctl daemon-reload
    if [ -f /opt/nac-cluster-map/config ]; then
        # /etc/systemd/system units shadow /run/systemd/system when persistently installed;
        # bind-mount the RAM config over /opt so the installed units pick up the test parameters.
        mount --bind "$base/config" /opt/nac-cluster-map/config || die "Failed to bind-mount RAM config over /opt/nac-cluster-map/config"
    fi
    systemctl restart "$CPDEC_SERVICE"
    systemctl restart "$SERVICE_NAME"
    systemctl restart "$UI_SERVICE"
    if [ "$NO_RESTART" -eq 0 ]; then
        systemctl stop ovip-sys-conn-carplayapplication.service 2>/dev/null || true
        systemctl restart oip-pi-dipo.service
        systemctl restart mms-device-monitor.service 2>/dev/null || true
        sleep 1
        systemctl start ovip-sys-conn-carplayapplication.service 2>/dev/null || true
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
