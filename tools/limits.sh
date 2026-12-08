#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - tools/limits.sh — set limits for a user.
# Usage: limits.sh <username> [data_gb] [conn_limit]
# With no numbers, it asks interactively. Limits are stored
# in the user record and enforced by tools/check-limits.sh
# (every 10 minutes) and at SSH login.
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done

user="$1"
gb="$2"
conn="$3"
if [[ -z "$user" ]]; then
    clear
    theme_banner "SET USER LIMITS"
    echo ""
    mapfile -t _users < <(for _f in /etc/vpn/users/*.json; do
        [[ -f "$_f" ]] || continue
        basename "$_f" .json
    done)
    [[ ${#_users[@]} -eq 0 ]] && {
        theme_err "No users found."
        pause
        exec menu
    }
    i=1
    for u in "${_users[@]}"; do
        printf '  %s) %s\n' "$i" "$u"
        ((i++))
    done
    echo ""
    read -rp "Number (0 to cancel): " num
    [[ "$num" =~ ^[0-9]+$ ]] || {
        theme_err "Invalid number."
        exit 1
    }
    [[ "$num" == "0" ]] && exec menu
    [[ "$num" -ge 1 && "$num" -le ${#_users[@]} ]] || {
        theme_err "Number out of range."
        exit 1
    }
    user="${_users[$((num - 1))]}"
    read -rp "Data limit in GB (0 = Unlimited): " gb
    read -rp "Max connections (0 = Unlimited): " conn
fi
[[ "$gb" =~ ^[0-9]+$ ]] || {
    echo "Invalid data limit."
    exit 1
}
[[ "$conn" =~ ^[0-9]+$ ]] || {
    echo "Invalid connection limit."
    exit 1
}
proto=$(user_field "$user" protocol)
uuid=$(user_field "$user" uuid)
exp=$(user_field "$user" expiry)
[[ -n "$proto" ]] || {
    echo "User not found: $user"
    exit 1
}
user_record "$user" "$proto" "$uuid" "${exp:-unlimited}" "$gb" "$conn"
echo "Limits for $user: $gb GB, max $conn connections."

# v2.48: when run interactively from the Tools menu, pause so the
# result is readable before returning to the menu (non-TTY callers
# — panel/bot/cron — are unaffected).
if [[ -t 0 ]]; then
    echo ""
    pause
    exec menu
fi
