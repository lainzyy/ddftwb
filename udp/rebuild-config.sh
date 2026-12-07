#!/bin/bash
# 2026//ddftwb
# AutoVPN-Pro - udp/rebuild-config.sh — rebuild /etc/zivpn/config.json
# from /etc/zivpn/users.db (usernames only — ZiVPN uses the username
# as the password, as in the old script).
set -u
DB="/etc/zivpn/users.db"
CFG="/etc/zivpn/config.json"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/config-rebuild.sh" || exit 1
config_rebuild_begin "$CFG" zivpn udp 5667 || exit 1
CFG="$_REBUILD_STAGE/config.json"
[[ -f "$DB" ]] || touch "$DB" || exit 1
RECORDS=$(config_rebuild_records "$DB" 2) || exit 1
USERS=$(printf '%s' "$RECORDS" | jq 'map(.[0])') || exit 1
cat > "$CFG" <<EOF || exit 1
{
  "listen": ":5667",
  "cert": "/etc/zivpn/zivpn.crt",
  "key": "/etc/zivpn/zivpn.key",
  "obfs": "zivpn",
  "auth": {
    "mode": "passwords",
    "config": $USERS
  }
}
EOF
chmod 600 "$CFG" || exit 1
jq empty "$CFG" || exit 1
config_rebuild_apply "$CFG" "$@" || exit 1
