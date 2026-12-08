#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - reality/trial-reality.sh — create a 1-day trial Reality user.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/reality ]] && DIR=/etc/autoscriptvpn/reality
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _x in /etc/autoscriptvpn/xray/xray-users.sh "$DIR/../xray/xray-users.sh"; do
    [[ -f "$_x" ]] && {
        source "$_x"
        break
    }
done

clear
theme_banner "TRIAL REALITY USER"
echo ""
user="trial$(tr -dc 'a-z0-9' </dev/urandom | head -c 6)"
# v2.48: loop until the generated trial name is absent — two
# trials in the same second (date-based) or a random collision
# used to overwrite an existing trial account.
while [[ -f "/etc/vpn/users/$user.json" ]] || id "$user" &>/dev/null 2>&1; do
    user="trial$(tr -dc 'a-z0-9' </dev/urandom | head -c 6)"
done
uuid=$(new_uuid)
exp=$(date -d "1 days" +"%Y-%m-%d")
domain=$(xray_domain)
[[ -n "$domain" ]] || {
    theme_err "Domain is not set."
    exit 1
}
xray_backup
if ! _jq_add reality "$uuid" "$user" "id"; then
    theme_err "Failed to add the trial user to the Xray config."
    exit 1
fi
user_record "$user" "reality" "$uuid" "$exp" "0" "0"
xray_show_links reality "$user" "$uuid" "$domain" "$exp (1 day)"
echo ""
read -n 1 -s -r -p "Press any key to go back to the menu..."
exec m-reality
