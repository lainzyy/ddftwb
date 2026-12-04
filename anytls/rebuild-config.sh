#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - anytls/rebuild-config.sh — rebuilds
# /etc/sing-box/config.json from the user databases and
# restarts sing-box. The config holds TWO inbounds in one
# file (a single sing-box instance):
#
#   1. AnyTLS inbound (tag "anytls-in", 127.0.0.1:14443) —
#      users from /etc/sing-box/users.db (lines: "username
#      password expiry"). HAProxy forwards the
#      anytls.<domain> SNI to it. TLS uses the Let's Encrypt
#      cert at /etc/xray/cert.crt + /etc/xray/private.key
#      (which covers the subdomain).
#
#   2. TUIC inbound (tag "tuic-in", 0.0.0.0:9443 UDP) —
#      users from /etc/sing-box/tuic-users.db (lines:
#      "username uuid password expiry"). TUIC is QUIC-based,
#      so it listens directly on UDP 9443 — HAProxy (TCP)
#      is not involved. TLS uses the same LE cert.
#
#  CRITICAL: this script rewrites the WHOLE config.json.
#  Do NOT add a second sing-box instance or a separate
#  TUIC config — TUIC users would be wiped on the next
#  AnyTLS user change. The tuic/rebuild-config.sh script
#  simply calls this one.
set -u
DB="/etc/sing-box/users.db"
TUIC_DB="/etc/sing-box/tuic-users.db"
CFG="/etc/sing-box/config.json"
mkdir -p /etc/sing-box
touch "$DB" "$TUIC_DB"

# Build the AnyTLS users array with jq (handles escaping).
ANYTLS_USERS_JSON=$(jq -Rn '[inputs | select(test("^\\s*$") | not) | split(" ") | {name: .[0], password: .[1]}]' "$DB" 2>/dev/null || echo "[]")

# Build the TUIC users array with jq (username uuid password expiry).
TUIC_USERS_JSON=$(jq -Rn '[inputs | select(test("^\\s*$") | not) | split(" ") | {name: .[0], uuid: .[1], password: .[2]}]' "$TUIC_DB" 2>/dev/null || echo "[]")

jq -n --argjson anytls_users "$ANYTLS_USERS_JSON" --argjson tuic_users "$TUIC_USERS_JSON" '{
  inbounds: [
    {
      type: "anytls",
      tag: "anytls-in",
      listen: "127.0.0.1",
      listen_port: 14443,
      users: $anytls_users,
      tls: {
        enabled: true,
        certificate_path: "/etc/xray/cert.crt",
        key_path: "/etc/xray/private.key"
      }
    },
    {
      type: "tuic",
      tag: "tuic-in",
      listen: "0.0.0.0",
      listen_port: 9443,
      users: $tuic_users,
      congestion_control: "bbr",
      auth_timeout: "3s",
      zero_rtt_handshake: false,
      heartbeat: "10s",
      tls: {
        enabled: true,
        alpn: ["h3"],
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
