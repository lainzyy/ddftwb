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
#  IMPORTANT: the front door is ENABLED by default. HAProxy takes
#  public 80/443 and nginx moves to 127.0.0.1:10080/10443, so a
#  fresh install leaves every service reachable (tunnel apps,
#  panel, V2Ray) instead of showing HAProxy OFFLINE. The enable
#  step is safe: it tests the nginx config and waits for the
#  ports to free first, and if it fails at any point it restores
#  nginx to the public ports (enable() calls disable() on failure)
#  and leaves HAProxy off, with a clear warning.
#  The config generator in tools/haproxy.sh must always write
#  "mode http" on backends used by the HTTP frontend, or
#  `haproxy -c` rejects the config ("incompatible tcp backend").
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

step "Installing HAProxy..."
run_with_progress "Updating package lists" apt update -y || warn "apt update failed; continuing."
run_with_progress "Installing HAProxy" apt install -y haproxy || warn "HAProxy install reported an error."

mkdir -p /etc/haproxy /etc/vpn
domain="$(cat /root/domain 2>/dev/null | tr -d '[:space:]')"
[[ -n "$domain" ]] || domain="localhost"

# The route table is owned by tools/haproxy.sh; generate the default
# config now (the front door is enabled right below).
# NOTE: -f, not -x — a repo checkout loses the exec bit and -x would
# silently skip config generation.
if [[ -f "$SCRIPT_DIR/tools/haproxy.sh" ]]; then
    bash "$SCRIPT_DIR/tools/haproxy.sh" regen || warn "HAProxy config generation failed."
else
    warn "tools/haproxy.sh not found — HAProxy config was not generated."
fi

# Enable the front door by default: HAProxy takes public 80/443 and
# nginx moves to 127.0.0.1:10080/10443. A fresh install must not leave
# HAProxy OFFLINE — the tunnel apps, the panel and V2Ray all go
# through it, and an OFFLINE front door looks like a broken install.
# The enable step is safe (it tests nginx and waits for the ports
# first); if it fails, nginx stays on the public ports and HAProxy
# stays off, with a clear warning instead of a half-moved nginx.
if [[ -f "$SCRIPT_DIR/tools/haproxy.sh" ]]; then
    if bash "$SCRIPT_DIR/tools/haproxy.sh" enable; then
        ok "HAProxy front door ENABLED (Nginx now on 127.0.0.1:10080/10443)."
    else
        # v2.47: an enable failure must fail the module (recorded
        # FAILED, not DONE) instead of warning and exiting 0.
        err "HAProxy could not be enabled — nginx still serves 80/443 and HAProxy is OFFLINE. Fix the cause, then enable it from Tools > HAProxy."
        exit 1
    fi
else
    warn "tools/haproxy.sh not found — HAProxy was installed but not enabled."
fi
