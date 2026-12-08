#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - openvpn/show-openvpn.sh
#  Shows one OpenVPN user's .ovpn configuration (prints the
#  full file so it can be copied). If the account file was
#  lost but the certificate still exists in the PKI, the
#  bundle is rebuilt from the PKI instead of failing.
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
if ! ovpn_installed; then
    theme_err "OpenVPN is not installed (or its PKI is missing):"
    ovpn_pki_status
    pause
    exec m-openvpn
fi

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

ovpn_file="$OVPN_ACCOUNTS_DIR/$user.ovpn"
if [[ ! -f "$ovpn_file" ]]; then
    if ovpn_cert_exists "$user"; then
        echo ""
        echo "Account file missing — rebuilding it from the PKI..."
        ovpn_build_bundle "$user" "$(ovpn_domain)" ||
            {
                theme_err "Could not rebuild the .ovpn file for $user."
                pause
                exec m-openvpn
            }
    else
        theme_err "No .ovpn file and no certificate for $user — delete this account and re-add it."
        pause
        exec m-openvpn
    fi
fi

echo ""
echo "OpenVPN config for $user ($ovpn_file):"
echo "----------------------------------------"
cat "$ovpn_file"
echo "----------------------------------------"
echo ""
echo "How to connect: install OpenVPN Connect (iOS / Android /"
echo "Windows / macOS) or OpenVPN for Android, import this .ovpn"
echo "file (Import / Import Profile from File) and tap Connect."
echo "Server: $(ovpn_domain) (UDP port 1194)."
echo ""
pause
exec m-openvpn
