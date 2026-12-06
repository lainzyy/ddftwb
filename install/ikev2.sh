#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/ikev2.sh
#  Installs IKEv2/IPsec (StrongSwan) on UDP 500 + 4500.
#
#  IKEv2 is the only protocol here that needs NO app at
#  all: iOS, Android, Windows and macOS all have a native
#  IKEv2 client built in. Auth is server certificate + EAP-
#  MSCHAPv2 username/password (no PSK — Windows' native
#  IKEv2 client does not support PSK).
#
#  CRITICAL — the RSA certificate: iOS IKEv2 clients often
#  silently reject ECDSA certificates. The project's main
#  Let's Encrypt cert is ECC (acme.sh --ecc), so IKEv2
#  needs a SEPARATE RSA Let's Encrypt cert for the same
#  domain, issued with acme.sh --keylength 2048 (NOT
#  --key-type rsa — acme.sh has no such parameter; using it
#  fails the issuance silently and leaves /etc/ipsec.d/
#  empty, so IKEv2 can never complete IKE_AUTH) and
#  installed to /etc/ipsec.d/certs/ + /etc/ipsec.d/private/.
#  A renewal deploy-hook re-splits the chain on every
#  renewal (see ikev2/deploy-cert.sh).
#
#  CRITICAL — the CA chain split: Let's Encrypt "Generation
#  Y" chains leaf <- YR2 <- Root YR (cross-signed by ISRG
#  Root X1). strongSwan only loads the FIRST certificate
#  from a multi-cert file, so a combined ca.pem leaves
#  Root YR unloaded and the server sends an incomplete
#  chain; clients fail with "no trusted RSA public key
#  found". The chain MUST be split into one file per CA
#  cert in /etc/ipsec.d/cacerts/ (ikev2/deploy-cert.sh).
#
#  Users live in /etc/ikev2/users.db (lines: "username
#  password expiry"); ikev2/rebuild-config.sh regenerates
#  /etc/ipsec.secrets from it. Adding a user needs NO
#  restart — `ipsec rereadsecrets` reloads the secrets
#  live. Expiry is enforced by the project's own tooling
#  (check-limits.sh removes expired users), same as the
#  other protocols.
#
#  CRITICAL iptables note: UDP 500 and UDP 4500 both fall
#  inside the udp-custom catch-all DNAT (UDP 1:7299), so
#  ACCEPT rules for both must sit BEFORE the DNAT in
#  PREROUTING — the same bug already found live with
#  Hysteria2 443 / ZiVPN 5667 / WireGuard 51820 / OpenVPN
#  1194 (v2.21). IKEv2 also needs MASQUERADE for the client
#  pool 10.10.10.0/24 and a TCPMSS clamp (MTU/MSS fix).
#
#  Binary: StrongSwan 5.9.13 from apt (amd64/arm64/armhf).
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

[[ $EUID -eq 0 ]] || { err "Run as root."; exit 1; }

DOMAIN=$(cat /etc/xray/domain 2>/dev/null || cat /root/domain 2>/dev/null || echo "")
[[ -n "$DOMAIN" ]] || { err "Main domain not found (/etc/xray/domain). Install Xray first."; exit 1; }

step "Installing IKEv2/IPsec (StrongSwan)..."
run_with_progress "Updating package lists" apt-get update -y || warn "apt update failed; continuing."

systemctl stop strongswan-starter >/dev/null 2>&1 || systemctl stop strongswan >/dev/null 2>&1 || true

run_with_progress "Installing StrongSwan" apt-get install -y strongswan strongswan-starter strongswan-pki \
  libcharon-extra-plugins libcharon-extauth-plugins libstrongswan-extra-plugins \
  || { err "Failed to install StrongSwan."; exit 1; }

# --- IP forwarding (required for the client pool) ---
sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
grep -q "^net.ipv4.ip_forward=1" /etc/sysctl.conf 2>/dev/null || \
    echo "net.ipv4.ip_forward=1" >> /etc/sysctl.conf
sysctl -p >/dev/null 2>&1 || true

