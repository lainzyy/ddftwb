#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/stunnel.sh
#  Installs real stunnel for raw SSH over TLS on port 443.
#
#  Why this exists: tunnel apps have two ways to do SSH over
#  TLS. The HTTP-upgrade way (GET /ssh-wss) goes through nginx
#  and works. But "Direct with SNI" (DarkTunnel) and "SSL + SSH"
#  (HTTP Injector) send the SSH banner straight inside the TLS
#  tunnel — no HTTP request at all. nginx is an HTTP server, so
#  it answers 400 to a raw SSH banner. The old repo ran real
#  stunnel on 443 for exactly this: terminate TLS and hand the
#  raw SSH stream to Dropbear.
#
#  HAProxy routes by SNI on 443: the real domain (and any other
#  SNI) goes to nginx for Xray/panel, while the front domains
#  listed in /etc/vpn/front-domains.conf go here to stunnel.
#  stunnel listens only on loopback (127.0.0.1:10444) — the
#  public port stays owned by HAProxy.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

step "Installing stunnel (raw SSH over TLS)..."
apt update -y >/dev/null 2>&1 || warn "apt update failed; continuing."
apt install -y stunnel4 >/dev/null 2>&1 || { warn "stunnel4 install failed."; exit 1; }

# ---------- front domains ----------
# SNI values that mean "raw SSH", not Xray. One per line. The user
# can add more any time (then: haproxy.sh regen && systemctl reload haproxy).
mkdir -p /etc/vpn
if [[ ! -s /etc/vpn/front-domains.conf ]]; then
    printf '%s\n' "www.etisalat.eg" "facebook.com" "www.facebook.com" > /etc/vpn/front-domains.conf
    chmod 644 /etc/vpn/front-domains.conf
fi
step "SSH front domains: $(tr '\n' ' ' < /etc/vpn/front-domains.conf)"

# ---------- stunnel config ----------
# cert/key are the same files nginx uses (Let's Encrypt via webroot,
# or the self-signed xray pair as a fallback). stunnel reads them at
# startup, so after a cert renewal it needs a restart — the renewal
# hook in install/xray.sh restarts it alongside nginx.
mkdir -p /etc/stunnel
cat > /etc/stunnel/stunnel.conf <<EOF
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro stunnel: raw SSH over TLS (Direct SNI / SSL+SSH apps).
# Listens on loopback only; HAProxy owns the public port 443.
cert = /etc/xray/cert.crt
key = /etc/xray/private.key
sslVersion = TLSv1.2
options = NO_SSLv2
options = NO_SSLv3
options = NO_TLSv1
options = NO_TLSv1.1
socket = l:TCP_NODELAY=1
socket = r:TCP_NODELAY=1
[ssh-raw]
accept = 127.0.0.1:10444
connect = 127.0.0.1:109
EOF
chmod 644 /etc/stunnel/stunnel.conf

# stunnel4 on Ubuntu is disabled by default; enable it.
if [[ -f /etc/default/stunnel4 ]]; then
    sed -i 's/^ENABLED=.*/ENABLED=1/' /etc/default/stunnel4 2>/dev/null || true
    grep -q '^ENABLED=1' /etc/default/stunnel4 2>/dev/null || printf 'ENABLED=1\n' >> /etc/default/stunnel4
fi

enable_service stunnel4
ok "stunnel installed: 127.0.0.1:10444 (TLS) -> Dropbear 127.0.0.1:109 (raw SSH)."
