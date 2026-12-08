#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - openvpn/del-openvpn.sh
#  Deletes an OpenVPN account: revokes the client certificate
#  (CRL regenerated, crl-verify enabled in server.conf so the
#  revoked cert is actually rejected), removes the .ovpn file
#  and the user record.
#
#  Usage:
#    del-openvpn.sh            (interactive numbered list)
#    del-openvpn.sh USER       (non-interactive, panel/bot)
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

NONINTERACTIVE=0
if [[ $# -ge 1 ]]; then
    NONINTERACTIVE=1
    user="$1"
fi

[[ "$NONINTERACTIVE" == "1" ]] || clear
if ! ovpn_installed; then
    theme_err "OpenVPN is not installed (or its PKI is missing):"
    ovpn_pki_status
    exit 1
fi

if [[ "$NONINTERACTIVE" == "0" ]]; then
    mapfile -t users < <(list_users openvpn | awk -F'|' '{print $1}')
    if [[ ${#users[@]} -eq 0 ]]; then
        echo "No OpenVPN users found."
        pause
        exec m-openvpn
    fi
    i=1
    for u in "${users[@]}"; do
        printf '  %s) %s\n' "$i" "$u"
        ((i++))
    done
    echo ""
    read -rp "Number (0 to cancel): " num
    [[ "$num" =~ ^[0-9]+$ ]] || {
        theme_err "Invalid number."
        exit 1
    }
    [[ "$num" == "0" ]] && exec m-openvpn
    [[ "$num" -ge 1 && "$num" -le ${#users[@]} ]] || {
        theme_err "Number out of range."
        exit 1
    }
    user="${users[$((num - 1))]}"

    read -rp "Delete OpenVPN account: $user ? Type YES to confirm: " confirm
    [[ "$confirm" == "YES" ]] || {
        echo "Cancelled."
        pause
        exec m-openvpn
    }
fi

valid_username "$user" || {
    theme_err "Invalid username."
    exit 1
}
# Nothing to delete at all: no record, no cert, no .ovpn file.
if [[ ! -f "$USERS_DIR/$user.json" ]] && ! ovpn_cert_exists "$user" &&
    [[ ! -f "$OVPN_ACCOUNTS_DIR/$user.ovpn" ]]; then
    theme_err "OpenVPN user $user not found."
    [[ "$NONINTERACTIVE" == "1" ]] && exit 1
    pause
    exec m-openvpn
fi

# Revoke first: the cert must stop working even if a later step fails.
# ovpn_revoke returns 2 when the cert IS revoked and the CRL IS
# installed but the service did not restart — the account is dead,
# only the restart needs attention, so still remove the record and
# the .ovpn file (otherwise the account comes back as a "NO CERT"
# zombie that can never be deleted).
ovpn_revoke "$user"
_revoke_rc=$?
if [[ "$_revoke_rc" == "1" ]]; then
    theme_err "Revocation failed for $user — nothing was deleted."
    exit 1
fi

rm -f "$OVPN_ACCOUNTS_DIR/$user.ovpn"
user_delete_record "$user"
rm -f "/etc/vpn/usage/$user.json" "/etc/vpn/users/$user.locked"

echo ""
theme_ok "OpenVPN account '$user' deleted successfully!"
if [[ "$_revoke_rc" == "2" ]]; then
    theme_warn "OpenVPN did NOT restart after the revocation — the certificate is revoked and the CRL is installed, but restart the service ('systemctl restart openvpn-server@server') so the revocation takes effect."
fi
if ovpn_cert_exists "$user"; then
    echo "Verified: $user STILL has a certificate in the PKI — revoke it manually."
    exit 1
else
    echo "Verified: $user has no certificate left in the PKI and no record in /etc/vpn/users/."
fi
if [[ "$NONINTERACTIVE" == "0" ]]; then
    pause
    exec m-openvpn
fi
