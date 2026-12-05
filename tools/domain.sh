#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - tools/domain.sh — change the Xray domain.
# Changing the domain also re-issues the certificate, because
# the certificate is bound to the domain name.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done

clear
theme_banner "CHANGE XRAY DOMAIN"
echo ""
echo "Current domain: $(cat /etc/xray/domain 2>/dev/null || echo N/A)"
echo ""
read -rp "Enter the new domain: " new_domain
if [[ -z "$new_domain" ]]; then
    theme_err "Domain must not be empty!"
    exit 1
fi
new_domain=$(printf '%s' "$new_domain" | tr -d '[:space:]')
# v2.52: validate before writing anything — a domain containing "/"
# used to break the sed below, and the panel's regex is the standard.
if ! printf '%s' "$new_domain" | grep -qE '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$'; then
    theme_err "Invalid domain name: $new_domain"
    exit 1
fi

printf '%s\n' "$new_domain" > /etc/xray/domain
printf '%s\n' "$new_domain" > /etc/v2ray/domain 2>/dev/null || true
printf '%s\n' "$new_domain" > /root/domain
sed -i "s/server_name [^;]*;/server_name $new_domain;/" /etc/nginx/conf.d/xray.conf 2>/dev/null || true

echo ""
echo "Domain changed to $new_domain."
echo "Re-issuing the certificate (this can take a minute)..."
# v2.52: a failed renewal used to be swallowed (|| true) and the
# script printed success anyway — abort instead, without restarting.
if ! bash /etc/autoscriptvpn/tools/cert-renew.sh "$new_domain" 2>/dev/null \
    && ! bash "$(dirname "${BASH_SOURCE[0]}")/cert-renew.sh" "$new_domain" 2>/dev/null; then
    theme_err "Certificate renewal failed for $new_domain — the domain files were updated, but the old certificate is still in place. Fix the certificate (Tools > Renew Certificate) and try again."
    exit 1
fi
systemctl restart xray nginx 2>/dev/null || true
echo ""
theme_ok "Domain changed successfully: $new_domain"
pause
exec menu
