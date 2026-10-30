#!/bin/sh
set -eu

[ "${OWRT_HONK_ENABLED:-false}" = "true" ] || { echo "__OK__"; exit 0; }

feed_base="https://openwrt.daeuniverse.org"
key_file="/etc/apk/keys/daeuniverse.pem"
repo_file="/etc/apk/repositories.d/daeuniverse.list"
changed=0

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

running() {
    ubus call service list '{"name":"honk"}' 2>/dev/null \
        | jsonfilter -q -e '@.honk.instances[*].running' 2>/dev/null \
        | grep -q true
}

pkg_installed() {
    apk list --installed 2>/dev/null | grep -q "^$1-"
}

fetch() {
    if command -v wget >/dev/null 2>&1; then
        wget -qO "$2" "$1"
    elif command -v curl >/dev/null 2>&1; then
        curl -fsSL "$1" -o "$2"
    else
        fail "neither wget nor curl is available to fetch $1."
    fi
}

command -v apk >/dev/null 2>&1 \
    || fail "honk is published as an apk feed for OpenWrt 25.12+ and this device uses opkg; upgrade the firmware or install honk manually."

[ -r /etc/openwrt_release ] \
    || fail "/etc/openwrt_release is missing; cannot derive the feed release, architecture and target."
. /etc/openwrt_release

release="${DISTRIB_RELEASE%.*}"
case "$release" in
    [0-9]*.[0-9]*) ;;
    *) fail "DISTRIB_RELEASE '$DISTRIB_RELEASE' does not map to a daeuniverse feed release; the feed covers OpenWrt 25.12 and newer." ;;
esac

kernel="$(uname -r)"
major="${kernel%%.*}"
minor="${kernel#*.}"
minor="${minor%%.*}"
case "$major$minor" in
    ''|*[!0-9]*) fail "cannot parse the kernel version '$kernel'." ;;
esac
if [ "$major" -lt 6 ] || { [ "$major" -eq 6 ] && [ "$minor" -lt 12 ]; }; then
    fail "honk needs Linux 6.12+ for its eBPF datapath; this kernel is $kernel."
fi

repos="@daeuniverse $feed_base/$release/packages/$DISTRIB_ARCH/packages.adb"
if [ ! -e /sys/kernel/btf/vmlinux ] && [ ! -e /usr/lib/debug/boot/vmlinux ]; then
    repos="$repos
@daeuniverse $feed_base/$release/kmods/$DISTRIB_RELEASE/$DISTRIB_TARGET/packages.adb"
fi

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT

mkdir -p /etc/apk/keys /etc/apk/repositories.d
fetch "$feed_base/public-key.pem" "$tmp" || fail "could not download $feed_base/public-key.pem."
grep -q 'BEGIN PUBLIC KEY' "$tmp" || fail "$feed_base/public-key.pem did not return an apk signing key."
if [ ! -f "$key_file" ] || ! cmp -s "$tmp" "$key_file"; then
    cp "$tmp" "$key_file"
    chmod 0644 "$key_file"
    changed=1
fi

printf '%s\n' "$repos" > "$tmp"
if [ ! -f "$repo_file" ] || ! cmp -s "$tmp" "$repo_file"; then
    cp "$tmp" "$repo_file"
    chmod 0644 "$repo_file"
    changed=1
fi

apk update >/dev/null \
    || fail "apk update failed; check $repo_file and whether $DISTRIB_RELEASE/$DISTRIB_TARGET ($DISTRIB_ARCH) is published at $feed_base/en/"

installed_now=0
if ! pkg_installed honk || ! pkg_installed luci-app-honk; then
    apk add honk@daeuniverse luci-app-honk@daeuniverse >/dev/null \
        || fail "installing honk failed; $DISTRIB_RELEASE/$DISTRIB_TARGET ($DISTRIB_ARCH) may have no package in the daeuniverse feed. See $feed_base/en/"
    changed=1
    installed_now=1
fi

for name in geoip geosite; do
    target="/usr/share/v2ray/$name.dat"
    [ -s "$target" ] && continue
    mkdir -p /usr/share/v2ray
    if [ -s "/usr/share/xray/$name.dat" ]; then
        ln -sf "/usr/share/xray/$name.dat" "$target"
        changed=1
        continue
    fi
    base="${OWRT_HONK_GEODATA_BASE:-}"
    [ -n "$base" ] \
        || fail "no usable $name.dat on this device and honk_geodata_base_url is empty; install the v2ray-geo* packages or set that knob."
    fetch "$base/$name.dat" "$target.tmp" || fail "could not download $base/$name.dat."
    [ "$(wc -c < "$target.tmp")" -gt 100000 ] \
        || { rm -f "$target.tmp"; fail "$base/$name.dat is too small to be a geodata asset."; }
    mv "$target.tmp" "$target"
    changed=1
done

mkdir -p /usr/share/honk
for name in geoip geosite; do
    link="/usr/share/honk/$name.dat"
    [ -s "$link" ] && continue
    ln -sf "/usr/share/v2ray/$name.dat" "$link"
    changed=1
done

[ -f /etc/config/honk ] || fail "the honk package installed no /etc/config/honk."
[ -x /etc/init.d/honk ] || fail "the honk package installed no /etc/init.d/honk."

# Record the package's own default configuration, so the seed step can tell it
# apart from a file the operator or the Doona UI has written.
if [ "$installed_now" = "1" ] && [ -f /etc/honk/config.dae ]; then
    md5sum /etc/honk/config.dae | cut -d' ' -f1 > /etc/honk/.config.dae.pkg
fi

if [ "$changed" = "1" ]; then
    echo "__CHANGED__"
else
    echo "__OK__"
fi
