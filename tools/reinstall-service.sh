#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - tools/reinstall-service.sh
#  Reinstall ONE service by re-running its install module
#  non-interactively, using the saved config (domain, keys,
#  users). Nothing is wiped: every install module reuses the
#  existing keys, certificates, user databases and config
#  files when they are already in place (v2.47 guards), and
#  prompts are answered from the saved config or skipped.
#
#  Usage: reinstall-service.sh [--yes] UNIT
#    --yes  skip the confirmation prompt (the Manage Services
#           menu asks first, so it calls the helper without it)
#  Exit 0 when the service is ACTIVE after the reinstall,
#  1 when the reinstall or the restart failed,
#  2 when the user cancelled at the confirmation prompt.
# ==========================================================
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done

YES=0
[[ "${1:-}" == "--yes" ]] && { YES=1; shift; }
UNIT="${1:-}"
[[ -n "$UNIT" ]] || { theme_err "Usage: reinstall-service.sh [--yes] UNIT"; exit 1; }

# _module_for UNIT -> install module filename (no path).
# Every unit in the Manage Services list maps to the module
# that installs it. Verified against install/*.sh:
#   - ssh.sh installs the sshd config, Dropbear, the Go WS
#     services, UDP Gateway and UDP Custom.
#   - stunnel.sh installs stunnel4 (raw SSH over TLS).
#   - xray.sh also regenerates the nginx xray.conf site.
#   - nginx.sh only writes the main config + default site.
#   - slowdns2 + dns-router both come from dnsboost.sh.
#   - sing-box is shared by AnyTLS and TUIC; anytls.sh is
#     the binary installer and its rebuild preserves the
#     TUIC inbound (and tuic.sh preserves AnyTLS), so a
#     sing-box reinstall through anytls.sh keeps both.
_module_for() {
    case "$1" in
        ssh|dropbear|dropbear-ws|stunnel-ws|udpgw|udp-custom) echo "ssh.sh" ;;
        stunnel4) echo "stunnel.sh" ;;
        xray) echo "xray.sh" ;;
        haproxy) echo "haproxy.sh" ;;
        nginx) echo "nginx.sh" ;;
        wg-quick@wg0) echo "wg.sh" ;;
        openvpn-server@server) echo "openvpn.sh" ;;
        zivpn) echo "zivpn.sh" ;;
        slowdns) echo "slowdns.sh" ;;
        dns-router|slowdns2) echo "dnsboost.sh" ;;
        slipstream) echo "slipstream.sh" ;;
        hysteria-server) echo "hysteria.sh" ;;
        sing-box) echo "anytls.sh" ;;
        juicity-server) echo "juicity.sh" ;;
        mita) echo "mieru.sh" ;;
        strongswan-starter) echo "ikev2.sh" ;;
        autovpn-webui) echo "webui.sh" ;;
        autovpn-telegram) echo "telegram.sh" ;;
        *) echo "" ;;
    esac
}

MOD="$(_module_for "$UNIT")"
if [[ -z "$MOD" ]]; then
    theme_err "No reinstall path for service '$UNIT' — nothing was changed."
    exit 1
fi

# Locate the module. The installed copy (/etc/autoscriptvpn)
# is kept fresh by Tools > Update; the repo clone is the
# fallback. The module itself resolves its data files through
# REPO_DIR (/root/AutoVPN-Pro) when the clone is present.
MODULE=""
for _m in "/etc/autoscriptvpn/install/$MOD" "/root/AutoVPN-Pro/install/$MOD" "./install/$MOD"; do
    [[ -f "$_m" ]] && { MODULE="$_m"; break; }
done
if [[ -z "$MODULE" ]]; then
    theme_err "Install module $MOD not found — run Tools > Update first, or re-clone AutoVPN-Pro to /root/AutoVPN-Pro."
    exit 1
fi

_WAS_ACTIVE=0
systemctl is-active --quiet "$UNIT" 2>/dev/null && _WAS_ACTIVE=1

if (( YES == 0 )); then
    echo ""
    theme_warn "Reinstall $UNIT (install/$MOD)?"
    theme_warn "Users, keys and config are kept — the module reuses what is already installed."
    theme_warn "The service will be briefly interrupted."
    read -rp "Type y to confirm: " confirm
    if [[ "$confirm" != "y" && "$confirm" != "Y" ]]; then
        echo "Cancelled."
        exit 2
    fi
fi

echo ""
echo "Reinstalling $UNIT (install/$MOD) ..."
# Run non-interactively (stdin /dev/null) so no prompt can
# hang the menu. Exception: anytls.sh asks for the AnyTLS
# domain — feed it the SAVED domain from /etc/vpn/anytls.conf
# (a reinstall must not silently switch a custom subdomain
# back to the anytls.<domain> default); with no saved value
# an empty line keeps the default.
if [[ "$MOD" == "anytls.sh" ]]; then
    _ANYTLS_DOMAIN="$(grep -oP '^ANYTLS_DOMAIN=\K.*' /etc/vpn/anytls.conf 2>/dev/null || true)"
    printf '%s\n' "$_ANYTLS_DOMAIN" | bash "$MODULE"
    _RC=$?
else
    bash "$MODULE" < /dev/null
    _RC=$?
fi

if (( _RC != 0 )); then
    theme_err "Reinstall of $UNIT failed (install/$MOD exited $_RC)."
    # Do not leave a working service dark: if it was active
    # before and is down now, try to bring it back up.
    if (( _WAS_ACTIVE == 1 )) && ! systemctl is-active --quiet "$UNIT" 2>/dev/null; then
        echo "Trying to start $UNIT again ..."
        systemctl start "$UNIT" 2>/dev/null || true
        [[ "$UNIT" == "mita" ]] && mita start 2>/dev/null || true
    fi
    if systemctl is-active --quiet "$UNIT" 2>/dev/null; then
        theme_warn "$UNIT is ACTIVE again, but the reinstall did not complete — check the output above."
    else
        theme_err "$UNIT is OFFLINE after the failed reinstall."
    fi
    exit 1
fi

# The module may leave an already-active service running the
# old binaries (v3 enable_service no longer restarts a running
# service), so restart explicitly — a reinstall must load the
# fresh install.
systemctl daemon-reload 2>/dev/null || true
systemctl restart "$UNIT" 2>/dev/null || true
[[ "$UNIT" == "mita" ]] && mita start 2>/dev/null || true

if systemctl is-active --quiet "$UNIT" 2>/dev/null; then
    theme_ok "$UNIT reinstalled and ONLINE."
    exit 0
else
    theme_err "$UNIT reinstalled but is OFFLINE — check 'systemctl status $UNIT'."
    exit 1
fi