# --- RSA certificate (iOS-safe; the main cert is ECC) ---
# Issue a separate RSA Let's Encrypt cert for the same domain.
# acme.sh can hold both an ECC and an RSA cert for one domain.
# NOTE: the RSA key is selected with --keylength 2048.
# acme.sh has NO --key-type parameter — using it makes the
# issuance fail ("Unknown parameter") and leaves IKEv2
# without any certificate (the v2.39 live bug).
mkdir -p /etc/ipsec.d/certs /etc/ipsec.d/private /etc/ipsec.d/cacerts
# Install the chain-split helper where acme.sh --reloadcmd can find it.
mkdir -p /etc/autoscriptvpn/ikev2
cp -f "$SCRIPT_DIR/ikev2/deploy-cert.sh" /etc/autoscriptvpn/ikev2/deploy-cert.sh 2>/dev/null || true
chmod +x /etc/autoscriptvpn/ikev2/deploy-cert.sh 2>/dev/null || true
if [[ -f /etc/ipsec.d/certs/fullchain.pem ]] && \
   openssl x509 -in /etc/ipsec.d/certs/fullchain.pem -noout -checkend 0 2>/dev/null && \
   openssl x509 -in /etc/ipsec.d/certs/fullchain.pem -noout -text 2>/dev/null | grep -q "DNS:$DOMAIN"; then
    echo "RSA certificate already covers $DOMAIN."
    # Make sure the chain is split even when the cert already exists.
    bash /etc/autoscriptvpn/ikev2/deploy-cert.sh 2>/dev/null || true
else
    step "Issuing an RSA certificate for $DOMAIN (IKEv2 needs RSA; the main cert is ECC)..."
    if [[ -x ~/.acme.sh/acme.sh ]]; then
        ~/.acme.sh/acme.sh --issue -d "$DOMAIN" --webroot /var/www/html --keylength 2048 \
            || warn "RSA certificate issue failed — IKEv2 will not work until a certificate is installed."
        ~/.acme.sh/acme.sh --install-cert -d "$DOMAIN" \
            --key-file /etc/ipsec.d/private/privkey.pem \
            --fullchain-file /etc/ipsec.d/certs/fullchain.pem \
            --ca-file /etc/ipsec.d/cacerts/ca.pem \
            --reloadcmd "/etc/autoscriptvpn/ikev2/deploy-cert.sh" \
            || warn "RSA certificate install failed."
        # Split the CA chain into one file per cert (see deploy-cert.sh).
        bash /etc/autoscriptvpn/ikev2/deploy-cert.sh 2>/dev/null || warn "CA chain split failed."
    else
        warn "acme.sh not found — cannot issue the RSA certificate. Install Xray first."
    fi
fi
chmod 700 /etc/ipsec.d/private 2>/dev/null || true
chmod 600 /etc/ipsec.d/private/privkey.pem 2>/dev/null || true  # v2.48: RSA private key root-only
# Renewal: acme.sh re-runs the stored --install-cert (whose
# --reloadcmd is ikev2/deploy-cert.sh) on every renewal, so the
# chain is re-split and strongSwan reloaded automatically.
# NOTE: the old /etc/letsencrypt/renewal-hooks/deploy/ hook is
# dead code — acme.sh never uses /etc/letsencrypt/ — remove it
# if a previous install left it behind.
rm -f /etc/letsencrypt/renewal-hooks/deploy/strongswan-reload.sh 2>/dev/null || true

# --- ipsec.conf ---
cat > /etc/ipsec.conf <<EOF
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
config setup
    uniqueids=never

conn ikev2-vpn
    auto=add
    mobike=no
    compress=no
    type=tunnel
    keyexchange=ikev2
    ike=aes256gcm16-prfsha256-ecp256,aes256-sha256-modp2048!
    esp=aes256gcm16-ecp256,aes256-sha256!
    fragmentation=yes
    forceencaps=yes
    rekey=yes
    left=%any4
    leftid=@$DOMAIN
    leftcert=fullchain.pem
    leftsendcert=always
    leftsubnet=0.0.0.0/0
    right=%any4
    rightid=%any
    rightauth=eap-mschapv2
    rightsourceip=10.10.10.0/24
    rightdns=8.8.8.8,8.8.4.4
    rightsendcert=never
    eap_identity=%identity
    reauth=no
    ikelifetime=24h
    lifetime=24h
    dpddelay=30s
    dpdtimeout=120s
    dpdaction=clear
