#!/bin/sh
# openNDS captive-portal slice. Rebuilds the managed UCI options in
# /etc/config/opennds, deploys the local PHP FAS assets (base64 payloads passed
# through the environment) and points openNDS at a local or remote FAS. The
# portal is restarted only when the rendered config or the FAS assets changed.
# fwhook_enabled keeps the portal working across fw4 (nftables) restarts.
set -eu

[ "${OWRT_OPENNDS_ENABLED:-false}" = "true" ] || { echo "__OK__"; exit 0; }

mode="${OWRT_OPENNDS_FAS_MODE:-local}"
iface="${OWRT_OPENNDS_IFACE:-guests}"
iface_ip="${OWRT_OPENNDS_IFACE_IP:-}"
gw_name="${OWRT_OPENNDS_GATEWAY_NAME:-Guest WiFi}"
gw_port="${OWRT_OPENNDS_GATEWAY_PORT:-2050}"
gw_fqdn="${OWRT_OPENNDS_GATEWAY_FQDN:-status.client}"
fasport="${OWRT_OPENNDS_FAS_PORT:-2080}"
faspath="${OWRT_OPENNDS_FAS_PATH:-/fas-aes.php}"
secure="${OWRT_OPENNDS_FAS_SECURE_ENABLED:-2}"
fas_host="${OWRT_OPENNDS_FAS_HOST:-}"
faskey="${OWRT_OPENNDS_FAKEY:-}"

[ -f /etc/config/opennds ] || { echo "ERROR: /etc/config/opennds missing (install opennds first)." >&2; exit 1; }
[ -n "$faskey" ] || { echo "ERROR: opennds faskey is empty (vault secret missing)." >&2; exit 1; }
if [ "$mode" = "remote" ] && [ -z "$fas_host" ]; then
    echo "ERROR: remote FAS mode requires opennds_fas_host." >&2
    exit 1
fi

changed=0

decode_b64() {
    dest="$2"
    tmp="$(mktemp)"
    printf '%s' "$1" | openssl base64 -d -A > "$tmp"
    if [ -f "$dest" ] && cmp -s "$tmp" "$dest"; then
        rm -f "$tmp"
        return 0
    fi
    mkdir -p "$(dirname "$dest")"
    cp "$tmp" "$dest"
    rm -f "$tmp"
    changed=1
    return 0
}

write_if_changed() {
    src="$1"
    dest="$2"
    if [ -f "$dest" ] && cmp -s "$src" "$dest"; then
        rm -f "$src"
        return 0
    fi
    mkdir -p "$(dirname "$dest")"
    cp "$src" "$dest"
    rm -f "$src"
    changed=1
    return 0
}

section="$(uci show opennds 2>/dev/null | sed -n 's/^opennds\.\([^.]*\)=opennds$/\1/p' | head -n1)"
[ -n "$section" ] || section="setup"

# --- Local PHP FAS assets (lighttpd + php8-cgi) -------------------------------
if [ "$mode" = "local" ]; then
    [ -n "$iface_ip" ] || { echo "ERROR: cannot determine ${iface} IPv4 address." >&2; exit 1; }

    decode_b64 "${OWRT_OPENNDS_FAS_B64:-}" /etc/opennds/fas/fas-aes.php
    decode_b64 "${OWRT_OPENNDS_CREDS_B64:-}" /etc/opennds/fas/credentials.json
    chmod 0644 /etc/opennds/fas/fas-aes.php /etc/opennds/fas/credentials.json

    [ -f /etc/lighttpd/lighttpd.conf.orig ] || cp -p /etc/lighttpd/lighttpd.conf /etc/lighttpd/lighttpd.conf.orig 2>/dev/null || true
    mkdir -p /var/log/lighttpd
    tmp="$(mktemp)"
    cat > "$tmp" <<EOF
server.document-root = "/etc/opennds/fas"
server.port = ${fasport}
server.bind = "${iface_ip}"
server.modules = ( "mod_cgi", "mod_access", "mod_accesslog" )
index-file.names = ( "fas-aes.php" )
cgi.assign = ( ".php" => "/usr/bin/php-cgi" )
mimetype.assign = ( ".css" => "text/css", ".png" => "image/png", ".jpg" => "image/jpeg", ".html" => "text/html" )
accesslog.filename = "/var/log/lighttpd/opennds-fas.log"
server.errorlog = "/var/log/lighttpd/opennds-fas-error.log"
EOF
    write_if_changed "$tmp" /etc/lighttpd/lighttpd.conf
