#!/bin/sh
# OpenWrt SQM (cake/piece_of_cake) configuration. The shaping rate is derived
# from the minimum of three speed tests per direction times a shaping factor.
# The link-layer overhead is calculated from the physical link type and the ISP
# VLAN tagging (or taken from an explicit override). Idempotent.
set -eu

[ "${OWRT_SQM_ENABLED:-true}" = "true" ] || { echo "__OK__"; exit 0; }

if [ -z "${OWRT_SQM_DL_TESTS:-}" ] || [ -z "${OWRT_SQM_UL_TESTS:-}" ]; then
    echo "WARNING: SQM speed-test baselines are empty; skipping SQM setup." >&2
    echo "__SKIPPED__"
    exit 0
fi

# --- Baselines (minimum of the provided tests) --------------------------------
min_of() {
    printf '%s\n' "$@" | sort -n | head -n1
}
dl_baseline="$(min_of $OWRT_SQM_DL_TESTS)"
ul_baseline="$(min_of $OWRT_SQM_UL_TESTS)"

# --- Shaping factor (0.90 - 0.99) -> integer percent --------------------------
factor="${OWRT_SQM_SHAPING_FACTOR:-0.95}"
pct="${factor#0.}"
[ "${#pct}" -eq 1 ] && pct=$(( pct * 10 ))

dl_rate=$(( dl_baseline * 1000 * pct / 100 ))
ul_rate=$(( ul_baseline * 1000 * pct / 100 ))

# --- WAN interface (default route) -------------------------------------------
wan_iface="$(ip route 2>/dev/null | awk '/^default/ {print $5; exit}' || true)"
[ -n "$wan_iface" ] || { echo "ERROR: unable to detect the WAN interface." >&2; exit 1; }

# --- Link-layer overhead ------------------------------------------------------
if [ -n "${OWRT_SQM_OVERHEAD_OVERRIDE:-}" ]; then
    overhead="$OWRT_SQM_OVERHEAD_OVERRIDE"
else
    pppoe_overhead=8
    case "${OWRT_SQM_LINK_TYPE:-ftth}" in
        ftth) extra=0 ;;
        vdsl2) extra=6 ;;
        adsl) extra=36 ;;
        *) echo "ERROR: unknown sqm_link_type '${OWRT_SQM_LINK_TYPE}'." >&2; exit 1 ;;
    esac
    case "${OWRT_SQM_ISP_VLAN:-single}" in
        none) vlan=0 ;;
        single) vlan=4 ;;
        qinq) vlan=8 ;;
        *) echo "ERROR: unknown sqm_isp_vlan '${OWRT_SQM_ISP_VLAN}'." >&2; exit 1 ;;
    esac
    overhead=$(( pppoe_overhead + extra + vlan ))
fi

# --- Apply (only commit when the queue configuration differs) ------------------
before="$(uci export sqm 2>/dev/null | md5sum)"

uci set sqm.wan=queue
uci set sqm.wan.enabled='1'
uci set sqm.wan.interface="$wan_iface"
uci set sqm.wan.download="$dl_rate"
uci set sqm.wan.upload="$ul_rate"
uci set sqm.wan.debug_logging='1'
uci set sqm.wan.verbosity='5'
uci set sqm.wan.qdisc='cake'
uci set sqm.wan.script='piece_of_cake.qos'
uci set sqm.wan.qdisc_advanced='1'
uci set sqm.wan.squash_dscp='0'
uci set sqm.wan.squash_ingress='0'
uci set sqm.wan.ingress_ecn='ECN'
uci set sqm.wan.egress_ecn='ECN'
uci set sqm.wan.qdisc_really_really_advanced='1'
uci set sqm.wan.itarget='auto'
uci set sqm.wan.etarget='auto'
uci set sqm.wan.iqdisc_opts='diffserv4 dual-dsthost nat ingress'
uci set sqm.wan.eqdisc_opts='diffserv4 dual-srchost nat'
uci set sqm.wan.linklayer='ethernet'
uci set sqm.wan.overhead="$overhead"

after="$(uci export sqm 2>/dev/null | md5sum)"
if [ "$before" != "$after" ]; then
    uci commit sqm
    service sqm enable 2>/dev/null || true
    service sqm restart 2>/dev/null || true
    echo "SQM applied: WAN ${wan_iface}, down ${dl_rate} kbit/s, up ${ul_rate} kbit/s, overhead ${overhead} B."
    echo "__CHANGED__"
else
    uci revert sqm 2>/dev/null || true
    echo "__OK__"
fi
