#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - tools/backup.sh — backup & restore.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done

clear
theme_banner "BACKUP & RESTORE"
theme_item "1" "Backup Data"
theme_item "2" "Restore Data"
theme_item "x" "Back to menu"
theme_footer
read -rp "Select option: " opt

backup_folder="/root/backup-autovpn-pro"
mkdir -p "$backup_folder"

case $opt in
1)
  echo ""
  echo "Creating backup..."
  rm -rf "$backup_folder"; mkdir -p "$backup_folder"
  cp -r /etc/xray "$backup_folder/" 2>/dev/null || true
  cp -r /etc/vpn "$backup_folder/" 2>/dev/null || true
  cp -r /etc/wireguard "$backup_folder/" 2>/dev/null || true
  cp -r /etc/zivpn "$backup_folder/" 2>/dev/null || true
  cp -r /etc/openvpn "$backup_folder/" 2>/dev/null || true
  cp -r /etc/nginx/conf.d "$backup_folder/nginx-conf.d" 2>/dev/null || true
  cd /root || exit 1
  rm -f backup-autovpn-pro.zip
  zip -r backup-autovpn-pro.zip backup-autovpn-pro >/dev/null 2>&1 \
      || tar -czf backup-autovpn-pro.tar.gz backup-autovpn-pro
  echo ""
  theme_ok "Backup completed!"
  ls -lh /root/backup-autovpn-pro.* 2>/dev/null
  echo "Keep this file to restore later."
  ;;
2)
  read -rp "Enter the path of the backup file (.zip or .tar.gz): " path
  if [[ -f "$path" ]]; then
    echo ""
    echo "Restoring data..."
    case "$path" in
      *.zip) unzip -o "$path" -d /root >/dev/null 2>&1 ;;
      *.tar.gz) tar -xzf "$path" -C /root >/dev/null 2>&1 ;;
      *) echo "Unknown backup format."; exit 1 ;;
    esac
    cp -rf /root/backup-autovpn-pro/xray/* /etc/xray/ 2>/dev/null || true
    cp -rf /root/backup-autovpn-pro/vpn/* /etc/vpn/ 2>/dev/null || true
    cp -rf /root/backup-autovpn-pro/wireguard/* /etc/wireguard/ 2>/dev/null || true
    cp -rf /root/backup-autovpn-pro/zivpn/* /etc/zivpn/ 2>/dev/null || true
    cp -rf /root/backup-autovpn-pro/openvpn/* /etc/openvpn/ 2>/dev/null || true
    cp -rf /root/backup-autovpn-pro/nginx-conf.d/* /etc/nginx/conf.d/ 2>/dev/null || true
    systemctl restart xray nginx 2>/dev/null || true
    echo ""
    theme_ok "Restore completed!"
  else
    theme_err "Backup file not found!"
  fi
  ;;
x) exec menu ;;
*) echo "Invalid option!"; sleep 1; exec bash "$0" ;;
esac
echo ""
pause
exec menu
