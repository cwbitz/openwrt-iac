#!/bin/sh

[ "$ACTION" = ifup ] || [ "$ACTION" = ifupdate ] || exit 0
[ -n "$DEVICE" ] || exit 0

. /lib/functions.sh
config_load mdns_repeater
matched=0
match_device() {
	[ "$1" = "$DEVICE" ] && matched=1
	return 0
}
config_list_foreach main interface match_device
[ "$matched" = 1 ] || exit 0

[ -x /etc/init.d/mdns-repeater ] || exit 0
/etc/init.d/mdns-repeater enabled || exit 0

/etc/init.d/mdns-repeater restart >/dev/null 2>&1 || true
