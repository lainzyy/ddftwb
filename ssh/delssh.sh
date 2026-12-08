#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - ssh/delssh.sh — delete an SSH user by numbered list.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

# Non-interactive (panel/bot) mode: delssh.sh USER deletes without
# prompts, pause or `exec m-ssh` (v2.47).
if [[ $# -ge 1 && -n "${1:-}" ]]; then
    user="$1"
    uid=$(id -u "$user" 2>/dev/null || true)
    [[ -n "$uid" ]] || {
        echo "User $user does not exist."
        exit 1
    }
    pkill -u "$user" 2>/dev/null || true
    sleep 1
    userdel -f -r "$user" >/dev/null 2>&1 || userdel -f "$user" >/dev/null 2>&1 || true
    # Verify the system user is really gone BEFORE deleting the
    # record: a failed userdel used to leave an orphan account with
    # a valid password, invisible to list/panel, limits unenforced.
    if id "$user" &>/dev/null; then
        echo "Failed to remove the system user $user — the record was kept so the account stays visible."
        exit 1
    fi
    user_delete_record "$user"
    rm -f "/root/accounts/$user.txt" "/etc/vpn/usage/$user.json" "/etc/vpn/users/$user.trial" "/etc/vpn/users/$user.locked"
    if [[ -n "$uid" ]]; then
        iptables -D VPNACCT -m owner --uid-owner "$uid" -j RETURN 2>/dev/null || true
        netfilter-persistent save >/dev/null 2>&1 || true
    fi
    echo "Deleted SSH user $user."
    exit 0
fi

clear
theme_banner "DELETE SSH USER"
echo ""
echo "Pick a number (0 to cancel):"
echo ""

mapfile -t users < <(list_users ssh | awk -F'|' '{print $1}')
if [[ ${#users[@]} -eq 0 ]]; then
    theme_err "No SSH users found."
    pause
    exec m-ssh
fi

i=1
for u in "${users[@]}"; do
    exp=$(user_field "$u" expiry)
    gb=$(user_field "$u" data_limit_gb)
    conn=$(user_field "$u" conn_limit)
    printf '  %s) %s — expires %s — %s GB — max %s connections\n' "$i" "$u" "${exp:-unlimited}" "${gb:-0}" "${conn:-0}"
    ((i++))
done
echo ""
read -rp "Number: " num
[[ "$num" =~ ^[0-9]+$ ]] || {
    theme_err "Invalid number."
    exit 1
}
[[ "$num" == "0" ]] && exec m-ssh
[[ "$num" -ge 1 && "$num" -le ${#users[@]} ]] || {
    theme_err "Number out of range."
    exit 1
}

user="${users[$((num - 1))]}"
echo ""
read -rp "Delete SSH user: $user ? Type YES to confirm: " confirm
[[ "$confirm" == "YES" ]] || {
    echo "Cancelled."
    pause
    exec m-ssh
}

# Kill sessions, remove the system user, remove records.
uid=$(id -u "$user" 2>/dev/null || true)
pkill -u "$user" 2>/dev/null || true
sleep 1
userdel -f -r "$user" >/dev/null 2>&1 || userdel -f "$user" >/dev/null 2>&1 || true
# Verify the system user is really gone BEFORE deleting the record
# (see the non-interactive path above).
if id "$user" &>/dev/null; then
    theme_err "Failed to remove the system user $user — the record was kept so the account stays visible."
    pause
    exec m-ssh
fi
user_delete_record "$user"
rm -f "/root/accounts/$user.txt" "/etc/vpn/usage/$user.json" "/etc/vpn/users/$user.trial" "/etc/vpn/users/$user.locked"
if [[ -n "$uid" ]]; then
    iptables -D VPNACCT -m owner --uid-owner "$uid" -j RETURN 2>/dev/null || true
    netfilter-persistent save >/dev/null 2>&1 || true
fi

echo ""
theme_ok "Deleted SSH user $user (sessions killed, system user removed, record removed)."
echo ""
pause
exec m-ssh
