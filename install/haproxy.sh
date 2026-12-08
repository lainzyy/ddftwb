#!/bin/bash
# 2026//ddftwb
# HAProxy TCP gate for HTTP/WS, HTTPS/WSS/gRPC, raw SSH TLS and AnyTLS.
# The shared manager validates candidates and restores the previous gate
# files and service state on a normal validation/apply failure.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

step "Installing HAProxy..."
run_with_progress "Updating package lists" apt update -y || warn "apt update failed; continuing."
run_with_progress "Installing HAProxy" apt install -y haproxy || {
    err "HAProxy installation failed."
    exit 1
}

if [[ ! -f "$SCRIPT_DIR/tools/haproxy.sh" ]]; then
    err "tools/haproxy.sh not found."
    exit 1
fi
if bash "$SCRIPT_DIR/tools/haproxy.sh" enable; then
    ok "HAProxy enabled: public 80/443, Nginx loopback 10080/10443."
else
    err "HAProxy could not be enabled. The previous gate state was restored; inspect the diagnostic above."
    exit 1
fi
