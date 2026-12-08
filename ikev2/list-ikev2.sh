#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - ikev2/list-ikev2.sh — list IKEv2 users.
DB="/etc/ikev2/users.db"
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
theme_banner "IKEV2 MEMBERS"
echo ""
if [[ ! -s "$DB" ]]; then
    theme_err "No IKEv2 users found."
    pause
    exec m-ikev2
fi
printf ' %-16s %-14s %-10s %s\n' "USERNAME" "EXPIRES" "STATUS" "PROTOCOL"
echo " ------------------------------------------------------"
while read -r u _p exp; do
    [[ -z "$u" ]] && continue
    exp_ts=$(date -d "$exp" +%s 2>/dev/null || echo 0)
    now_ts=$(date +%s)
    if ((now_ts > exp_ts)); then STATUS="EXPIRED"; else STATUS="ACTIVE"; fi
    printf ' %-16s %-14s %-10s %s\n' "$u" "$exp" "$STATUS" "ikev2"
done <"$DB"
echo ""
pause
exec m-ikev2
