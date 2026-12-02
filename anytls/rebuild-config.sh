#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - anytls/rebuild-config.sh — rebuilds
# /etc/sing-box/config.json (AnyTLS inbound) from
# /etc/sing-box/users.db (lines: "username password expiry")
# and restarts sing-box. The inbound listens on localhost
# 127.0.0.1:14443; HAProxy forwards the anytls.<domain> SNI
# to it. TLS uses the Let's Encrypt cert at /etc/xray/cert.crt
# + /etc/xray/private.key (which covers the subdomain).
set -u
DB="/etc/sing-box/users.db"
CFG="/etc/sing-box/config.json"
mkdir -p /etc/sing-box
touch "$DB"

# Build the users array with jq (handles escaping).
USERS_JSON=$(jq -Rn '[inputs | select(test("^\\s*$") | not) | split(" ") | {name: .[0], password: .[1]}]' "$DB" 2>/dev/null || echo "[]")

jq -n --argjson users "$USERS_JSON" '{
  inbounds: [
    {
      type: "anytls",
      tag: "anytls-in",
      listen: "127.0.0.1",
      listen_port: 14443,
      users: $users,
      tls: {
        enabled: true,
        certificate_path: "/etc/xray/cert.crt",
        key_path: "/etc/xray/private.key"
      }
    }
  ]
}' > "$CFG" 2>/dev/null || {
    echo "Failed to write $CFG (jq missing or bad input)." >&2
    exit 1
}
chmod 600 "$CFG"

# Validate + restart if sing-box exists.
if command -v sing-box >/dev/null 2>&1; then
    /usr/local/bin/sing-box check -c "$CFG" >/dev/null 2>&1 || true
fi
systemctl restart sing-box 2>/dev/null || true
