#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - ssh/listssh.sh — list all SSH members with limits.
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
theme_banner "LIST SSH MEMBERS"
echo ""
printf ' %-4s %-18s %-12s %-10s %-10s %s\n' "NO" "USERNAME" "EXPIRES" "DATA GB" "MAX CONN" "STATUS"
theme_rule
i=1
while IFS='|' read -r u exp _uuid; do
    [[ -n "$u" ]] || continue
    gb=$(user_field "$u" data_limit_gb)
    conn=$(user_field "$u" conn_limit)
    if id "$u" &>/dev/null; then status="ACTIVE"; else status="MISSING"; fi
    if [[ "$exp" != "unlimited" && -n "$exp" ]] && date -d "$exp" +%s >/dev/null 2>&1 &&
        (($(date -d "$exp" +%s) < $(date +%s))); then status="EXPIRED"; fi
    printf ' %-4s %-18s %-12s %-10s %-10s %s\n' "$i" "$u" "${exp:-unlimited}" "${gb:-0}" "${conn:-0}" "$status"
    ((i++))
done < <(list_users ssh)
theme_rule
echo ""
echo "Total SSH users: $((i - 1))"
echo ""
pause
exec m-ssh
