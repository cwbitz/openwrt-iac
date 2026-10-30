#!/bin/sh
# Remove honk's NFQUEUE nftables table once nothing can consume queue 320, so a
# stopped, crashed or wedged honk cannot blackhole LAN UDP.
#
# Signals: the honk-core process, procd's service state, and (when the kernel
# exposes it) the NFQUEUE listener list. A live honk that never registers the
# queue gets a longer grace period before the table is removed.

table=honk_nfqueue
queue=320
queue_proc=/proc/net/netfilter/nfnetlink_queue
gone=0
stalled=0

honk_process() {
    pidof honk-core >/dev/null 2>&1
}

honk_service() {
    ubus call service list '{"name":"honk"}' 2>/dev/null \
        | jsonfilter -q -e '@.honk.instances[*].running' 2>/dev/null \
        | grep -q true
}

queue_listener() {
    # When the kernel exposes the queue list, trust it; otherwise stay
    # conservative and treat honk as healthy while its process lives.
    [ -r "$queue_proc" ] || return 0
    grep -qE "^ *$queue " "$queue_proc"
}

drop_table() {
    nft delete table inet "$table" >/dev/null 2>&1 || true
    logger -t honk-nfqueue-guard "removed inet $table (no consumer for queue $queue)"
    gone=0
    stalled=0
}

while :; do
    if ! nft list table inet "$table" >/dev/null 2>&1; then
        gone=0
        stalled=0
    elif queue_listener; then
        gone=0
        stalled=0
    elif honk_process || honk_service; then
        # honk is alive but not consuming the queue yet (startup) or stuck.
        stalled=$((stalled + 1))
        gone=0
        [ "$stalled" -ge 6 ] && drop_table
    else
        gone=$((gone + 1))
        stalled=0
        [ "$gone" -ge 2 ] && drop_table
    fi
    sleep 5
done
