#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ddftwb - ssh/checkssh.sh — real SSH login check (who/sshd).
for _t in /etc/ddftwb/theme.sh /root/ddftwb/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _l in /etc/ddftwb/lib.sh /root/ddftwb/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

clear
theme_banner "CHECK SSH LOGIN"
echo ""
printf ' %-18s %-12s %-20s %s\n' "USERNAME" "SESSIONS" "LIMIT" "STATUS"
theme_rule
online=$(ssh_online_users)
if [[ -z "$online" ]]; then
    echo "No SSH users are logged in right now."
else
    while read -r u; do
        [[ -n "$u" ]] || continue
        limit=$(user_field "$u" conn_limit)
        [[ -z "$limit" ]] && limit="0"
        [[ "$limit" == "0" ]] && limit="Unlimited"
        count=$(ssh_session_count "$u")
        printf ' %-18s %-12s %-20s %s\n' "$u" "$count" "$limit" "ONLINE"
    done <<<"$online"
fi
theme_rule
echo ""
echo "Online SSH users: $(online_count ssh)"
echo ""
pause
exec m-ssh