else
    if [ -x /etc/init.d/lighttpd ]; then
        service lighttpd stop 2>/dev/null || true
        service lighttpd disable 2>/dev/null || true
    fi
fi

# --- Managed UCI options ------------------------------------------------------
before="$(uci export opennds 2>/dev/null | md5sum)"

uci set "opennds.${section}.enabled=1"
uci set "opennds.${section}.fwhook_enabled=1"
uci set "opennds.${section}.gatewayinterface=${iface}"
uci set "opennds.${section}.gatewayport=${gw_port}"
uci set "opennds.${section}.gatewayname=${gw_name}"
uci set "opennds.${section}.gatewayfqdn=${gw_fqdn}"
# The dhcp slice owns /etc/config/dhcp and sets option 114 itself.
uci set "opennds.${section}.dhcp_default_url_enable=0"
uci set "opennds.${section}.fasport=${fasport}"
uci set "opennds.${section}.faspath=${faspath}"
uci set "opennds.${section}.faskey=${faskey}"
uci set "opennds.${section}.fas_secure_enabled=${secure}"

if [ "$mode" = "remote" ]; then
    uci set "opennds.${section}.fasremotefqdn=${fas_host}"
    uci -q delete "opennds.${section}.fasremoteip" || true
else
    uci -q delete "opennds.${section}.fasremotefqdn" || true
    uci -q delete "opennds.${section}.fasremoteip" || true
fi

# Autonomous walled garden for preauthenticated clients. The remote FAS FQDN and
# 443 are added automatically so the login page itself is reachable.
uci -q delete "opennds.${section}.walledgarden_fqdn_list" || true
uci -q delete "opennds.${section}.walledgarden_port_list" || true
walled_fqdns="${OWRT_OPENNDS_WALLED_FQDN:-}"
if [ "$mode" = "remote" ]; then
    walled_fqdns="${fas_host} ${walled_fqdns}"
fi
for f in $walled_fqdns; do
    uci add_list "opennds.${section}.walledgarden_fqdn_list=${f}"
done
walled_ports="${OWRT_OPENNDS_WALLED_PORTS:-}"
if [ "$mode" = "remote" ]; then
    walled_ports="443 ${walled_ports}"
fi
for p in $walled_ports; do
    uci add_list "opennds.${section}.walledgarden_port_list=${p}"
done

# Reserved session/quota/rate knobs (only written when the operator set them).
for pair in \
    "sessiontimeout=${OWRT_OPENNDS_SESSION_TIMEOUT:-}" \
    "uploadrate=${OWRT_OPENNDS_UPLOADRATE:-}" \
    "downloadrate=${OWRT_OPENNDS_DOWNLOADRATE:-}" \
    "uploadquota=${OWRT_OPENNDS_UPLOADQUOTA:-}" \
    "downloadquota=${OWRT_OPENNDS_DOWNLOADQUOTA:-}" \
    "fup_upload_throttle_rate=${OWRT_OPENNDS_FUP_UP:-}" \
    "fup_download_throttle_rate=${OWRT_OPENNDS_FUP_DOWN:-}"; do
    opt="${pair%%=*}"
    val="${pair#*=}"
    if [ -n "$val" ]; then
        uci set "opennds.${section}.${opt}=${val}"
    else
        uci -q delete "opennds.${section}.${opt}" || true
    fi
done

after="$(uci export opennds 2>/dev/null | md5sum)"
if [ "$before" != "$after" ]; then
    uci commit opennds
    changed=1
else
    uci revert opennds 2>/dev/null || true
fi

# --- Enable / (re)start -------------------------------------------------------
if [ "$mode" = "local" ] && [ -x /etc/init.d/lighttpd ]; then
    service lighttpd enable 2>/dev/null || true
fi
service opennds enable 2>/dev/null || true

if [ "$changed" = "1" ]; then
    if [ "$mode" = "local" ] && [ -x /etc/init.d/lighttpd ]; then
        service lighttpd restart 2>/dev/null || service lighttpd start 2>/dev/null || true
    fi
    service opennds restart 2>/dev/null || service opennds start 2>/dev/null || true
    echo "__CHANGED__"
else
    if [ "$mode" = "local" ] && [ -x /etc/init.d/lighttpd ] && ! pidof lighttpd >/dev/null 2>&1; then
        service lighttpd start 2>/dev/null || true
    fi
    if ! pidof opennds >/dev/null 2>&1; then
        service opennds start 2>/dev/null || true
    fi
    echo "__OK__"
fi
