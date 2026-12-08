#!/bin/bash
# 2026//ddftwb
# Renew the full managed SAN set; automatic and manual installs share a hook.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"
[[ $EUID -eq 0 ]] || {
    err "Run as root."
    exit 1
}
installer_lock || exit 1
gateway_lock || exit 1
domain=""
extra=""
force=0
no_menu=0
while (($#)); do
    case "$1" in
        --force) force=1 ;;
        --no-menu) no_menu=1 ;;
        --extra-domain)
            [[ $# -ge 2 ]] || {
                echo "--extra-domain needs a domain." >&2
                exit 1
            }
            extra="$2"
            shift
            ;;
        --*)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
        *)
            [[ -z "$domain" ]] || {
                echo "Only one main domain is allowed." >&2
                exit 1
            }
            domain="$1"
            ;;
    esac
    shift
done
[[ -n "$domain" ]] || domain="$(cat /etc/xray/domain 2>/dev/null)"
domain=$(normalize_domain "$domain")
valid_domain "$domain" || {
    err "Invalid main domain name."
    exit 1
}
if [[ -n "$extra" ]]; then
    extra=$(normalize_domain "$extra")
    valid_domain "$extra" || {
        err "Invalid additional domain name."
        exit 1
    }
fi
[[ -f ~/.acme.sh/acme.sh ]] || {
    echo "acme.sh is not installed. Run install/xray.sh first." >&2
    exit 1
}
install_gateway_helper || exit 1
names=$(python3 /etc/autoscriptvpn/tools/gateway.py domains "$domain" "$extra") || exit 1
issue_args=(--issue --webroot /var/www/html --keylength ec-256)
missing=0
while IFS= read -r name; do
    issue_args+=(-d "$name")
    openssl x509 -in /etc/xray/cert.crt -noout -checkhost "$name" >/dev/null 2>&1 || missing=1
done <<<"$names"
mkdir -p /var/www/html
if ((force || missing)) || [[ -f /etc/vpn/cert-selfsigned ]] || ! openssl x509 -in /etc/xray/cert.crt -noout -checkend 2592000 >/dev/null 2>&1; then
    issue_args+=(--force)
    ~/.acme.sh/acme.sh --set-default-ca --server letsencrypt >/dev/null 2>&1 || true
    ~/.acme.sh/acme.sh "${issue_args[@]}"
    rc=$?
    ((rc == 0 || rc == 2)) || {
        echo "Certificate issue failed. Check every SAN's DNS and the HTTP-01 challenge on port 80." >&2
        exit 1
    }
else
    echo "Certificate is valid for more than 30 days; refreshing its deployment hook."
fi
install_certificate "$domain" || {
    echo "Certificate deployment failed; check the gateway rollback diagnostic." >&2
    exit 1
}
echo "Certificate deployed for:"
printf '%s\n' "$names"
openssl x509 -in /etc/xray/cert.crt -noout -dates
exec 8>&-
exec 9>&-
unset AUTOVPN_GATEWAY_LOCK_HELD AUTOVPN_INSTALL_LOCK_HELD
if ((! no_menu)) && [[ -t 0 ]]; then
    if command -v pause >/dev/null 2>&1; then pause; else
        read -n 1 -s -r -p "Press any key to continue..."
        echo ""
    fi
    exec menu
fi