EOF

# --- strongswan.conf (MTU/MSS fix) ---
cat > /etc/strongswan.conf <<'EOF'
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
charon {
    load_modular = yes
    keep_alive = 15
    plugins {
        include strongswan.d/charon/*.conf
        kernel-netlink {
            mtu = 1380
            mss = 1340
        }
    }
}
include strongswan.d/*.conf
EOF

mkdir -p /etc/ikev2
touch /etc/ikev2/users.db
chmod 600 /etc/ikev2/users.db 2>/dev/null || true  # v2.48: user DB holds passwords — root-only
# Write the secrets file (users filled in by rebuild-config.sh).
# v2.55 (E1): -f, not -x — a fresh `git clone` leaves the builder mode 664.
if [[ -f "$SCRIPT_DIR/ikev2/rebuild-config.sh" ]]; then
    bash "$SCRIPT_DIR/ikev2/rebuild-config.sh" 2>/dev/null \
        || warn "rebuild-config.sh failed — writing a minimal secrets file."
fi
# Fallback: if the secrets file is still missing, write a minimal one.
if [[ ! -f /etc/ipsec.secrets ]]; then
    printf ': RSA "privkey.pem"\n' > /etc/ipsec.secrets
    chmod 600 /etc/ipsec.secrets
fi

# --- Firewall ---
# Protect UDP 500 + 4500 from the udp-custom catch-all DNAT: both
# fall inside the DNAT range (1:7299), so without these ACCEPTs an
# IKEv2 connection would be DNATed to udp-custom (36712) and never
# reach charon. (Same pattern as v2.21 for 5667/51820/1194.)
for _p in 500 4500; do
    iptables -t nat -D PREROUTING -p udp --dport "$_p" -j ACCEPT 2>/dev/null || true
    iptables -t nat -C PREROUTING -p udp --dport "$_p" -j ACCEPT 2>/dev/null || \
    iptables -t nat -I PREROUTING 1 -p udp --dport "$_p" -j ACCEPT 2>/dev/null || true
done
# NAT for the client pool 10.10.10.0/24 + TCPMSS clamp (prevents
# sites failing to load through the tunnel).
# v2.47: detect the default interface like wg.sh/openvpn.sh do —
# Oracle Ampere uses ens3, Hostinger eth0; never hardcode either.
# The old `-o eth0` rules never matched on Oracle, so the IKEv2
# client pool got no NAT at all.
IKEV2_IFACE=$(default_iface)
if [[ -z "$IKEV2_IFACE" ]]; then
    err "Failed to detect the default network interface."
    exit 1
fi
# Drop stale rules bound to a hardcoded interface from older installs.
for _old_iface in eth0 ens3; do
    [[ "$_old_iface" == "$IKEV2_IFACE" ]] && continue
    iptables -t nat -D POSTROUTING -s 10.10.10.0/24 -o "$_old_iface" -j MASQUERADE 2>/dev/null || true
    iptables -t mangle -D FORWARD --match policy --pol ipsec --dir in \
        -s 10.10.10.0/24 -o "$_old_iface" -p tcp -m tcp --tcp-flags SYN,RST SYN \
        -m tcpmss --mss 1361:1536 -j TCPMSS --set-mss 1360 2>/dev/null || true
done
iptables -t nat -C POSTROUTING -s 10.10.10.0/24 -o "$IKEV2_IFACE" -j MASQUERADE 2>/dev/null || \
iptables -t nat -A POSTROUTING -s 10.10.10.0/24 -o "$IKEV2_IFACE" -j MASQUERADE 2>/dev/null || true
iptables -t mangle -C FORWARD --match policy --pol ipsec --dir in \
    -s 10.10.10.0/24 -o "$IKEV2_IFACE" -p tcp -m tcp --tcp-flags SYN,RST SYN \
    -m tcpmss --mss 1361:1536 -j TCPMSS --set-mss 1360 2>/dev/null || \
iptables -t mangle -A FORWARD --match policy --pol ipsec --dir in \
    -s 10.10.10.0/24 -o "$IKEV2_IFACE" -p tcp -m tcp --tcp-flags SYN,RST SYN \
    -m tcpmss --mss 1361:1536 -j TCPMSS --set-mss 1360 2>/dev/null || true
iptables -C FORWARD --match policy --pol ipsec --dir in --proto esp -s 10.10.10.0/24 -j ACCEPT 2>/dev/null || \
iptables -A FORWARD --match policy --pol ipsec --dir in --proto esp -s 10.10.10.0/24 -j ACCEPT 2>/dev/null || true
iptables -C FORWARD --match policy --pol ipsec --dir out --proto esp -d 10.10.10.0/24 -j ACCEPT 2>/dev/null || \
iptables -A FORWARD --match policy --pol ipsec --dir out --proto esp -d 10.10.10.0/24 -j ACCEPT 2>/dev/null || true
netfilter-persistent save >/dev/null 2>&1 || true

# --- Verify the RSA certificate before starting strongSwan ---
# Same failure class as the stunnel bug (v2.45): if the RSA cert
# issuance failed (ACME/rate-limit/DNS), strongSwan would start
# without a certificate and every client would fail to
# authenticate, while the module printed ok. Verify the cert
# exists, is non-empty, is not expired, covers $DOMAIN, and that
# the private key exists — before starting the daemon.
# v2.47: also verify the CA chain was actually split (cacerts must
# be non-empty) and the cert matches its private key (modulus check).
if [[ ! -s /etc/ipsec.d/certs/fullchain.pem ]] \
    || ! openssl x509 -in /etc/ipsec.d/certs/fullchain.pem -noout -checkend 0 2>/dev/null \
    || ! openssl x509 -in /etc/ipsec.d/certs/fullchain.pem -noout -text 2>/dev/null | grep -q "DNS:$DOMAIN" \
    || [[ ! -s /etc/ipsec.d/private/privkey.pem ]] \
    || ! ls /etc/ipsec.d/cacerts/*.pem >/dev/null 2>&1 \
    || [[ "$(openssl x509 -in /etc/ipsec.d/certs/fullchain.pem -noout -modulus 2>/dev/null | md5sum | awk '{print $1}')" \
        != "$(openssl rsa -in /etc/ipsec.d/private/privkey.pem -noout -modulus 2>/dev/null | md5sum | awk '{print $1}')" ]]; then
    # v2.54: do not fail the whole module because ACME is not ready yet —
    # install a self-signed RSA stand-in so strongSwan starts, and say so.
    if [[ ! -s /etc/ipsec.d/certs/fullchain.pem ]] || ! openssl x509 -in /etc/ipsec.d/certs/fullchain.pem -noout -checkend 0 2>/dev/null; then
        if openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -keyout /etc/ipsec.d/private/privkey.pem \
              -out /etc/ipsec.d/certs/fullchain.pem -subj "/CN=$DOMAIN" -addext "subjectAltName=DNS:$DOMAIN" >/dev/null 2>&1; then
            chmod 600 /etc/ipsec.d/private/privkey.pem
            cp -f /etc/ipsec.d/certs/fullchain.pem /etc/ipsec.d/cacerts/selfsigned.pem
            touch /etc/vpn/ikev2-selfsigned
            warn "IKEv2 is using a SELF-SIGNED certificate (the Let's Encrypt RSA cert failed). Native clients will refuse it until a real cert is issued."
        fi
    fi
fi
if [[ ! -s /etc/ipsec.d/certs/fullchain.pem || ! -s /etc/ipsec.d/private/privkey.pem ]]; then
    warn "IKEv2 RSA certificate is missing, expired, or does not cover $DOMAIN — strongSwan cannot authenticate clients. Re-issue it with: ~/.acme.sh/acme.sh --issue -d $DOMAIN --webroot /var/www/html --keylength 2048 && bash /etc/autoscriptvpn/ikev2/deploy-cert.sh, then run 'systemctl start strongswan-starter'."
    exit 1
fi

# strongSwan unit name differs: strongswan-starter (Debian/Ubuntu >= 18.04) or strongswan (alias on older ones).
IKEV2_UNIT=strongswan-starter
systemctl cat strongswan-starter >/dev/null 2>&1 || IKEV2_UNIT=strongswan
enable_service "$IKEV2_UNIT"
ok "IKEv2/IPsec installed. UDP ports 500 + 4500 | Client pool 10.10.10.0/24 | Users: /etc/ikev2/users.db"
