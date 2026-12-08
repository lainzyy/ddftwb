#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - openvpn/add-openvpn.sh
#  Creates an OpenVPN account: builds a client certificate
#  with easy-rsa, bundles it into a ready-to-import .ovpn
#  file (CA + cert + key + tls-auth embedded) and records
#  the user in /etc/vpn/users/<user>.json (protocol openvpn)
#  so list / delete / renew / expiry all work.
#
#  Usage:
#    add-openvpn.sh                 (interactive, from the menu)
#    add-openvpn.sh USER DAYS GB CONN   (non-interactive, panel/bot)
#  DAYS 0 = unlimited expiry. GB / CONN 0 = unlimited.
#  The .ovpn file is saved to /root/accounts/<user>.ovpn.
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

# Non-interactive (panel/bot) mode: add-openvpn.sh USER DAYS GB CONN.
# No prompts, no pause and no `exec m-openvpn` in this mode (v2.47).
NONINTERACTIVE=0
if [[ $# -ge 4 ]]; then
    NONINTERACTIVE=1
    user="$1"
    days="$2"
    gb="$3"
    conn="$4"
fi

[[ "$NONINTERACTIVE" == "1" ]] || clear
if ! ovpn_installed; then
    # The service can be ONLINE while the PKI is gone (it only reads
    # /etc/openvpn/server/*), so say exactly which piece is missing
    # instead of a bare "not installed" — that is the state where
    # no account can be created at all.
    echo "OpenVPN is not installed (or its PKI is missing):"
    ovpn_pki_status
    echo ""
    if [[ "$NONINTERACTIVE" == "1" ]]; then
        theme_err "Cannot create an OpenVPN account — rebuild the PKI from the menu first (OpenVPN menu -> Repair OpenVPN PKI)."
        exit 1
    fi
    echo "Rebuilding the PKI creates a NEW certificate authority:"
    echo "every existing OpenVPN client stops working until it is"
    echo "re-added with a new .ovpn file."
    read -rp "Rebuild the OpenVPN PKI now? Type YES to confirm: " _repair
    if [[ "$_repair" == "YES" ]]; then
        ovpn_repair_pki || {
            theme_err "PKI rebuild failed — see above."
            exit 1
        }
        ovpn_installed || {
            theme_err "PKI rebuilt but the check still fails — see above."
            exit 1
        }
        theme_ok "OpenVPN PKI rebuilt."
        echo ""
    else
        theme_err "Cancelled — no account was created."
        exit 1
    fi
fi

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "     CREATE OPENVPN ACCOUNT"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

if [[ "$NONINTERACTIVE" == "1" ]]; then
    valid_username "$user" || {
        theme_err "Invalid username (3-32 letters, digits, _ or -)."
        exit 1
    }
    [[ "$days" =~ ^[0-9]+$ ]] || {
        theme_err "Invalid expiry days."
        exit 1
    }
    [[ "$gb" =~ ^[0-9]+$ ]] || {
        theme_err "Invalid data limit."
        exit 1
    }
    [[ "$conn" =~ ^[0-9]+$ ]] || {
        theme_err "Invalid connection limit."
        exit 1
    }
else
    read -rp "Username      : " user
    if ! valid_username "$user"; then
        echo ""
        theme_err "Invalid username (3-32 letters, digits, _ or -)."
        exit 1
    fi

    read -rp "Expiry (days, 0 = unlimited): " days
    [[ "$days" =~ ^[0-9]+$ ]] || {
        theme_err "Invalid expiry days."
        exit 1
    }

    read -rp "Data limit (GB, 0 = Unlimited): " gb
    [[ "$gb" =~ ^[0-9]+$ ]] || {
        theme_err "Invalid data limit."
        exit 1
    }

    read -rp "Max connections (0 = Unlimited): " conn
    [[ "$conn" =~ ^[0-9]+$ ]] || {
        theme_err "Invalid connection limit."
        exit 1
    }
fi

# Duplicate username: refuse when the name already has a record
# (any protocol — one username, one protocol, v2.47) or when the
# PKI already holds a client certificate for it.
if [[ -f "$USERS_DIR/$user.json" ]]; then
    _rp=$(user_field "$user" protocol)
    if [[ -n "$_rp" ]]; then
        theme_err "User $user already exists as a $_rp user."
        exit 1
    fi
fi
if ovpn_cert_exists "$user"; then
    theme_err "A client certificate for $user already exists in the OpenVPN PKI — delete it first (del-openvpn.sh) or pick another name."
    exit 1
fi

if [[ "$days" == "0" ]]; then
    EXP="unlimited"
else
    EXP=$(date -d "$days days" +%Y-%m-%d)
fi

# The domain goes on the .ovpn remote line — resolve it BEFORE
# building the certificate so a missing domain never leaves an
# orphaned cert behind (the bundle refuses a blank/N/A domain).
domain=$(ovpn_domain)
[[ -n "$domain" ]] || {
    theme_err "No domain or public IP found — write the server domain to /root/domain first."
    exit 1
}

# Build the client certificate. --batch only: exporting
# EASYRSA_BATCH as well makes easy-rsa 3.1.7 fail with an
# "Option conflict" (same rule as install/openvpn.sh).
cd "$OVPN_EASYRSA_DIR" || {
    theme_err "Cannot enter $OVPN_EASYRSA_DIR."
    exit 1
}
./easyrsa --batch build-client-full "$user" nopass >/dev/null 2>&1 ||
    {
        theme_err "Failed to build the client certificate for $user."
        exit 1
    }
[[ -f "$OVPN_PKI/issued/$user.crt" && -f "$OVPN_PKI/private/$user.key" ]] ||
    {
        theme_err "easyrsa finished but the client certificate/key are missing."
        exit 1
    }

# Rollback on bundle failure: revoke the fresh cert instead of
# leaving an orphan that can connect with no account file.
if ! ovpn_build_bundle "$user" "$domain"; then
    # Rollback via ovpn_revoke: revokes the cert, installs the fresh
    # CRL to /etc/openvpn/server/crl.pem and restarts OpenVPN, so the
    # revoked cert is actually rejected (a bare revoke + gen-crl
    # without installing the CRL never bites).
    ovpn_revoke "$user" || true
    theme_err "Failed to build the .ovpn file — the certificate was revoked and the CRL was updated."
    exit 1
fi
# The bundle helper verifies the file, but never report success on
# a missing/empty config — check once more here.
[[ -s "$OVPN_ACCOUNTS_DIR/$user.ovpn" ]] ||
    {
        ovpn_revoke "$user" || true
        theme_err "The .ovpn file is missing or empty — the certificate was revoked and the CRL was updated."
        exit 1
    }

# Save the record (shared with the web UI and Telegram bot). The
# cert itself carries no password/UUID, so uuid stays empty.
if ! user_record "$user" "openvpn" "" "$EXP" "$gb" "$conn"; then
    ovpn_revoke "$user" || true
    rm -f "$OVPN_ACCOUNTS_DIR/$user.ovpn"
    theme_err "Failed to save the user record — the certificate was revoked and the CRL was updated."
    exit 1
fi

echo ""
theme_ok "OpenVPN account '$user' created successfully!"
echo "  Expiry    : $EXP"
echo "  Data limit: ${gb} GB (0 = unlimited)"
echo "  Max conns : ${conn} (0 = unlimited)"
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
if [[ "$NONINTERACTIVE" == "1" ]]; then
    cat "$OVPN_ACCOUNTS_DIR/$user.ovpn"
else
    cat "$OVPN_ACCOUNTS_DIR/$user.ovpn"
    echo ""
    pause
    exec m-openvpn
fi
