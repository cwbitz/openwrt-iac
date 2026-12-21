#!/bin/sh
# Re-render the router-mode self-protection rule from the router's own global
# addresses and reload honk when it changed. The addresses follow the ISP
# prefix delegation, so a static rule cannot cover them.
set -eu

out=/etc/honk/05-self-protection.dae
tmp="$out.tmp"

[ -x /etc/init.d/honk ] || exit 0
[ "$(uci -q get honk.config.enabled)" = "1" ] || exit 0
[ "$(uci -q get honk.config.config_file)" = "/etc/honk/config.dae" ] || exit 0

addrs=$(
	ip -o addr show scope global 2>/dev/null \
		| awk '$2 != "lo" && $2 !~ /^dae/ {print $4}' \
		| cut -d/ -f1 \
		| grep -E '^[0-9A-Fa-f:.]+$' \
		| sort -u
)
list=$(printf '%s\n' "$addrs" | awk 'NF {printf "%s%s", sep, $0; sep=", "}')

if [ -n "$list" ]; then
	printf '%s\n' \
		"# Rendered by honk-self-protection from the router's own addresses." \
		"routing {" \
		"    dip($list) -> direct(must)" \
		"}" >"$tmp"
else
	printf '%s\n' "# honk-self-protection: no global addresses yet" >"$tmp"
fi

if [ -f "$out" ] && cmp -s "$tmp" "$out"; then
	rm -f "$tmp"
	exit 0
fi

mv "$tmp" "$out"
chmod 0600 "$out"
/etc/init.d/honk reload >/dev/null 2>&1 || logger -t honk "self-protection reload failed"
exit 0
