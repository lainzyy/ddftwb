#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - udp/monitor-zivpn.sh — ZiVPN online users.
# Honest note: ZiVPN exposes no per-user session table, so this
# counts users with a successful authentication in the ZiVPN
# service log in the last 15 minutes. If the log has no such
# entries, it reports zero — it never invents a number.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done

clear
theme_banner "ZIVPN ONLINE USERS"
echo ""
echo "ZiVPN has no per-user session table, and its log carries no"
echo "username on connect. The counts below are the honest signals"
echo "the log actually supports (last 15 minutes)."
echo ""
# v3: strict parse of the REAL zivpn log format (verified live on
# Oracle, 2026-12-05). The daemon logs only these events:
#   INFO  client connected    {"addr": "IP:port"}
#   INFO  client disconnected {"addr": "IP:port", "error": "..."}
#   ERROR TCP error           {"addr": "...", "id": "<id>", "reqAddr": "...", "error": "..."}
# There is NO auth-success line and NO username on connect — the
# only username-like field is "id" in TCP error lines, and it is the
# client's self-reported id (NOT verified against users.db; on the
# live server every "id" was "user" while the real username is
# different). So a claimed "successful-user count" is impossible
# from this log (Manus AVP-064, Qwen #5). Report instead:
#  - active connections = distinct client IPs in "client connected"
#    lines (last 15 min) — the reliable activity measure;
#  - identified users = distinct "id" values that match a username
#    in /etc/zivpn/users.db (strict cross-reference; usually 0).
# Never count arbitrary log words as users.
_LOG=$(journalctl -u zivpn --since "15 minutes ago" --no-pager 2>/dev/null)
_CONN_COUNT=$(printf '%s\n' "$_LOG" | grep -F 'client connected' \
    | grep -oE '"addr": "[^"]+"' | sed -E 's/"addr": "//; s/:[0-9]+"$//; s/"$//' \
    | sort -u | grep -c .)
_ID_COUNT=$(printf '%s\n' "$_LOG" | grep -oE '"id": "[^"]+"' \
    | sed 's/"id": "//;s/"$//' | sort -u \
    | while read -r _id; do grep -q "^$_id[[:space:]]" /etc/zivpn/users.db 2>/dev/null && echo "$_id"; done | grep -c .)
echo "Active connections (distinct client IPs, last 15 min): $_CONN_COUNT"
echo "Identified users (log id matched to users.db): $_ID_COUNT"
echo ""
echo "Note: ZiVPN does not log the username on connect, so named"
echo "users cannot be shown — the connection count above is the"
echo "reliable activity measure."
echo ""
echo "Service status: $(systemctl is-active zivpn 2>/dev/null)"
echo ""
pause
exec m-zivpn
