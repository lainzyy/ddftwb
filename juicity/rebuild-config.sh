#!/bin/bash
# 2026//ddftwb
# AutoVPN-Pro - juicity/rebuild-config.sh — rebuilds
# /etc/juicity/server.json from /etc/juicity/users.db
# (lines: "username uuid password expiry") and restarts the
# service. The TLS certificate is the Let's Encrypt cert at
# /etc/xray/cert.crt + /etc/xray/private.key (same cert as Xray).
# Users are a UUID -> password map; the UUID is the user
# identity. An empty users map is valid — the server starts
# and listens, but nobody can authenticate until a user is
# added.
set -u
DB="/etc/juicity/users.db"
CFG="/etc/juicity/server.json"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/config-rebuild.sh" || exit 1
config_rebuild_begin "$CFG" juicity-server udp 8443 || exit 1
CFG="$_REBUILD_STAGE/server.json"
mkdir -p /etc/juicity || exit 1
touch "$DB" || exit 1

RECORDS=$(config_rebuild_records "$DB" 4) || exit 1
USERS_JSON=$(printf '%s' "$RECORDS" | jq -e '
    if all(.[]; .[1] | test("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"))
       and (map(.[1]) | length == (unique | length))
    then map({key: .[1], value: .[2]}) | from_entries
    else error("Invalid or duplicate Juicity UUID") end') || exit 1

jq -n --argjson users "$USERS_JSON" '{
  listen: ":8443",
  users: $users,
  certificate: "/etc/xray/cert.crt",
  private_key: "/etc/xray/private.key",
  congestion_control: "bbr",
  log_level: "info"
}' > "$CFG" 2>/dev/null || {
    echo "Failed to write $CFG (jq missing or bad input)." >&2
    exit 1
}
chmod 600 "$CFG"

# The installer stages config before creating the unit; account operations
# apply it and recover the previous config if restart/listener checks fail.
config_rebuild_apply "$CFG" "$@" || exit 1
