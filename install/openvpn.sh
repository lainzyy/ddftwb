#!/bin/bash
# 2026//ddftwb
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
installer_begin "openvpn-server@server" \
    /etc/openvpn/easy-rsa \
    /etc/openvpn/server/server.conf \
    /etc/openvpn/server/ca.crt \
    /etc/openvpn/server/server.crt \
    /etc/openvpn/server/server.key \
    /etc/openvpn/server/dh.pem \
    /etc/openvpn/server/ta.key \
    /etc/openvpn/server/crl.pem \
    /etc/openvpn/client-template/client.ovpn \
    /etc/sysctl.d/30-openvpn.conf || exit 1

step "Installing OpenVPN..."
run_with_progress "Updating package lists" apt update -y || warn "apt update failed; continuing."
run_with_progress "Installing OpenVPN" apt install -y openvpn easy-rsa iptables ||
    warn "Some OpenVPN packages failed to install."

mkdir -p /etc/openvpn/server /etc/openvpn/easy-rsa || exit 1
domain="$(cat /root/domain 2>/dev/null | tr -d '[:space:]')"
# v2.52: abort when the domain is missing — the old literal fallback
# `remote autovpn-pro 1194` produced broken .ovpn files that could
# never connect. Install Xray (which sets /root/domain) first.
[[ -n "$domain" ]] || {
    err "No domain found in /root/domain — OpenVPN client files need a real domain for the 'remote' line. Run the Xray install first, then re-run this installer."
    exit 1
}

# ---------- PKI (easy-rsa, non-interactive) ----------
# Never reset an existing PKI. Losing the CA key requires operator recovery;
# silently minting a replacement CA invalidates every existing client.
if [[ -s /etc/openvpn/server/ca.crt && ! -s /etc/openvpn/easy-rsa/pki/ca.crt ]]; then
    err "OpenVPN server CA exists but its easy-rsa PKI is missing. Restore the PKI from backup; reinstall will not replace the CA."
    exit 1
fi
cp -r /usr/share/easy-rsa/. /etc/openvpn/easy-rsa/ || exit 1
cd /etc/openvpn/easy-rsa || exit 1
[[ -f easyrsa ]] || {
    err "easy-rsa is not installed."
    exit 1
}
chmod 755 easyrsa || exit 1
if [[ ! -s pki/ca.crt ]]; then
    if [[ -e pki/private/ca.key ]] || find pki/issued -name '*.crt' -print -quit 2>/dev/null | grep -q .; then
        err "An incomplete OpenVPN CA/PKI exists. Restore it from backup before reinstalling."
        exit 1
    fi
    ./easyrsa --batch init-pki >/dev/null 2>&1 || {
        err "Failed to initialize the new OpenVPN PKI."
        exit 1
    }
    ./easyrsa --batch build-ca nopass >/dev/null 2>&1 || {
        err "Failed to build the OpenVPN CA."
        exit 1
    }
fi
[[ -s pki/private/ca.key ]] || {
    err "OpenVPN CA private key is missing; restore it to keep client issuance working."
    exit 1
}
if [[ -s /etc/openvpn/server/ca.crt ]] && ! cmp -s pki/ca.crt /etc/openvpn/server/ca.crt; then
    err "OpenVPN server and easy-rsa CA files differ. Resolve the mismatch without rotating the CA."
    exit 1
fi
if [[ ! -s pki/issued/server.crt || ! -s pki/private/server.key ]]; then
    ./easyrsa --batch build-server-full server nopass >/dev/null 2>&1 || {
        err "Failed to build/repair the OpenVPN server certificate."
        exit 1
    }
fi
chmod 700 pki/private || exit 1
if [[ -s /etc/openvpn/server/dh.pem ]]; then cp -f /etc/openvpn/server/dh.pem pki/dh.pem || exit 1; fi
if [[ ! -s pki/dh.pem ]]; then
    ./easyrsa --batch gen-dh >/dev/null 2>&1 || {
        err "DH parameter generation failed."
        exit 1
    }
fi
if [[ -s /etc/openvpn/server/ta.key ]]; then cp -f /etc/openvpn/server/ta.key ta.key || exit 1; fi
if [[ ! -s ta.key ]]; then
    openvpn --genkey secret ta.key >/dev/null 2>&1 ||
        openvpn --genkey --secret ta.key >/dev/null 2>&1 ||
        {
            err "TLS-auth key generation failed."
            exit 1
        }
fi
if ! openssl verify -CAfile pki/ca.crt pki/issued/server.crt >/dev/null 2>&1 ||
    ! python3 -c 'import ssl; ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER).load_cert_chain("pki/issued/server.crt", "pki/private/server.key")'; then
    err "OpenVPN server certificate/key validation failed."
    exit 1
