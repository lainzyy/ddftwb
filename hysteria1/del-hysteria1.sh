#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - hysteria1/del-hysteria1.sh — delete a Hysteria1 user (numbered list).
DB="/etc/hysteria1/users.db"
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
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

clear
theme_banner "DELETE HYSTERIA1 USER"
echo ""
mapfile -t users < <(awk '{print $1}' "$DB" 2>/dev/null)
if [[ ${#users[@]} -eq 0 ]]; then
    theme_err "No Hysteria1 users found."
    pause
    exec m-hysteria1
fi
i=1
for u in "${users[@]}"; do
    exp=$(awk -v u="$u" '$1 == u {print $3}' "$DB")
    printf '  %s) %s — expires %s\n' "$i" "$u" "$exp"
    ((i++))
done
echo ""
read -rp "Number (0 to cancel): " num
[[ "$num" =~ ^[0-9]+$ ]] || {
    theme_err "Invalid number."
    exit 1
}
[[ "$num" == "0" ]] && exec m-hysteria1
[[ "$num" -ge 1 && "$num" -le ${#users[@]} ]] || {
    theme_err "Number out of range."
    exit 1
}
user="${users[$((num - 1))]}"
read -rp "Delete Hysteria1 user: $user ? Type YES to confirm: " confirm
[[ "$confirm" == "YES" ]] || {
    echo "Cancelled."
    pause
    exec m-hysteria1
}
db_remove_users "hysteria1" "$user" || exit 1
user_delete_record "$user" || exit 1
rm -f "/etc/vpn/usage/$user.json" "$USERS_DIR/$user.locked"
echo ""
echo "Deleted Hysteria1 user $user."
if grep -qw "^$user" "$DB" 2>/dev/null; then
    theme_err "Verified: $user is STILL in users.db — remove it manually."
else
    theme_ok "Verified: $user is no longer in /etc/hysteria1/users.db."
fi
# v2.52 (M2): the .db check above is not enough — also verify
# against the live config.
if _db_user_live "hysteria1" "$user"; then
    theme_err "Verified: $user is STILL in the live config — remove it manually."
    exit 1
fi
pause
exec m-hysteria1
