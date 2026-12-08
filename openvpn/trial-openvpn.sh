#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - openvpn/trial-openvpn.sh
#  1-day trial OpenVPN account: a short-lived client
#  certificate + record. The daily expire-accounts sweep
#  revokes the certificate when the record expires, like any
#  other OpenVPN account. Mirrors ikev2/trial-ikev2.sh.
#  Trial: 1 GB, 1 connection, expires tomorrow (same
#  convention as the SSH and ZiVPN trials).
#  Telegram: @PacketBreaker
# ==========================================================
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh ../theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/openvpn ]] && DIR=/etc/autoscriptvpn/openvpn
# shellcheck disable=SC1091
source "$DIR/ovpn-lib.sh"

clear
theme_banner "TRIAL OPENVPN ACCOUNT"
echo ""

if ! ovpn_installed; then
    echo "OpenVPN is not installed (or its PKI is missing):"
    ovpn_pki_status
    echo ""
    theme_err "Cannot create a trial account — rebuild the PKI from the menu first (OpenVPN menu -> Repair OpenVPN PKI)."
    pause
    exec m-openvpn
fi

user="trial$(tr -dc 'a-z0-9' </dev/urandom | head -c 6)"
# Loop until the generated trial name is absent — a random
# collision used to overwrite an existing trial account.
while [[ -f "/etc/vpn/users/$user.json" ]] || ovpn_cert_exists "$user"; do
    user="trial$(tr -dc 'a-z0-9' </dev/urandom | head -c 6)"
done
EXP=$(date -d "tomorrow" +%Y-%m-%d)
domain=$(ovpn_domain)
[[ -n "$domain" ]] || {
    theme_err "No domain or public IP found — write the server domain to /root/domain first."
    pause
    exec m-openvpn
}

# Build the client certificate. --batch only: exporting
# EASYRSA_BATCH as well makes easy-rsa 3.1.7 fail with an
# "Option conflict" (same rule as add-openvpn.sh).
cd "$OVPN_EASYRSA_DIR" || {
    theme_err "Cannot enter $OVPN_EASYRSA_DIR."
    pause
    exec m-openvpn
}
./easyrsa --batch build-client-full "$user" nopass >/dev/null 2>&1 ||
    {
        theme_err "Failed to build the client certificate for $user."
        pause
        exec m-openvpn
    }
[[ -f "$OVPN_PKI/issued/$user.crt" && -f "$OVPN_PKI/private/$user.key" ]] ||
    {
        theme_err "easyrsa finished but the client certificate/key are missing."
        pause
        exec m-openvpn
    }

# Rollback on bundle/record failure: revoke the fresh cert instead
# of leaving an orphan that can connect with no account file.
if ! ovpn_build_bundle "$user" "$domain"; then
    ./easyrsa --batch revoke "$user" >/dev/null 2>&1 || true
    ./easyrsa --batch gen-crl >/dev/null 2>&1 || true
    theme_err "Failed to build the .ovpn file — the certificate was revoked again."
    pause
    exec m-openvpn
fi
if ! user_record "$user" "openvpn" "" "$EXP" "1" "1"; then
    ./easyrsa --batch revoke "$user" >/dev/null 2>&1 || true
    ./easyrsa --batch gen-crl >/dev/null 2>&1 || true
    rm -f "$OVPN_ACCOUNTS_DIR/$user.ovpn"
    theme_err "Failed to save the user record — the certificate was revoked again."
    pause
    exec m-openvpn
fi

echo ""
theme_ok "OpenVPN trial account '$user' created!"
echo "  Expiry    : $EXP (trial: 1 GB, 1 connection)"
echo "  Config    : $OVPN_ACCOUNTS_DIR/$user.ovpn"
echo ""
echo "How to connect:"
echo "  1. Install OpenVPN Connect (iOS / Android / Windows / macOS)"
echo "     or OpenVPN for Android (Android)."
echo "  2. Copy $OVPN_ACCOUNTS_DIR/$user.ovpn to your phone or"
echo "     computer and open it in the app (Import / Import Profile"
echo "     from File)."
echo "  3. Tap Connect. Server: $domain (UDP port 1194)."
echo "  4. Keep this file private — it is your personal login."
echo ""
pause
exec m-openvpn
