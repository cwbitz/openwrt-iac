#!/bin/sh
# The policy table's default route is bound to the transit device and disappears
# with it, while a service restart that raced the interface leaves the policy
# half-applied. Re-apply the policy whenever the transit interface comes back.

[ "$ACTION" = ifup ] || exit 0
[ "$INTERFACE" = xproxy ] || exit 0

/usr/sbin/external-proxy
