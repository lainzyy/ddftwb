#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - openvpn/ovpn-lib.sh
#  Shared helpers for the OpenVPN account scripts
#  (add/del/list/renew/show). Sourced, never run directly.
#
#  Paths (set by install/openvpn.sh — do NOT change here):
#    PKI          /etc/openvpn/easy-rsa  (easyrsa binary + pki/)
#    Server files /etc/openvpn/server/   (ca.crt, server.crt/key,
#                 dh.pem, ta.key, server.conf, crl.pem)
#    Template     /etc/openvpn/client-template/client.ovpn
#    Accounts     /root/accounts/<user>.ovpn
#  The server config and CA are never touched by these helpers:
#  only per-client certificates are built, revoked and bundled.
# ==========================================================

OVPN_EASYRSA_DIR="/etc/openvpn/easy-rsa"
OVPN_PKI="$OVPN_EASYRSA_DIR/pki"
OVPN_SERVER_DIR="/etc/openvpn/server"
OVPN_TEMPLATE="/etc/openvpn/client-template/client.ovpn"
OVPN_ACCOUNTS_DIR="/root/accounts"

# ovpn_installed -> 0 when OpenVPN + its PKI exist on this server.
ovpn_installed() {
    [[ -x "$OVPN_EASYRSA_DIR/easyrsa" && -f "$OVPN_PKI/ca.crt" \
        && -f "$OVPN_SERVER_DIR/server.conf" ]]
}

# ovpn_domain -> the domain clients connect to (fallback: public IP).
ovpn_domain() {
    local d=""
    d=$(cat /etc/xray/domain 2>/dev/null | tr -d '[:space:]')
    [[ -n "$d" ]] || d=$(cat /root/domain 2>/dev/null | tr -d '[:space:]')
    [[ -n "$d" ]] || d=$(get_public_ip 2>/dev/null)
    printf '%s' "$d"
}

# ovpn_cert_exists USER -> 0 when a client cert (or pending request)
# for this user already exists in the PKI.
ovpn_cert_exists() {
    [[ -f "$OVPN_PKI/issued/$1.crt" || -f "$OVPN_PKI/reqs/$1.req" ]]
}

# ovpn_build_bundle USER -> writes /root/accounts/<user>.ovpn.
# Base is the client template (remote line refreshed to the current
# domain), then the CA, client cert/key and tls-auth key are embedded
# inline, so the single .ovpn file is all the client needs.
# Returns 0 on success, 1 when a required file is missing.
ovpn_build_bundle() {
    local user="$1" domain="$2" out="$OVPN_ACCOUNTS_DIR/$1.ovpn"
    local ca_cert="$OVPN_SERVER_DIR/ca.crt"
    local client_cert="$OVPN_PKI/issued/$user.crt"
    local client_key="$OVPN_PKI/private/$user.key"
    local ta_key="$OVPN_SERVER_DIR/ta.key"

    [[ -f "$client_cert" ]] || { echo "Client certificate not found: $client_cert" >&2; return 1; }
    [[ -f "$client_key" ]]   || { echo "Client key not found: $client_key" >&2; return 1; }
    [[ -f "$ca_cert" ]]      || ca_cert="$OVPN_PKI/ca.crt"
    [[ -f "$ca_cert" ]]      || { echo "CA certificate not found." >&2; return 1; }
    [[ -f "$ta_key" ]]       || ta_key="$OVPN_EASYRSA_DIR/ta.key"
    [[ -f "$ta_key" ]]       || { echo "TLS-auth key not found." >&2; return 1; }
    [[ -n "$domain" ]]       || domain=$(ovpn_domain)
    [[ -n "$domain" ]]       || { echo "No domain or public IP found for the remote line." >&2; return 1; }

    mkdir -p "$OVPN_ACCOUNTS_DIR"

    # Base config: the template when present, otherwise a minimal
    # client config matching server.conf (UDP 1194, AES-256-GCM,
    # SHA256, tls-auth key-direction 1).
    if [[ -f "$OVPN_TEMPLATE" ]]; then
        grep -v '^remote ' "$OVPN_TEMPLATE" > "$out" \
            || { echo "Failed to write $out." >&2; return 1; }
    else
        cat > "$out" <<EOF
client
dev tun
proto udp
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
    fi
    printf 'remote %s 1194\n' "$domain" >> "$out"

    {
        printf '<ca>\n'
        cat "$ca_cert"
        printf '</ca>\n'
        printf '<cert>\n'
        cat "$client_cert"
        printf '</cert>\n'
        printf '<key>\n'
        cat "$client_key"
        printf '</key>\n'
        printf '<tls-auth>\n'
        cat "$ta_key"
        printf '</tls-auth>\n'
    } >> "$out" || { echo "Failed to write $out." >&2; return 1; }
    chmod 600 "$out"
    return 0
}

# ovpn_revoke USER -> revokes the client cert and regenerates the
# CRL into /etc/openvpn/server/crl.pem, enabling crl-verify in
# server.conf (appended once) so the revoked cert is actually
# rejected, then restarts OpenVPN. Returns 0 on success.
# No-op (0) when the user has no certificate in the PKI.
ovpn_revoke() {
    local user="$1"
    ovpn_cert_exists "$user" || return 0
    cd "$OVPN_EASYRSA_DIR" || return 1
    # NOTE: do NOT export EASYRSA_BATCH — easy-rsa 3.1.7 treats an
    # option set both via environment and --batch as an "Option
    # conflict" (same rule as install/openvpn.sh).
    ./easyrsa --batch revoke "$user" >/dev/null 2>&1 \
        || echo "Warning: easyrsa revoke reported a failure for $user — continuing with the CRL rebuild." >&2
    ./easyrsa --batch gen-crl >/dev/null 2>&1 \
        || { echo "Failed to regenerate the CRL." >&2; return 1; }
    [[ -f "$OVPN_PKI/crl.pem" ]] || { echo "CRL not found after gen-crl." >&2; return 1; }
    cp -f "$OVPN_PKI/crl.pem" "$OVPN_SERVER_DIR/crl.pem" \
        || { echo "Failed to install the CRL." >&2; return 1; }
    chmod 644 "$OVPN_SERVER_DIR/crl.pem"
    # Revocation only bites when the server checks the CRL.
    if ! grep -q '^crl-verify' "$OVPN_SERVER_DIR/server.conf" 2>/dev/null; then
        printf 'crl-verify crl.pem\n' >> "$OVPN_SERVER_DIR/server.conf"
    fi
    systemctl restart openvpn-server@server 2>/dev/null || true
    sleep 1
    systemctl is-active --quiet openvpn-server@server 2>/dev/null || {
        echo "OpenVPN failed to restart after revocation — check 'systemctl status openvpn-server@server'." >&2
        return 1
    }
    return 0
}
