#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - ssh/trialssh.sh — 1-hour trial SSH account.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

clear
theme_banner "TRIAL SSH ACCOUNT"
echo ""

user="trial$(date +%H%M%S)"
pass=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 10)
EXP=$(date -d "1 hour" +%Y-%m-%d)
# Trial accounts expire by the daily cleanup: record them with a
# 1-day expiry and a marker so expire-accounts.sh removes them
# after the trial window (see tools/expire-accounts.sh).
useradd -e "$EXP" -m -s /bin/false "$user" 2>/dev/null \
    || { theme_err "Failed to create the trial user."; exit 1; }
echo "$user:$pass" | chpasswd || { theme_err "Failed to set the password."; exit 1; }
user_record "$user" "ssh" "" "$EXP" "1" "1"

DOMAIN=$(cat /etc/xray/domain 2>/dev/null || get_public_ip)
echo "Username       : $user"
echo "Password       : $pass"
echo "Expires        : $EXP (trial: 1 GB, 1 connection)"
echo "Domain         : $DOMAIN"
echo "SSH WS         : $DOMAIN:2082@$user:$pass"
echo "SSH WSS        : $DOMAIN:2096@$user:$pass"
echo ""
pause
exec m-ssh
