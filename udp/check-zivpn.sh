#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - udp/check-zivpn.sh — list ZiVPN members + expiry status.
DB="/etc/zivpn/users.db"
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done

clear
theme_banner "ZIVPN MEMBERS"
echo ""
if [[ ! -s "$DB" ]]; then
    echo "No ZiVPN users found!"
    echo ""
    pause
    exec m-zivpn
fi
printf ' %-4s %-18s %-15s %-10s\n' "NO" "USERNAME" "EXPIRED" "STATUS"
theme_rule
NO=1
while read -r user exp; do
    [[ -z "$user" ]] && continue
    exp_ts=$(date -d "$exp" +%s 2>/dev/null || echo 0)
    now_ts=$(date +%s)
    if ((now_ts > exp_ts)); then STATUS="EXPIRED"; else STATUS="ACTIVE"; fi
    printf ' %-4s %-18s %-15s %-10s\n' "$NO" "$user" "$exp" "$STATUS"
    ((NO++))
done <"$DB"
theme_rule
echo ""
echo "Total users: $((NO - 1))"
echo ""
pause
exec m-zivpn
