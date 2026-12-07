#!/bin/bash
# 2026//ddftwb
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

# Preserve the current identity until issuance and deployment succeed.
_domain_backup=$(mktemp -d /etc/vpn/.domain-change.XXXXXX) || exit 1
_domain_paths=(/etc/xray/domain /etc/v2ray/domain /root/domain /etc/nginx/conf.d/xray.conf)
for _i in "${!_domain_paths[@]}"; do
    if [[ -f "${_domain_paths[$_i]}" ]] && ! cp -p "${_domain_paths[$_i]}" "$_domain_backup/$_i"; then
        theme_err "Could not back up the current domain settings."
        rm -rf "$_domain_backup"
        exit 1
    fi
done
_domain_finish() {
    local rc="$1" i failed=0
    if (( rc != 0 )); then
        for i in "${!_domain_paths[@]}"; do
            if [[ -f "$_domain_backup/$i" ]]; then
                cp -p "$_domain_backup/$i" "${_domain_paths[$i]}" || failed=1
            else
                rm -f "${_domain_paths[$i]}" || failed=1
            fi
        done
        if (( failed )); then
            theme_err "Domain rollback incomplete; recovery files: $_domain_backup"
            return
        fi
        theme_warn "The previous domain settings were restored."
    fi
    rm -rf "$_domain_backup"
}
trap '_domain_finish $?' EXIT

printf '%s\n' "$new_domain" > /etc/xray/domain || exit 1
printf '%s\n' "$new_domain" > /etc/v2ray/domain 2>/dev/null || true
printf '%s\n' "$new_domain" > /root/domain || exit 1
sed -i "s/server_name [^;]*;/server_name $new_domain;/" /etc/nginx/conf.d/xray.conf || exit 1

echo ""
echo "Preparing domain change to $new_domain."
echo "Re-issuing the certificate (this can take a minute)..."
# v2.52: a failed renewal used to be swallowed (|| true) and the
# script printed success anyway — abort instead, without restarting.
if ! bash "$(dirname "${BASH_SOURCE[0]}")/cert-renew.sh" "$new_domain" --no-menu; then
    theme_err "Certificate renewal failed for $new_domain. Restoring the previous domain settings."
    exit 1
fi
trap - EXIT
rm -rf "$_domain_backup"
echo ""
theme_ok "Domain changed successfully: $new_domain"
pause
exec menu
