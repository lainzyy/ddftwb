#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/haproxy.sh
#  Installs HAProxy as an internal front door.
#
#  ORIGINAL module for AutoVPN-Pro — the AutoscriptXRAY base
#  has no HAProxy, so this was written for this project
#  (system package only, no downloads).
#
#  How it works: HAProxy listens on public 80/443 and routes
#  by SNI (443, TCP mode) and by path (80, HTTP mode) to
#  Nginx, which is moved to 127.0.0.1:10080 (HTTP) and
#  127.0.0.1:10443 (TLS). This lets several services share
#  ports 80/443 without conflicts.
#
#  IMPORTANT: this module only INSTALLS HAProxy and writes its
#  config. The front door is DISABLED by default — Nginx keeps
#  ports 80/443 until the admin enables HAProxy from the Tools
#  menu (tools/haproxy.sh enable) or the web UI. The config
#  generator in tools/haproxy.sh must always write
#  "mode http" on backends used by the HTTP frontend, or
#  `haproxy -c` rejects the config ("incompatible tcp backend").
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

step "Installing HAProxy..."
apt update -y >/dev/null 2>&1 || warn "apt update failed; continuing."
apt install -y haproxy >/dev/null 2>&1 || warn "HAProxy install reported an error."

mkdir -p /etc/haproxy /etc/vpn
domain="$(cat /root/domain 2>/dev/null | tr -d '[:space:]')"
[[ -n "$domain" ]] || domain="localhost"

# The route table is owned by tools/haproxy.sh; generate the default
# config now (front door still disabled — see tools/haproxy.sh enable).
# NOTE: -f, not -x — a repo checkout loses the exec bit and -x would
# silently skip config generation.
if [[ -f "$SCRIPT_DIR/tools/haproxy.sh" ]]; then
    bash "$SCRIPT_DIR/tools/haproxy.sh" regen || warn "HAProxy config generation failed."
else
    warn "tools/haproxy.sh not found — HAProxy config was not generated."
fi

# HAProxy must not take over ports until the admin enables it.
systemctl disable haproxy >/dev/null 2>&1 || true
systemctl stop haproxy >/dev/null 2>&1 || true

ok "HAProxy installed (front door disabled by default). Enable it from Tools > HAProxy."
