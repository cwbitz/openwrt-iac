#!/bin/sh
set -eu

if [ "$(id -u)" != "0" ]; then
    echo "ERROR: storage-resize must run as root"
    exit 1
fi

fstype=$(awk '$2 == "/" { print $3; exit }' /proc/mounts)
if [ "$fstype" != "ext4" ]; then
    echo "SKIP: root filesystem is ${fstype:-unknown}, not ext4"
    exit 0
fi

root_opts=$(awk '$2 == "/" { print $4; exit }' /proc/mounts)
case ",$root_opts," in
    *,ro,*) echo "Remounting / read-write"; mount -o remount,rw / ;;
esac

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

part_num=$(cat "/sys/class/block/$part/partition")
disk_sectors=$(cat "/sys/class/block/$disk/size")
part_start=$(cat "/sys/class/block/$part/start")
part_sectors=$(cat "/sys/class/block/$part/size")
part_end=$((part_start + part_sectors))
free_mb=$(((disk_sectors - part_end) / 2048))
min_free_mb=${OWRT_STORAGE_RESIZE_MIN_FREE_MB:-64}

parted_bin=$(command -v parted || true)
resize2fs_bin=$(command -v resize2fs || true)
if [ -z "$parted_bin" ] || [ -z "$resize2fs_bin" ]; then
    echo "ERROR: parted and resize2fs are required"
    exit 1
fi

grow=0
if [ "$free_mb" -ge "$min_free_mb" ]; then
    grow=1
    for other in /sys/class/block/"$disk"*; do
        [ -f "$other/partition" ] || continue
        other_name=$(basename "$other")
        [ "$other_name" = "$part" ] && continue
        other_start=$(cat "$other/start")
        if [ "$other_start" -ge "$part_end" ]; then
            echo "SKIP: partition $other_name starts after /dev/$part; refusing to grow"
            grow=0
            break
        fi
    done
fi

if [ "$grow" = "1" ]; then
    echo "Growing /dev/$part (partition $part_num of /dev/$disk) by ${free_mb} MiB"
    "$parted_bin" -s "/dev/$disk" resizepart "$part_num" 100%
    if command -v partx >/dev/null 2>&1; then
        partx -u "/dev/$disk" || true
    fi
else
    echo "Partition /dev/$part does not need growth (${free_mb} MiB free)"
fi

resize_out=$("$resize2fs_bin" "/dev/$part" 2>&1)
printf '%s\n' "$resize_out"
case "$resize_out" in
    *"Nothing to do"*) ;;
    *) echo "__CHANGED__" ;;
esac
