#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - mieru/renew-mieru.sh — renew a Mieru user by days.
# Rule: new expiry = current expiry + days. If the account is already
# expired, new expiry = today + days.
DB="/etc/mieru/users.db"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/mieru ]] && DIR=/etc/autoscriptvpn/mieru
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
theme_banner "RENEW MIERU USER"
echo ""
mapfile -t users < <(awk '{print $1}' "$DB" 2>/dev/null)
if [[ ${#users[@]} -eq 0 ]]; then
    theme_err "No Mieru users found."
    pause
    exec m-mieru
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
[[ "$num" == "0" ]] && exec m-mieru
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

old_exp=$(awk -v u="$user" '$1 == u {print $3}' "$DB")
if date -d "$old_exp" +%s >/dev/null 2>&1 && (($(date -d "$old_exp" +%s) > $(date +%s))); then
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
    exec m-mieru
}

# Update the expiry in users.db and in the shared record.
pass=$(awk -v u="$user" '$1 == u {print $2}' "$DB")
# v2.48: escape the stored password for the sed replacement
# (a legacy password containing | & or \ would corrupt the line).
pass_esc=$(printf '%s' "$pass" | sed -e 's/[|&\\]/\\&/g')
sed -i "s|^$user .*|$user $pass_esc $new_exp|" "$DB"
uuid=$(user_field "$user" uuid)
gb=$(user_field "$user" data_limit_gb)
conn=$(user_field "$user" conn_limit)
# v2.52 (M2): a failed record write or rebuild rolls the renewal
# back (restore the old expiry in the .db and the record) instead
# of leaving the .db and the record out of sync.
if ! user_record "$user" "mieru" "$uuid" "$new_exp" "${gb:-0}" "${conn:-0}"; then
    sed -i "s|^$user .*|$user $pass_esc $old_exp|" "$DB"
    theme_err "Failed to write the user record — renewal aborted."
    exit 1
fi
if ! bash "$DIR/rebuild-config.sh"; then
    sed -i "s|^$user .*|$user $pass_esc $old_exp|" "$DB"
    user_record "$user" "mieru" "$uuid" "${old_exp:-unlimited}" "${gb:-0}" "${conn:-0}"
    theme_err "Failed to rebuild the Mieru config — renewal aborted."
    exit 1
fi
# v2.52 (M2): the renewed user must still be present in the live
# config. A read failure only warns (see the add script).
_db_user_live "mieru" "$user"
_live_rc=$?
if [[ "$_live_rc" == "1" ]]; then
    theme_err "The user is not in the live Mieru config after renewal — check the service."
    exit 1
elif [[ "$_live_rc" == "2" ]]; then
    theme_warn "Could not read the live Mieru config (mita not reachable) — renewal is unverified."
fi

echo ""
theme_ok "Renewed: $user now expires $new_exp."
echo ""
pause
exec m-mieru
