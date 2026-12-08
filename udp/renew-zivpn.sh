#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - udp/renew-zivpn.sh — renew a ZiVPN user by days.
DB="/etc/zivpn/users.db"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/udp ]] && DIR=/etc/autoscriptvpn/udp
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
theme_banner "RENEW ZIVPN USER"
echo ""
mapfile -t users < <(awk '{print $1}' "$DB" 2>/dev/null)
if [[ ${#users[@]} -eq 0 ]]; then
    theme_err "No ZiVPN users found."
    pause
    exec m-zivpn
fi
i=1
for u in "${users[@]}"; do
    exp=$(awk -v u="$u" '$1 == u {print $2}' "$DB")
    printf '  %s) %s — expires %s\n' "$i" "$u" "$exp"
    ((i++))
done
echo ""
read -rp "Number (0 to cancel): " num
[[ "$num" =~ ^[0-9]+$ ]] || {
    theme_err "Invalid number."
    exit 1
}
[[ "$num" == "0" ]] && exec m-zivpn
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
old_exp=$(awk -v u="$user" '$1 == u {print $2}' "$DB")
if date -d "$old_exp" +%s >/dev/null 2>&1 && (($(date -d "$old_exp" +%s) > $(date +%s))); then
    base="$old_exp"
else
    base=$(date +%F)
fi
new_exp=$(date -d "$base + $days days" +%Y-%m-%d)
# A GB-locked user's line lives in users.db.locked, not users.db —
# renewing only users.db silently did nothing for locked users.
# A failed rewrite must stop the renew: the old code swallowed the
# error and printed "Renewed" while the expiry never changed.
for _dbf in "$DB" "${DB}.locked"; do
    [[ -f "$_dbf" ]] || continue
    if ! sed -i "s/^$user .*/$user $new_exp/" "$_dbf" 2>/dev/null; then
        theme_err "Failed to update the ZiVPN database ($_dbf) — nothing was renewed."
        exit 1
    fi
done
# v2.48: preserve the saved GB/connection limits (the old "0" "0"
# wiped them on every renew) and rebuild the ZiVPN config so the
# renewed expiry actually takes effect.
gb=$(user_field "$user" data_limit_gb)
conn=$(user_field "$user" conn_limit)
if ! user_record "$user" "zivpn" "" "$new_exp" "${gb:-0}" "${conn:-0}"; then
    theme_err "Failed to save the user record — restoring the previous expiry."
    if [[ -n "$old_exp" ]]; then
        for _dbf in "$DB" "${DB}.locked"; do
            [[ -f "$_dbf" ]] || continue
            sed -i "s/^$user .*/$user $old_exp/" "$_dbf" 2>/dev/null || true
        done
    fi
    exit 1
fi
if ! bash /etc/autoscriptvpn/udp/rebuild-config.sh 2>/dev/null &&
    ! bash "$DIR/rebuild-config.sh" 2>/dev/null; then
    theme_err "The expiry was saved, but the ZiVPN config rebuild failed."
    theme_err "Run Rebuild Config from the ZiVPN menu before using this account."
    pause
    exit 1
fi
echo ""
theme_ok "Renewed: $user now expires $new_exp."
pause
exec m-zivpn
