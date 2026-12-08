#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - ssh/renewssh.sh — renew an SSH user by days.
# Rule: new expiry = current expiry + days. If the account is
# already expired or unlimited, new expiry = today + days.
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

clear
theme_banner "RENEW SSH USER"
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
    printf '  %s) %s — expires %s\n' "$i" "$u" "${exp:-unlimited}"
    ((i++))
done
echo ""
read -rp "Number (0 to cancel): " num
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
    exec m-ssh
}

chage -E "$new_exp" "$user" 2>/dev/null || usermod -e "$new_exp" "$user" 2>/dev/null ||
    {
        theme_err "Failed to update the account expiry."
        exit 1
    }

# Update the record, keeping UUID/limits unchanged. A failed
# record must abort: the system expiry was already updated, so
# printing "Renewed" afterwards would lie about the record.
uuid=$(user_field "$user" uuid)
gb=$(user_field "$user" data_limit_gb)
conn=$(user_field "$user" conn_limit)
user_record "$user" "ssh" "$uuid" "$new_exp" "${gb:-0}" "${conn:-0}" ||
    {
        theme_err "Failed to update the user record."
        exit 1
    }

echo ""
theme_ok "Renewed: $user now expires $new_exp."
echo ""
pause
exec m-ssh
