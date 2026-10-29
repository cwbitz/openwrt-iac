#!/bin/sh
set -u
trap '' HUP

cfg=/etc/honk/config.dae
new=/etc/honk/config.dae.new
val=/etc/honk/validate.dae
vdir=/tmp/honk-validate
vlog=/tmp/honk-validate.log
err_file=/tmp/.honk-config.err

fail() {
    echo "ERROR: $*" >&2
    printf '%s\n' "$*" > "$err_file" 2>/dev/null || true
    exit 1
}

running() {
    ubus call service list '{"name":"honk"}' 2>/dev/null \
        | jsonfilter -q -e '@.honk.instances[*].running' 2>/dev/null \
        | grep -q true
}

rm -f "$err_file"
[ -f "$new" ] || fail "$new is missing; the configuration upload failed."

if [ -f "$cfg" ] && cmp -s "$new" "$cfg"; then
    rm -f "$new"
    if running; then
        echo "__OK__"
        exit 0
    fi
    /etc/init.d/honk enable >/dev/null 2>&1 || true
    [ "$(uci -q get honk.config.enabled)" = "1" ] || { uci set honk.config.enabled=1; uci commit honk; }
    /etc/init.d/honk start >/dev/null 2>&1 || true
    i=0
    while [ "$i" -lt 10 ] && ! running; do
        sleep 1
        i=$((i + 1))
    done
    running || fail "honk is not running and did not start; check 'logread -e honk'."
    echo "__CHANGED__"
    exit 0
fi

[ -f "$val" ] || fail "$val is missing; the validation copy upload failed."

echo "== mock validation =="
rm -rf "$vdir" "$vlog"
honk-core --mock-ebpf -c "$val" --data-dir "$vdir" --disable-timestamp >"$vlog" 2>&1 &
pid=$!
i=0
while [ "$i" -lt 90 ]; do
    grep -qE "honk-core is running|fatal error|Error:" "$vlog" && break
    sleep 1
    i=$((i + 1))
done
sleep 3
kill -TERM "$pid" 2>/dev/null
sleep 3
kill -KILL "$pid" 2>/dev/null

if ! grep -q "honk-core is running" "$vlog"; then
    tail -25 "$vlog" >&2
    fail "the new configuration did not start in mock mode; nothing was applied (log: $vlog)."
fi
if grep -qE "(^| )ERROR |fatal error" "$vlog"; then
    grep -E "ERROR |fatal error" "$vlog" | tail -5 >&2
    fail "the new configuration logged an error in mock mode; nothing was applied (log: $vlog)."
fi
grep -qE "Loaded [1-9][0-9]* nodes" "$vlog" \
    || fail "the new configuration loaded no nodes (a subscription fetch failure?); nothing was applied (log: $vlog)."
grep -qE "Group 'HK' resolved [1-9]" "$vlog" \
    || fail "the fallback group HK has no nodes; refusing to apply a fail-closed routing table (log: $vlog)."
echo "validation ok"
rm -rf "$vdir"

echo "== apply =="
for svc in dae daed; do
    if [ -x "/etc/init.d/$svc" ] \
       && ubus call service list "{\"name\":\"$svc\"}" 2>/dev/null \
          | jsonfilter -q -e "@.$svc.instances[*].running" 2>/dev/null \
          | grep -q true; then
        fail "$svc is running; honk and dae share the dae0/daens datapath. Stop and disable it (/etc/init.d/$svc stop; /etc/init.d/$svc disable), then re-run."
    fi
done

backup="/root/$(date +%Y%m%d-%H%M%S)-config.dae.pre-iac"
cp -a "$cfg" "$backup" 2>/dev/null || true
cat "$new" > "$cfg"
rm -f "$new" "$val"
chmod 0600 "$cfg"
uci set honk.config.enabled=1
uci commit honk
/etc/init.d/honk enable >/dev/null 2>&1 || true
/etc/init.d/honk restart >/dev/null 2>&1 || true
sleep 20

echo "== probes =="
ok=1
running || { echo "FAIL running"; ok=0; }
ping -c1 -W3 223.5.5.5 >/dev/null 2>&1 || { echo "FAIL wan-ping"; ok=0; }
nslookup openwrt.org 127.0.0.1 >/dev/null 2>&1 || { echo "FAIL lan-dns"; ok=0; }
wget -qO /dev/null --timeout=10 https://www.baidu.com/ 2>/dev/null || { echo "FAIL cn-https"; ok=0; }
wget -qO /dev/null --timeout=15 https://www.cloudflare.com/ 2>/dev/null || { echo "FAIL proxy-https"; ok=0; }

if [ "$ok" -eq 1 ]; then
    echo "__CHANGED__"
    exit 0
fi

echo "== rollback =="
/etc/init.d/honk stop >/dev/null 2>&1 || true
[ -f "$backup" ] && cat "$backup" > "$cfg"
uci set honk.config.enabled=0
uci commit honk
fail "post-apply probes failed; honk is stopped and the previous configuration is restored ($backup)."
