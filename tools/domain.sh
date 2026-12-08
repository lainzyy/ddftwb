#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# Change the managed main domain with installer locking and recovery.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh "$SCRIPT_DIR/theme.sh"; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
no_menu=0
new_domain=""
while (($#)); do
    case "$1" in
        --no-menu) no_menu=1 ;;
        --*)
            err "Unknown option: $1"
            exit 1
            ;;
        *)
            [[ -z "$new_domain" ]] || {
                err "Only one domain is allowed."
                exit 1
            }
            new_domain="$1"
            ;;
    esac
    shift
done
[[ $EUID -eq 0 ]] || {
    err "Run as root."
    exit 1
}
if [[ -z "$new_domain" ]]; then
    [[ ! -t 1 ]] || clear
    theme_banner "CHANGE MAIN DOMAIN"
    echo "Current domain: $(cat /etc/xray/domain 2>/dev/null || echo N/A)"
    read -rp "Enter the new domain (empty to cancel): " new_domain || exit 1
    [[ -n "$new_domain" ]] || {
        echo "Domain change cancelled."
        exit 0
    }
fi
new_domain=$(normalize_domain "$new_domain")
valid_domain "$new_domain" || {
    err "Invalid domain name."
    exit 1
}
installer_lock || exit 1
gateway_lock || exit 1
installer_begin "nginx haproxy stunnel4 stunnel-ws ws-stunnel xray sing-box hysteria-server hysteria1-server juicity-server" \
    /etc/xray/domain /etc/v2ray/domain /root/domain /root/scdomain \
    /etc/nginx/conf.d /etc/xray/cert.crt /etc/xray/private.key \
    /etc/ssl/certs/vpn.crt /etc/ssl/private/vpn.key \
    /etc/haproxy/haproxy.cfg /etc/haproxy/vpn.pem /etc/haproxy/backend-ca.pem \
    /etc/vpn/tls /etc/vpn/cert-selfsigned || exit 1
save_main_domain "$new_domain" || exit 1
if [[ -f /etc/vpn/anytls.conf ]]; then
    # Reject a collision before ACME changes any external state.
    install_gateway_helper || exit 1
    python3 /etc/autoscriptvpn/tools/gateway.py domains "$new_domain" >/dev/null || exit 1
fi
sed -i -E "s/server_name[[:space:]]+[^;]*;/server_name $new_domain;/g" /etc/nginx/conf.d/xray.conf || exit 1
echo "Preparing certificate deployment for $new_domain..."
bash "$SCRIPT_DIR/tools/cert-renew.sh" "$new_domain" --no-menu || {
    err "Domain change failed. Restoring the previous managed identity and services."
    exit 1
}
ok "Main domain changed successfully: $new_domain"
echo "Existing client files and DNS tunnel delegations keep their saved endpoints."
echo "Update client endpoints and DNS records when moving to the new domain."
if [[ -f /etc/ipsec.conf && -f /etc/ikev2/users.db ]]; then
    warn "IKEv2 uses a separate RSA certificate. Its existing server identity is unchanged; reinstall the addon for the new domain before changing IKEv2 clients."
fi
# Release the transaction and inherited lock before returning to the menu.
installer_finish 0
trap - EXIT HUP INT TERM
exec 9>&-
exec 8>&-
unset AUTOVPN_INSTALL_LOCK_HELD AUTOVPN_GATEWAY_LOCK_HELD
if ((! no_menu)) && [[ -t 0 ]]; then
    read -n 1 -s -r -p "Press any key to continue..." || true
    echo ""
    exec menu
fi
