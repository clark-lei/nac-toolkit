#!/bin/sh
# Reconcile the two supported DIPO modules outside systemd startup.
set -eu
root=${NACU_ROOT:-}
dropins="$root/run/systemd/system/oip-pi-dipo.service.d"
# The distinct, later name also takes precedence over the persistent /etc drop-in.
output="$dropins/zz-nacu-ram-preload.conf"
previous="$dropins/zz-nacu-preload.conf"
cluster_ram="$root/tmp/nac-cluster-map-test/opt/nac-cluster-map/libnacu06cpalt.so"
wireless_ram="$root/tmp/nac-wireless-carplay-test/opt/nac-wireless-carplay/libnacu02dipo.so"
cluster_disk="$root/opt/nac-cluster-map/libnacu06cpalt.so"
wireless_disk="$root/opt/nac-wireless-carplay/libnacu02dipo.so"

if [ ! -f "$cluster_ram" ] && [ ! -f "$wireless_ram" ]; then
    rm -f "$output" "$previous"
    exit 0
fi

libs=""
for module in cluster wireless; do
    case "$module" in
        cluster) ram="$cluster_ram"; disk="$cluster_disk" ;;
        wireless) ram="$wireless_ram"; disk="$wireless_disk" ;;
    esac
    if [ -f "$ram" ]; then
        selected=$ram
    elif [ -f "$disk" ]; then
        selected=$disk
    else
        continue
    fi
    libs="${libs:+$libs:}$selected"
    encoder="${selected%/*}/libfdk_eld_enc.so"
    if [ "$module" = wireless ] && [ -f "$encoder" ]; then
        libs="$libs:$encoder"
    fi
done
mkdir -p "$dropins"
tmp=$(mktemp "$dropins/.nacu-preload.XXXXXX")
trap 'rm -f "$tmp"' EXIT
printf '[Service]\nEnvironment="LD_PRELOAD=%s"\n' "$libs" > "$tmp"
mv -f "$tmp" "$output"
rm -f "$previous"
