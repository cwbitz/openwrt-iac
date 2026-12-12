#!/bin/sh
set -eu

SOURCE="${1:-community}"
VERSION="${2:-}"
RULES=/etc/snort/rules/snort3.rules
BACKUP="$RULES.prev"
CHECK=/tmp/snort3-rules-check.log
STATUS=/etc/snort/rules.update
TMP="$(mktemp -d /tmp/snort3-rules.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT INT TERM

log() {
    logger -t snort3-rules "$*"
}

write_status() {
    result="$1"
    http_status="$2"
    rule_count="${3:-}"
    previous="$(sed -n 's/^last_success=//p' "$STATUS" 2>/dev/null | tail -n 1)"
    [ -n "$previous" ] || previous=0
    if [ "$result" = "1" ]; then
        previous="$(date +%s)"
    fi
    {
        echo "last_attempt=$(date +%s)"
        echo "last_success=$previous"
        echo "success=$result"
        echo "http_status=$http_status"
        echo "rules=$rule_count"
    } > "$STATUS.tmp"
    chmod 0644 "$STATUS.tmp"
    mv "$STATUS.tmp" "$STATUS"
}

case "$SOURCE" in
    community)
        BASE_URL="https://www.snort.org/downloads/community/snort3-community-rules.tar.gz"
        URL="$BASE_URL"
        ;;
    vrt)
        if [ -z "$VERSION" ]; then
            log "vrt needs a snapshot version"
            exit 2
        fi
        if [ ! -r /etc/snort/oinkcode ]; then
            log "missing /etc/snort/oinkcode"
            exit 2
        fi
        CODE="$(cat /etc/snort/oinkcode)"
        BASE_URL="https://www.snort.org/rules/snortrules-snapshot-${VERSION}.tar.gz"
        URL="${BASE_URL}?oinkcode=${CODE}"
        ;;
    *)
        log "unknown source: $SOURCE"
        exit 2
        ;;
esac

HTTP_CODE="$(curl -sSL --retry 2 --max-time 120 -o "$TMP/rules.tar.gz" -w '%{http_code}' "$URL" || true)"
if [ "$HTTP_CODE" != "200" ]; then
    write_status 0 "${HTTP_CODE:-0}" ""
    log "download failed: HTTP ${HTTP_CODE:-unknown}"
    exit 1
fi

mkdir "$TMP/x"
if ! tar -xzf "$TMP/rules.tar.gz" -C "$TMP/x"; then
    log "extract failed"
    exit 1
fi

find "$TMP/x" -type f -name 'snort3-*.rules' -exec cat {} + > "$TMP/all.rules"
grep -v -E 'soid:|file_type:JAR' "$TMP/all.rules" > "$TMP/new.rules" || true

if [ ! -s "$TMP/new.rules" ]; then
    log "no text rules extracted"
    exit 1
fi

if [ -f "$RULES" ] && cmp -s "$TMP/new.rules" "$RULES"; then
    COUNT="$(grep -c 'sid:' "$RULES" || true)"
    write_status 1 200 "$COUNT"
    log "rules unchanged"
    exit 0
fi

if [ -f "$RULES" ]; then
    cp -p "$RULES" "$BACKUP"
fi
cp "$TMP/new.rules" "$RULES"

if ! snort -T -c /etc/snort/snort.lua >"$CHECK" 2>&1; then
    if [ -f "$BACKUP" ]; then
        cp -p "$BACKUP" "$RULES"
    fi
    write_status 0 200 ""
    log "snort -T failed; previous rules restored"
    tail -n 20 "$CHECK" | while IFS= read -r line; do log "$line"; done
    exit 1
fi

rm -f "$BACKUP"
COUNT="$(grep -c 'sid:' "$RULES" || true)"
FILES="$(find "$TMP/x" -type f -name 'snort3-*.rules' | wc -l | tr -d ' ')"
{
    echo "source=$BASE_URL"
    echo "files=$FILES"
    echo "rules=$COUNT"
} > "$TMP/rules.version"
chmod 0644 "$TMP/rules.version"
mv "$TMP/rules.version" /etc/snort/rules.version

if /etc/init.d/snort restart; then
    write_status 1 200 "$COUNT"
    log "rules updated: files=$FILES rules=$COUNT"
else
    write_status 0 200 "$COUNT"
    log "rules updated but snort restart failed"
    exit 1
fi
