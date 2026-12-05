#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - tuic/rebuild-config.sh — rebuilds the
# sing-box config (AnyTLS + TUIC inbounds). This is a thin
# wrapper around anytls/rebuild-config.sh, which is the
# single builder for /etc/sing-box/config.json. TUIC users
# live in /etc/sing-box/tuic-users.db (lines: "username
# uuid password expiry").
set -u
for _r in /etc/autoscriptvpn/anytls/rebuild-config.sh "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/anytls/rebuild-config.sh"; do
    if [[ -f "$_r" ]]; then
        bash "$_r"
        exit $?
    fi
done
# Fallback (AnyTLS not installed): rebuild the TUIC part only.
# The full builder above is preferred — it keeps both inbounds.
DB="/etc/sing-box/tuic-users.db"
CFG="/etc/sing-box/config.json"
# v2.52 (M4): never write a TUIC-only config while AnyTLS users
# exist — that would silently drop every AnyTLS user. Refuse when
# the AnyTLS user DB is non-empty or the live config still has an
# anytls-in inbound.
if [[ -s /etc/sing-box/users.db ]] || { [[ -f "$CFG" ]] && grep -q 'anytls-in' "$CFG"; }; then
    echo "ERROR: AnyTLS users exist but the AnyTLS builder is missing — refusing to write a TUIC-only config." >&2
    exit 1
fi
mkdir -p /etc/sing-box
touch "$DB"
TUIC_USERS_JSON=$(jq -Rn '[inputs | select(test("^\\s*$") | not) | split(" ") | {name: .[0], uuid: .[1], password: .[2]}]' "$DB" 2>/dev/null || echo "[]")
[[ -f "$CFG" ]] && cp -f "$CFG" "$CFG.bak" 2>/dev/null || true
jq -n --argjson tuic_users "$TUIC_USERS_JSON" '{
  inbounds: [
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
