#!/bin/sh
set -eu

work_dir="${OWRT_AGH_WORK_DIR:-/var/lib/adguardhome}"

case "$work_dir" in
    /data/*)
        if ! awk '$2 == "/data" { found=1 } END { exit !found }' /proc/mounts; then
            echo "SKIP: $work_dir requested but /data is not mounted (storage_data has not created it)"
            exit 0
        fi
        ;;
esac

if [ ! -f /etc/config/adguardhome ]; then
    echo "SKIP: /etc/config/adguardhome is missing"
    exit 0
fi

current=$(uci -q get adguardhome.config.work_dir || true)
changed=0

if [ "$current" != "$work_dir" ]; then
    uci set adguardhome.config.work_dir="$work_dir"
    uci commit adguardhome
    changed=1
fi

if [ ! -d "$work_dir" ]; then
    mkdir -p "$work_dir"
    chown adguardhome:adguardhome "$work_dir" 2>/dev/null || true
    chmod 0700 "$work_dir"
    changed=1
fi

if [ "$work_dir" != "/var/lib/adguardhome" ] && [ -d /var/lib/adguardhome ] && [ ! -e "$work_dir/data" ]; then
    cp -a /var/lib/adguardhome/. "$work_dir"/ 2>/dev/null || true
    chown -R adguardhome:adguardhome "$work_dir" 2>/dev/null || true
    changed=1
fi

if [ "$changed" = "1" ]; then
    /etc/init.d/adguardhome restart >/dev/null 2>&1 || true
    echo "__CHANGED__"
else
    echo "__OK__"
fi
