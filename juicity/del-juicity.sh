#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - juicity/del-juicity.sh — delete a Juicity user (numbered list).
DB="/etc/juicity/users.db"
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
theme_banner "DELETE JUICITY USER"
echo ""
mapfile -t users < <(awk '{print $1}' "$DB" 2>/dev/null)
if [[ ${#users[@]} -eq 0 ]]; then
    theme_err "No Juicity users found."
    pause
    exec m-juicity
fi
i=1
for u in "${users[@]}"; do
    exp=$(awk -v u="$u" '$1 == u {print $4}' "$DB")
    printf '  %s) %s — expires %s\n' "$i" "$u" "$exp"
    ((i++))
done
echo ""
read -rp "Number (0 to cancel): " num
[[ "$num" =~ ^[0-9]+$ ]] || {
    theme_err "Invalid number."
    exit 1
}
[[ "$num" == "0" ]] && exec m-juicity
[[ "$num" -ge 1 && "$num" -le ${#users[@]} ]] || {
    theme_err "Number out of range."
    exit 1
}
user="${users[$((num - 1))]}"
read -rp "Delete Juicity user: $user ? Type YES to confirm: " confirm
[[ "$confirm" == "YES" ]] || {
    echo "Cancelled."
    pause
    exec m-juicity
}
old_uuid_db=$(awk -v u="$user" '$1 == u {print $2}' "$DB")
db_remove_users "juicity" "$user" || exit 1
user_delete_record "$user" || exit 1
rm -f "/etc/vpn/usage/$user.json" "$USERS_DIR/$user.locked"
echo ""
echo "Deleted Juicity user $user."
if grep -qw "^$user" "$DB" 2>/dev/null; then
    theme_err "Verified: $user is STILL in users.db — remove it manually."
else
    theme_ok "Verified: $user is no longer in /etc/juicity/users.db."
fi
# v2.52 (M2): the .db check above is not enough — also verify
# against the live config.
if _db_user_live "juicity" "$user" "$old_uuid_db"; then
    theme_err "Verified: $user is STILL in the live config — remove it manually."
    exit 1
fi
pause
exec m-juicity
