#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - openvpn/renew-openvpn.sh
#  Renews an OpenVPN account by days: extends the expiry in
#  the user record (tools/renew.sh openvpn USER DAYS delegates to
#  this script for the panel/bot — see tools/renew.sh:34-43).
#  NOTE: the client certificate itself is long-lived (easy-rsa
#  default 825 days) and is NOT re-issued here — only the
#  account expiry in the record changes, so the existing
#  .ovpn file keeps working and nothing needs re-importing.
#  Rule: new expiry = current expiry + days; if already
#  expired or unlimited, new expiry = today + days.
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

# Non-interactive (panel/bot) mode: renew-openvpn.sh USER DAYS.
# Record-only: the client certificate is long-lived and is NOT
# re-issued, so no PKI is needed here and the service does not
# have to be up — only the expiry in the record changes.
if [[ $# -ge 2 ]]; then
    user="$1"
    days="$2"
    valid_username "$user" || {
        theme_err "Invalid username."
        exit 1
    }
    [[ "$days" =~ ^[0-9]+$ && "$days" -gt 0 ]] || {
        theme_err "Invalid days."
        exit 1
    }
    [[ "$(user_field "$user" protocol)" == "openvpn" ]] || {
        theme_err "No OpenVPN user $user."
        exit 1
    }
    old_exp=$(user_field "$user" expiry)
    if [[ -z "$old_exp" || "$old_exp" == "unlimited" ]]; then
        base=$(date +%F)
    elif date -d "$old_exp" +%s >/dev/null 2>&1 && (($(date -d "$old_exp" +%s) > $(date +%s))); then
        base="$old_exp"
    else
        base=$(date +%F)
    fi
    new_exp=$(date -d "$base + $days days" +%Y-%m-%d)
    uuid=$(user_field "$user" uuid)
    gb=$(user_field "$user" data_limit_gb)
    conn=$(user_field "$user" conn_limit)
    user_record "$user" "openvpn" "$uuid" "$new_exp" "${gb:-0}" "${conn:-0}" ||
        {
            theme_err "Failed to save the new expiry."
            exit 1
        }
    echo "Renewed: $user ($old_exp -> $new_exp)."
    echo "The client certificate was not re-issued — the existing .ovpn file keeps working."
    exit 0
fi

clear
theme_banner "RENEW OPENVPN USER"
echo ""

ovpn_installed || {
    theme_err "OpenVPN is not installed!"
    pause
    exec m-openvpn
}

mapfile -t users < <(list_users openvpn | awk -F'|' '{print $1}')
if [[ ${#users[@]} -eq 0 ]]; then
    theme_err "No OpenVPN users found."
    pause
    exec m-openvpn
fi

i=1
for u in "${users[@]}"; do
    exp=$(user_field "$u" expiry)
    printf '  %s) %s — expires %s\n' "$i" "$u" "${exp:-unlimited}"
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

echo ""
echo "Add days: 1) 7   2) 30   3) 90   4) 180   5) Custom"
read -rp "Choice: " choice
case "$choice" in
    1) days=7 ;; 2) days=30 ;; 3) days=90 ;; 4) days=180 ;;
    5) read -rp "Custom days: " days ;;
    *)
        theme_err "Invalid choice."
        exit 1
        ;;
esac
[[ "$days" =~ ^[0-9]+$ && "$days" -gt 0 ]] || {
    theme_err "Invalid days."
    exit 1
}

old_exp=$(user_field "$user" expiry)
if [[ -z "$old_exp" || "$old_exp" == "unlimited" ]]; then
    base=$(date +%F)
elif date -d "$old_exp" +%s >/dev/null 2>&1 && (($(date -d "$old_exp" +%s) > $(date +%s))); then
    base="$old_exp"
else
    base=$(date +%F)
fi
new_exp=$(date -d "$base + $days days" +%Y-%m-%d)

echo ""
echo "Renew $user: $old_exp -> $new_exp (+$days days)?"
read -rp "Type YES to confirm: " confirm
[[ "$confirm" == "YES" ]] || {
    echo "Cancelled."
    pause
    exec m-openvpn
}

uuid=$(user_field "$user" uuid)
gb=$(user_field "$user" data_limit_gb)
conn=$(user_field "$user" conn_limit)
user_record "$user" "openvpn" "$uuid" "$new_exp" "${gb:-0}" "${conn:-0}" ||
    {
        theme_err "Failed to save the new expiry."
        exit 1
    }

echo ""
theme_ok "Renewed: $user ($old_exp -> $new_exp)."
echo "The client certificate was not re-issued — the existing .ovpn file keeps working."
echo ""
pause
exec m-openvpn
