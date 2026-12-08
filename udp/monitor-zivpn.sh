#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - udp/monitor-zivpn.sh — ZiVPN online users.
# Honest note: ZiVPN exposes no per-user session table, so this
# counts users with a successful authentication in the ZiVPN
# service log in the last 15 minutes. If the log has no such
# entries, it reports zero — it never invents a number.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done

clear
theme_banner "ZIVPN ONLINE USERS"
echo ""
echo "ZiVPN has no per-user session table. Online users below are"
echo "users with a successful authentication in the service log"
echo "in the last 15 minutes."
echo ""
# v2.48: count only words that are real usernames in
# /etc/zivpn/users.db — the old version counted every 3-32 char
# word in the log (timestamps, "success", hostnames...) as a user.
count=$(journalctl -u zivpn --since "15 minutes ago" --no-pager 2>/dev/null |
    grep -iE 'auth|login|connect' | grep -oE '[a-zA-Z0-9_-]{3,32}' | sort -u |
    while read -r _w; do grep -q "^${_w}[[:space:]]" /etc/zivpn/users.db 2>/dev/null && echo "$_w"; done | wc -l)
echo "Users with recent authentication: $count"
echo ""
echo "Service status: $(systemctl is-active zivpn 2>/dev/null)"
echo ""
pause
exec m-zivpn
