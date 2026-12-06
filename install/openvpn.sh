#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/openvpn.sh
#  Installs OpenVPN (UDP 1194) with a local PKI built by
#  easy-rsa. ORIGINAL module for AutoVPN-Pro — the
#  AutoscriptXRAY base has no OpenVPN, so this was written
#  for this project (system packages only, no downloads).
#
#  Fix applied from a real install: the server config and all
#  certificates MUST live in /etc/openvpn/server/, because the
#  systemd unit openvpn-server@server resolves relative paths
#  there. Configs left in /etc/openvpn/ are never loaded.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

step "Installing OpenVPN..."
run_with_progress "Updating package lists" apt update -y || warn "apt update failed; continuing."
run_with_progress "Installing OpenVPN" apt install -y openvpn easy-rsa iptables \
    || warn "Some OpenVPN packages failed to install."

mkdir -p /etc/openvpn/server /etc/openvpn/easy-rsa
domain="$(cat /root/domain 2>/dev/null | tr -d '[:space:]')"
# v2.52: abort when the domain is missing — the old literal fallback
# `remote autovpn-pro 1194` produced broken .ovpn files that could
# never connect. Install Xray (which sets /root/domain) first.
[[ -n "$domain" ]] || { err "No domain found in /root/domain — OpenVPN client files need a real domain for the 'remote' line. Run the Xray install first, then re-run this installer."; exit 1; }

