#!/bin/sh
set -eu

MOUNTPOINT=${OWRT_STORAGE_DATA_MOUNTPOINT:-/data}
FSTYPE=${OWRT_STORAGE_DATA_FSTYPE:-ext4}
LABEL=${OWRT_STORAGE_DATA_LABEL:-data}
MIN_FREE_MB=${OWRT_STORAGE_DATA_MIN_FREE_MB:-256}

if [ "$(id -u)" != "0" ]; then
    echo "ERROR: storage-data must run as root"
    exit 1
fi

if [ ! -x /etc/init.d/fstab ]; then
    echo "ERROR: block-mount is required (install the block-mount package)"
    exit 1
fi
[ -f /etc/config/fstab ] || touch /etc/config/fstab

is_mounted() {
    awk -v m="$MOUNTPOINT" '$2 == m { found=1 } END { exit !found }' /proc/mounts
}

if is_mounted; then
    echo "OK: $MOUNTPOINT is already mounted"
    exit 0
fi

cfg=""
line=$(uci -q show fstab 2>/dev/null | grep -F ".target='$MOUNTPOINT'" | head -n 1 || true)
if [ -n "$line" ]; then
    cfg=${line#fstab.}
    cfg=${cfg%%.target=*}
fi

if [ -n "$cfg" ]; then
    dev=$(uci -q get "fstab.$cfg.device" || true)
    if [ -z "$dev" ] || [ ! -b "$dev" ]; then
        echo "ERROR: fstab entry $cfg targets $MOUNTPOINT but device '$dev' is missing"
        exit 1
    fi
    mkdir -p "$MOUNTPOINT"
    uci set "fstab.$cfg.enabled=1"
    uci commit fstab
    /etc/init.d/fstab enable >/dev/null 2>&1 || true
    mount "$dev" "$MOUNTPOINT" 2>/dev/null || true
    if ! is_mounted; then
        echo "ERROR: failed to mount $dev at $MOUNTPOINT"
        exit 1
    fi
    echo "Mounted existing data partition $dev at $MOUNTPOINT"
    echo "__CHANGED__"
    exit 0
fi

majmin=$(awk '$5 == "/" { print $3; exit }' /proc/self/mountinfo)
if [ -z "$majmin" ]; then
    echo "ERROR: cannot determine the root block device"
    exit 1
fi

sys_path=$(readlink -f "/sys/dev/block/$majmin")
if [ -z "$sys_path" ] || [ ! -d "$sys_path" ]; then
    echo "ERROR: no sysfs entry for root device $majmin"
    exit 1
fi

part=$(basename "$sys_path")
disk=$(basename "$(dirname "$sys_path")")
if [ ! -f "/sys/class/block/$part/partition" ]; then
    echo "SKIP: root device $part is not a partition"
    exit 0
fi

disk_sectors=$(cat "/sys/class/block/$disk/size")
last_end=0
max_num=0
for p in /sys/class/block/"$disk"*; do
    [ -f "$p/partition" ] || continue
    start=$(cat "$p/start")
    size=$(cat "$p/size")
    end=$((start + size))
    num=$(cat "$p/partition")
    if [ "$end" -gt "$last_end" ]; then
        last_end=$end
    fi
    if [ "$num" -gt "$max_num" ]; then
        max_num=$num
    fi
done

free_mb=$(((disk_sectors - last_end) / 2048))
if [ "$free_mb" -lt "$MIN_FREE_MB" ]; then
    echo "SKIP: only ${free_mb} MiB free on /dev/$disk (< ${MIN_FREE_MB} MiB)"
    exit 0
fi

parted_bin=$(command -v parted || true)
if [ -z "$parted_bin" ]; then
    echo "ERROR: parted is required"
    exit 1
fi
if ! command -v partx >/dev/null 2>&1; then
    echo "ERROR: partx is required (install partx-utils)"
    exit 1
fi

case "$FSTYPE" in
    ext4)
        if command -v mkfs.ext4 >/dev/null 2>&1; then
            mkfs_cmd="mkfs.ext4 -F -L $LABEL"
        elif command -v mke2fs >/dev/null 2>&1; then
            mkfs_cmd="mke2fs -F -t ext4 -L $LABEL"
        else
            echo "ERROR: mkfs.ext4 or mke2fs is required"
            exit 1
        fi
        ;;
    f2fs)
        if command -v mkfs.f2fs >/dev/null 2>&1; then
            mkfs_cmd="mkfs.f2fs -l $LABEL"
        else
            echo "ERROR: mkfs.f2fs is required"
            exit 1
        fi
        ;;
    *)
        echo "ERROR: unsupported fstype $FSTYPE"
        exit 1
        ;;
esac

start=$((last_end + 1))
newpart_num=$((max_num + 1))
newpart=""
created=0
cfg_created=0

cleanup() {
    if [ "$created" = "1" ]; then
        umount "$MOUNTPOINT" 2>/dev/null || true
        if [ -n "$newpart_num" ]; then
            "$parted_bin" -s "/dev/$disk" rm "$newpart_num" >/dev/null 2>&1 || true
            partx -u "/dev/$disk" >/dev/null 2>&1 || true
        fi
    fi
    if [ "$cfg_created" = "1" ]; then
        uci -q delete "fstab.$cfg" >/dev/null 2>&1 || true
        uci commit fstab >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT INT TERM

echo "Creating a data partition on /dev/$disk (${free_mb} MiB free)"
"$parted_bin" -s -a optimal "/dev/$disk" mkpart primary "$FSTYPE" "${start}s" 100%
created=1
partx -u "/dev/$disk" >/dev/null 2>&1 || true

for p in /sys/class/block/"$disk"*; do
    [ -f "$p/partition" ] || continue
    p_start=$(cat "$p/start")
    if [ "$p_start" -ge "$start" ]; then
        newpart=$(basename "$p")
        newpart_num=$(cat "$p/partition")
        break
    fi
done
if [ -z "$newpart" ] || [ ! -b "/dev/$newpart" ]; then
    echo "ERROR: the new partition did not appear"
    exit 1
fi

echo "Formatting /dev/$newpart as $FSTYPE (label $LABEL)"
# shellcheck disable=SC2086
$mkfs_cmd "/dev/$newpart" >/dev/null

mkdir -p "$MOUNTPOINT"
cfg=$(uci add fstab mount) || {
    echo "ERROR: cannot add a mount section to /etc/config/fstab"
    exit 1
}
cfg_created=1
uci set "fstab.$cfg.target=$MOUNTPOINT"
uci set "fstab.$cfg.device=/dev/$newpart"
uci set "fstab.$cfg.fstype=$FSTYPE"
uci set "fstab.$cfg.enabled=1"
uci commit fstab
/etc/init.d/fstab enable >/dev/null 2>&1 || true
mount "/dev/$newpart" "$MOUNTPOINT" 2>/dev/null || true
if ! is_mounted; then
    echo "ERROR: failed to mount /dev/$newpart at $MOUNTPOINT"
    exit 1
fi

created=0
cfg_created=0
echo "Created and mounted /dev/$newpart at $MOUNTPOINT"
echo "__CHANGED__"
