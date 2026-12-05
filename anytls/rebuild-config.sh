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

# v2.48: keep the previous good config so a failed validation can
# restore it instead of leaving a broken file in place.
[[ -f "$CFG" ]] && cp -f "$CFG" "$CFG.bak" 2>/dev/null || true
# v2.48: include the TUIC inbound only when TUIC is installed
# (marker left by install/tuic.sh, or a non-empty TUIC user DB
# from an older install). On an AnyTLS-only server the old code
# always wrote a TUIC inbound bound to UDP 9443 for nobody.
_TUIC_INSTALLED=0
[[ -f /etc/vpn/tuic-installed ]] && _TUIC_INSTALLED=1
[[ -s "$TUIC_DB" ]] && _TUIC_INSTALLED=1
if (( _TUIC_INSTALLED == 1 )); then
    TUIC_INBOUND_JSON=$(jq -n --argjson tuic_users "$TUIC_USERS_JSON" '{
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
    }')
else
    TUIC_INBOUND_JSON="null"
fi
jq -n --argjson anytls_users "$ANYTLS_USERS_JSON" --argjson tuic_inbound "$TUIC_INBOUND_JSON" '{
  inbounds: ([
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
    }
  ] + (if $tuic_inbound == null then [] else [$tuic_inbound] end))
}' > "$CFG" 2>/dev/null || {
    echo "Failed to write $CFG (jq missing or bad input)." >&2
    exit 1
}
chmod 600 "$CFG"

# Validate + restart if sing-box exists. v2.48: a failed validation
# now aborts (restoring the previous config) instead of restarting
# sing-box on a broken config anyway.
# Use the PATH-resolved binary (not a hardcoded path) for validation.
_SING_BOX_BIN=$(command -v sing-box 2>/dev/null || true)
if [[ -n "$_SING_BOX_BIN" ]]; then
    if ! "$_SING_BOX_BIN" check -c "$CFG" >/dev/null 2>&1; then
        echo "ERROR: new sing-box config failed validation — keeping the previous config." >&2
        [[ -f "$CFG.bak" ]] && cp -f "$CFG.bak" "$CFG" 2>/dev/null || true
        exit 1
    fi
fi
# A failed restart must not be swallowed: report it and exit non-zero.
if ! systemctl restart sing-box 2>/dev/null; then
    echo "ERROR: failed to restart sing-box." >&2
    exit 1
fi
if [[ "$(systemctl is-active sing-box 2>/dev/null)" != "active" ]]; then
    echo "ERROR: sing-box is not active after restart." >&2
    exit 1
fi