fi
cp pki/ca.crt pki/issued/server.crt pki/private/server.key pki/dh.pem ta.key /etc/openvpn/server/ || exit 1
chmod 644 /etc/openvpn/server/ca.crt /etc/openvpn/server/server.crt /etc/openvpn/server/dh.pem || exit 1
chmod 600 /etc/openvpn/server/server.key /etc/openvpn/server/ta.key || exit 1

# ---------- server config (in /etc/openvpn/server/ — where systemd looks) ----------
_OVPN_GROUP=nogroup
getent group nogroup >/dev/null 2>&1 || _OVPN_GROUP=nobody
cat >/etc/openvpn/server/server.conf <<EOF || exit 1
# 2026//ddftwb
port 1194
proto udp
dev tun
ca ca.crt
cert server.crt
key server.key
dh dh.pem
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
group $_OVPN_GROUP
persist-key
persist-tun
status /etc/openvpn/server/openvpn-status.log
log /var/log/openvpn.log
verb 3
explicit-exit-notify 1
EOF
chmod 644 /etc/openvpn/server/server.conf || exit 1
# Reinstall must keep revoked clients blocked after rewriting server.conf.
if [[ -f /etc/openvpn/server/crl.pem ]] || grep -q '^R' /etc/openvpn/easy-rsa/pki/index.txt; then
    ./easyrsa --batch gen-crl >/dev/null 2>&1 ||
        {
            err "Could not regenerate the existing OpenVPN revocation list."
            exit 1
        }
    if ! cp pki/crl.pem /etc/openvpn/server/crl.pem ||
        ! chmod 644 /etc/openvpn/server/crl.pem; then
        err "Could not publish the OpenVPN revocation list."
        exit 1
    fi
    printf 'crl-verify crl.pem\n' >>/etc/openvpn/server/server.conf || exit 1
fi

# ---------- forwarding + NAT ----------
interface=$(default_iface)
if [[ -z "$interface" ]]; then
    # v2.52: without an interface the MASQUERADE rule below was
    # silently skipped and OpenVPN clients connected but got no
    # internet, with no error. Fail like install/ikev2.sh does.
    err "Failed to detect the default network interface."
    exit 1
fi
cat >/etc/sysctl.d/30-openvpn.conf <<'EOF' || exit 1
net.ipv4.ip_forward=1
EOF
sysctl --system >/dev/null 2>&1 || true
iptables -t nat -C POSTROUTING -s 10.8.0.0/24 -o "$interface" -j MASQUERADE 2>/dev/null ||
    iptables -t nat -A POSTROUTING -s 10.8.0.0/24 -o "$interface" -j MASQUERADE 2>/dev/null || true
# Permit client forwarding even on hosts with a default DROP/REJECT policy.
iptables -C FORWARD -s 10.8.0.0/24 -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -s 10.8.0.0/24 -j ACCEPT || exit 1
iptables -C FORWARD -d 10.8.0.0/24 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -d 10.8.0.0/24 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT || exit 1
netfilter-persistent save >/dev/null 2>&1 || true

# Protect OpenVPN's UDP port from the udp-custom catch-all DNAT:
# port 1194 falls inside the DNAT range (1:7299), so without this
# ACCEPT an OpenVPN connection would be DNATed to udp-custom (36712)
# and never reach openvpn. ACCEPT stops PREROUTING here.
# (v2.21, same bug as ZiVPN 5667, found live on Oracle.)
iptables -t nat -D PREROUTING -p udp --dport 1194 -j ACCEPT 2>/dev/null || true
iptables -t nat -C PREROUTING -p udp --dport 1194 -j ACCEPT 2>/dev/null ||
    iptables -t nat -I PREROUTING 1 -p udp --dport 1194 -j ACCEPT 2>/dev/null || true
netfilter-persistent save >/dev/null 2>&1 || true

# ---------- client template ----------
mkdir -p /etc/openvpn/client-template || exit 1
cat >/etc/openvpn/client-template/client.ovpn <<EOF || exit 1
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
chmod 644 /etc/openvpn/client-template/client.ovpn || exit 1

enable_service openvpn-server@server || exit 1
# Verify the listener — enable_service only checks is-active,
# and a service can report active while not bound. One retry,
# then fail loudly instead of printing ok for a dead service.
_OV_OK=0
for _i in 1 2; do
    if ss -uln 2>/dev/null | grep -q ':1194 '; then
        _OV_OK=1
        break
    fi
    sleep 2
    systemctl restart openvpn-server@server >/dev/null 2>&1 || true
done
if ((_OV_OK == 0)); then
    warn "OpenVPN is not listening on UDP 1194 after 2 attempts — check 'systemctl status openvpn-server@server'."
    exit 1
fi
ok "OpenVPN installed. UDP 1194 | Config: /etc/openvpn/server/server.conf"