# ---------- PKI (easy-rsa, non-interactive) ----------
# Rebuild when the server cert is missing OR the PKI that mints
# client certificates is missing/incomplete. The old guard only
# looked at the server cert, but the service only reads
# /etc/openvpn/server/* — so a server could be ONLINE while no
# account could be created at all, because add-openvpn.sh needs
# the easy-rsa PKI. A re-run (resume / update) now repairs that.
_OVPN_PKI_OK=0
[[ -x /etc/openvpn/easy-rsa/easyrsa && -f /etc/openvpn/easy-rsa/pki/ca.crt ]] && _OVPN_PKI_OK=1
if [[ ! -f /etc/openvpn/server/ca.crt || "$_OVPN_PKI_OK" == "0" ]]; then
    if [[ -f /etc/openvpn/server/ca.crt ]]; then
        warn "OpenVPN PKI is missing but server certificates exist — rebuilding the PKI (new CA). Existing OpenVPN clients will need a new .ovpn file."
    fi
    step "Building OpenVPN PKI (easy-rsa)..."
    cp -r /usr/share/easy-rsa/* /etc/openvpn/easy-rsa/ 2>/dev/null || true
    cd /etc/openvpn/easy-rsa || exit 1
    [[ -f vars ]] || cp vars.example vars 2>/dev/null || true
    # NOTE: do NOT export EASYRSA_BATCH or EASYRSA_REQ_CN — easy-rsa
    # 3.1.7 treats an option set both via environment and --batch as
    # an "Option conflict" and every build-* command fails. --batch
    # alone is enough. --batch on init-pki: a bare init-pki PROMPTS
    # when a pki/ dir already exists and hangs the install waiting
    # for 'yes'; --batch wipes it without asking.
    ./easyrsa --batch init-pki >/dev/null 2>&1 || true
    ./easyrsa --batch build-ca nopass >/dev/null 2>&1 \
        || { err "Failed to build the OpenVPN CA."; exit 1; }
    ./easyrsa --batch build-server-full server nopass >/dev/null 2>&1 \
        || { err "Failed to build the OpenVPN server certificate."; exit 1; }
    chmod 700 pki/private 2>/dev/null || true  # v2.48: server private key dir root-only
    # Reuse the existing DH params / tls-auth key when the server
    # already has them — DH generation takes minutes on a small VPS
    # and neither value is tied to the CA.
    if [[ -f /etc/openvpn/server/dh.pem ]]; then
        cp -f /etc/openvpn/server/dh.pem pki/dh.pem 2>/dev/null || true
    fi
    if [[ ! -f pki/dh.pem ]]; then
        ./easyrsa --batch gen-dh >/dev/null 2>&1 || warn "DH parameters generation failed."
    fi
    if [[ -f /etc/openvpn/server/ta.key ]]; then
        cp -f /etc/openvpn/server/ta.key ta.key 2>/dev/null || true
    fi
    if [[ ! -f ta.key ]]; then
        openvpn --genkey secret ta.key >/dev/null 2>&1 || warn "TLS-auth key generation failed."
    fi
    cp pki/ca.crt pki/issued/server.crt pki/private/server.key \
       pki/dh.pem ta.key /etc/openvpn/server/ 2>/dev/null \
        || { err "Failed to copy OpenVPN certificates."; exit 1; }
    chmod 644 /etc/openvpn/server/ca.crt /etc/openvpn/server/server.crt /etc/openvpn/server/dh.pem
    chmod 600 /etc/openvpn/server/server.key /etc/openvpn/server/ta.key
fi

# ---------- CRL (v3, AVP-123): revocation must survive a reinstall ----------
# The old installer rewrote server.conf from a heredoc with no
# crl-verify, so a reinstall silently re-enabled every revoked
# certificate. Generate/install a CRL (empty when nothing is
# revoked) BEFORE writing server.conf, and include crl-verify
# only when the CRL file actually exists — OpenVPN refuses to
# start when crl-verify points at a missing file.
_OVPN_CRL_LINE=""
if [[ -f "$SCRIPT_DIR/openvpn/ovpn-lib.sh" ]]; then
    # shellcheck disable=SC1091
    source "$SCRIPT_DIR/openvpn/ovpn-lib.sh"
    if ovpn_ensure_crl 2>/dev/null; then
        _OVPN_CRL_LINE="crl-verify crl.pem"
    fi
fi
[[ -n "$_OVPN_CRL_LINE" ]] || warn "No OpenVPN CRL could be generated — server.conf will be written without crl-verify (revoked certificates will NOT be rejected until a CRL is installed)."

# ---------- server config (in /etc/openvpn/server/ — where systemd looks) ----------
cat > /etc/openvpn/server/server.conf <<EOF
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
port 1194
proto udp
dev tun
ca ca.crt
cert server.crt
key server.key
dh dh.pem
$_OVPN_CRL_LINE
topology subnet
server 10.8.0.0 255.255.255.0
ifconfig-pool-persist /etc/openvpn/server/ipp.txt
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 1.1.1.1"
push "dhcp-option DNS 8.8.8.8"
keepalive 10 120
tls-auth ta.key 0
cipher AES-256-GCM
auth SHA256
user nobody
group nogroup
persist-key
persist-tun
status /etc/openvpn/server/openvpn-status.log
log /var/log/openvpn.log
verb 3
explicit-exit-notify 1
EOF
chmod 644 /etc/openvpn/server/server.conf

# ---------- forwarding + NAT ----------
interface=$(ip route 2>/dev/null | grep default | awk '{print $5}' | head -n1)
if [[ -z "$interface" ]]; then
    # v2.52: without an interface the MASQUERADE rule below was
    # silently skipped and OpenVPN clients connected but got no
    # internet, with no error. Fail like install/ikev2.sh does.
    err "Failed to detect the default network interface."
    exit 1
fi
cat > /etc/sysctl.d/30-openvpn.conf <<'EOF'
net.ipv4.ip_forward=1
EOF
sysctl --system >/dev/null 2>&1 || true
iptables -t nat -C POSTROUTING -s 10.8.0.0/24 -o "$interface" -j MASQUERADE 2>/dev/null || \
iptables -t nat -A POSTROUTING -s 10.8.0.0/24 -o "$interface" -j MASQUERADE 2>/dev/null || true
netfilter-persistent save >/dev/null 2>&1 || true

# Protect OpenVPN's UDP port from the udp-custom catch-all DNAT:
# port 1194 falls inside the DNAT range (1:7299), so without this
# ACCEPT an OpenVPN connection would be DNATed to udp-custom (36712)
# and never reach openvpn. ACCEPT stops PREROUTING here.
# (v2.21, same bug as ZiVPN 5667, found live on Oracle.)
iptables -t nat -D PREROUTING -p udp --dport 1194 -j ACCEPT 2>/dev/null || true
iptables -t nat -C PREROUTING -p udp --dport 1194 -j ACCEPT 2>/dev/null || \
iptables -t nat -I PREROUTING 1 -p udp --dport 1194 -j ACCEPT 2>/dev/null || true
netfilter-persistent save >/dev/null 2>&1 || true

# ---------- client template ----------
mkdir -p /etc/openvpn/client-template
cat > /etc/openvpn/client-template/client.ovpn <<EOF
client
dev tun
proto udp
remote $domain 1194
resolv-retry infinite
nobind
persist-key
persist-tun
remote-cert-tls server
cipher AES-256-GCM
auth SHA256
key-direction 1
verb 3
EOF
chmod 644 /etc/openvpn/client-template/client.ovpn

enable_service openvpn-server@server
# Verify the listener — enable_service only checks is-active,
# and a service can report active while not bound. One retry,
# then fail loudly instead of printing ok for a dead service.
_OV_OK=0
for _i in 1 2; do
    if ss -uln 2>/dev/null | grep -q ':1194 '; then _OV_OK=1; break; fi
    sleep 2
    systemctl restart openvpn-server@server >/dev/null 2>&1 || true
done
if (( _OV_OK == 0 )); then
    warn "OpenVPN is not listening on UDP 1194 after 2 attempts — check 'systemctl status openvpn-server@server'."
    exit 1
fi
ok "OpenVPN installed. UDP 1194 | Config: /etc/openvpn/server/server.conf"
