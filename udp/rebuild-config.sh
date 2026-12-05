#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - udp/rebuild-config.sh — rebuild /etc/zivpn/config.json
# from /etc/zivpn/users.db (usernames only — ZiVPN uses the username
# as the password, as in the old script).
DB="/etc/zivpn/users.db"
[[ -f "$DB" ]] || touch "$DB"
USERS=$(awk '{print "\"" $1 "\""}' "$DB" | paste -sd "," -)
cat > /etc/zivpn/config.json <<EOF
{
  "listen": ":5667",
  "cert": "/etc/zivpn/zivpn.crt",
  "key": "/etc/zivpn/zivpn.key",
  "obfs": "zivpn",
  "auth": {
    "mode": "passwords",
    "config": [ $USERS ]
  }
}
EOF
chmod 600 /etc/zivpn/config.json
# Fail loudly if the restart fails: a swallowed restart leaves the new
# config unapplied while the caller reports success (v2.52 leftover).
if ! systemctl restart zivpn; then
    echo "ERROR: ZiVPN failed to restart after config rebuild." >&2
    exit 1
fi
