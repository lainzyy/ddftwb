#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# Checked script deployment and managed-file recovery. Account DBs, external
# package transactions, ACME state and live firewall changes are not rolled back.
set -u
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh "$SELF_DIR/../theme.sh"; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
[[ $EUID -eq 0 ]] || {
    echo "Run as root." >&2
    exit 1
}
[[ -d /etc/autoscriptvpn ]] || {
    echo "AutoVPN-Pro is not installed." >&2
    exit 1
}
# Bootstrap the same inherited lock on versions predating transaction.sh.
# Keep this descriptor across the re-exec into the downloaded updater.
LOCK_FILE="${AUTOVPN_INSTALL_LOCK_FILE:-/run/lock/autovpn-install.lock}"
if [[ "${AUTOVPN_INSTALL_LOCK_HELD:-0}" != 1 || ! -e /proc/$$/fd/9 || ! "$LOCK_FILE" -ef /proc/$$/fd/9 ]]; then
    command -v flock >/dev/null 2>&1 || {
        echo "flock (util-linux) is required." >&2
        exit 1
    }
    mkdir -p "$(dirname "$LOCK_FILE")" || exit 1
    exec 9>"$LOCK_FILE" || exit 1
    flock -n 9 || {
        echo "Another install, update or uninstall is running." >&2
        exit 1
    }
    export AUTOVPN_INSTALL_LOCK_HELD=1
fi
REPO="https://github.com/PacketBreaker/AutoVPN-Pro.git"
STAGE="${AUTOVPN_UPDATE_STAGE:-}"
if [[ -z "$STAGE" ]]; then
    STAGE=$(mktemp -d) || exit 1
    trap 'rm -rf -- "$STAGE"' EXIT
    if ! git clone --depth 1 "$REPO" "$STAGE/source"; then
        echo "Could not download the update; installed files were not changed." >&2
        exit 1
    fi
    [[ -s "$STAGE/source/tools/update.sh" ]] || exit 1
    export AUTOVPN_UPDATE_STAGE="$STAGE"
    # The downloaded script stays outside the live tree for its entire run.
    exec bash "$STAGE/source/tools/update.sh"
    exit 1
fi
[[ -d "$STAGE/source" && "$SELF_DIR/update.sh" -ef "$STAGE/source/tools/update.sh" ]] ||
    {
        echo "Invalid updater staging directory." >&2
        exit 1
    }
trap 'rm -rf -- "$STAGE"' EXIT
TMP="$STAGE/source"
SCRIPT_DIR="$TMP"
source "$TMP/install/common.sh" || exit 1
CUR=$(cat /etc/autoscriptvpn/VERSION 2>/dev/null || echo unknown)
NEW=$(cat "$TMP/VERSION") || exit 1
[[ -n "$NEW" ]] || {
    err "Downloaded VERSION is empty."
    exit 1
}
[[ ! -t 1 ]] || clear
theme_banner "UPDATE AUTOVPN-PRO"
echo "Current version: $CUR | Downloaded version: $NEW"
echo "The current branch is applied even when the version number is unchanged."
if ! read -rp "Apply this update? Type YES to confirm: " confirm || [[ "$confirm" != YES ]]; then
    echo "Update cancelled."
    exit 0
fi

# Snapshot only managed paths; never restore account DBs from stale copies.
# Keep the private path and service manifests for manual disaster recovery.
UNITS="xray nginx haproxy dropbear dropbear-ws stunnel-ws ws-dropbear ws-stunnel stunnel4 udp-custom udpgw wg-quick@wg0 openvpn-server@server zivpn slowdns slowdns2 slowdns-xray dns-router slipstream autovpn-webui autovpn-telegram hysteria-server hysteria1-server sing-box juicity-server mita mita-start strongswan-starter"
PATHS=(/etc/autoscriptvpn
    /usr/local/bin/dropbearws /usr/local/bin/stunnelws
    /usr/local/bin/ws-dropbear.py /usr/local/bin/ws-stunnel.py
    /usr/local/bin/dns-router.py /usr/local/sbin/autovpn-udp-gate
    /etc/systemd/system/dropbear-ws.service /etc/systemd/system/stunnel-ws.service
    /etc/systemd/system/ws-dropbear.service /etc/systemd/system/ws-stunnel.service
    /etc/systemd/system/udp-custom.service /etc/stunnel/stunnel.conf
    /etc/systemd/system/mita-start.service /etc/systemd/system/mita.service.d/autovpn-start.conf
    /usr/local/sbin/autovpn-mieru-start
    /etc/haproxy/haproxy.cfg /etc/haproxy/vpn.pem /etc/haproxy/backend-ca.pem
    /etc/nginx/conf.d /etc/xray/config.json /etc/xray/domain
    /etc/xray/cert.crt /etc/xray/private.key
    /etc/ssl/certs/vpn.crt /etc/ssl/private/vpn.key
    /etc/sing-box/cert.crt /etc/sing-box/private.key
    /etc/ssl/private/stunnel.pem
    /etc/hysteria/cert.crt /etc/hysteria/private.key
    /etc/juicity/cert.crt /etc/juicity/private.key
    /usr/bin/menu /usr/local/bin/vpn)
for m in m-ssh m-vmess m-vless m-trojan m-ssws m-wg m-zivpn m-openvpn m-hysteria m-hysteria1 m-anytls m-juicity m-mieru m-tuic m-ikev2 m-dnsboost m-dnstt m-reality m-slipstream tools-menu; do
    PATHS+=("/usr/bin/$m")
done
for t in backup.sh speedtest.sh domain.sh running.sh list-users.sh online.sh; do PATHS+=("/usr/bin/$t"); done
# installer_begin records its private snapshot under this root; exported
# so install/common.sh reads the same value when invoked from here.
export AUTOVPN_INSTALL_BACKUP_ROOT=/root/autovpn-update-backups
installer_begin "$UNITS" "${PATHS[@]}" || exit 1
_INSTALL_KEEP_BACKUP=1
_INSTALL_CLEANUP_PATHS+=("$STAGE")
BACKUP="$_INSTALL_BACKUP"
echo "Private recovery snapshot: $BACKUP (paths and services manifests)"
deploy_script_tree "$TMP" --defer-version || exit 1
install_menu_links || exit 1

# Build both transports before replacing either binary.
if [[ -f /usr/local/bin/stunnelws || -f /usr/local/bin/dropbearws ]]; then
    _ws_stage=$(mktemp -d /usr/local/bin/.autovpn-ws.XXXXXX) || exit 1
    _INSTALL_CLEANUP_PATHS+=("$_ws_stage")
    if ! ensure_go || ! (cd "$TMP/internal/go" && CGO_ENABLED=0 go build -buildvcs=false -o "$_ws_stage/dropbearws" ./dropbear-ws &&
        CGO_ENABLED=0 go build -buildvcs=false -o "$_ws_stage/stunnelws" ./stunnel-ws); then
        err "SSH transport build failed; restoring the previous install."
        exit 1
    fi
    for _binary in dropbearws stunnelws; do
        install_binary "$_ws_stage/$_binary" "/usr/local/bin/$_binary" || exit 1
        install -m 644 "$TMP/internal/go/$_binary.service" /etc/systemd/system/ || exit 1
    done
fi
for _python in ws-dropbear.py ws-stunnel.py; do
    if [[ -f /usr/local/bin/$_python ]]; then
        install_binary "$TMP/sshws/$_python" "/usr/local/bin/$_python" || exit 1
        install -m 644 "$TMP/sshws/${_python%.py}.service" /etc/systemd/system/ || exit 1
    fi
done
if [[ -f /etc/systemd/system/udp-custom.service ]]; then
    install_binary "$TMP/tools/udp-gate.sh" /usr/local/sbin/autovpn-udp-gate || exit 1
    install -m 644 "$TMP/sshws/udp-custom.service" /etc/systemd/system/ || exit 1
fi
if [[ -f /etc/stunnel/stunnel.conf ]]; then
    sed -i -E 's/^[[:space:]]*sslVersion[[:space:]]*=[[:space:]]*TLSv1\.2[[:space:]]*$/sslVersionMin = TLSv1.2/' /etc/stunnel/stunnel.conf || exit 1
fi
if [[ -f /usr/local/bin/dns-router.py ]]; then
    install_binary "$TMP/dnsboost/dns-router.py" /usr/local/bin/dns-router.py || exit 1
fi
if command -v mita >/dev/null 2>&1; then install_mieru_start "$TMP" || exit 1; fi
systemctl daemon-reload || exit 1
open_firewall_ports
configure_udp_gate "$@" || {
    err "UDP gate migration failed."
    exit 1
}
if command -v haproxy >/dev/null 2>&1 && [[ -f /etc/nginx/conf.d/xray.conf ]]; then
    bash "$TMP/tools/haproxy.sh" regen-config || {
        err "Gateway migration failed."
        exit 1
    }
fi
_domain=$(cat /etc/xray/domain 2>/dev/null || true)
if [[ -n "$_domain" && -f "$HOME/.acme.sh/${_domain}_ecc/fullchain.cer" ]]; then
    install_certificate "$_domain" || {
        err "Certificate hook migration failed."
        exit 1
    }
fi
if [[ -f /etc/xray/config.json ]]; then chmod 600 /etc/xray/config.json || exit 1; fi

# Preserve the operator's service choices: only restart services that were
# running when the update began. Alternate WS implementations stay stopped.
RESTARTED=()
for i in "${!_INSTALL_UNITS[@]}"; do
    [[ "${_INSTALL_ACTIVE[$i]}" == 1 ]] || continue
    svc="${_INSTALL_UNITS[$i]}"
    [[ "$svc" != mita-start ]] || continue
    systemctl restart "$svc" || {
        err "Restart failed: $svc"
        exit 1
    }
    RESTARTED+=("$svc")
done
for svc in "${RESTARTED[@]}"; do
    proto=tcp
    port=""
    case "$svc" in
        xray) port=14016 ;;
        nginx)
            port=80
            if [[ -f /etc/nginx/conf.d/xray.conf ]]; then
                port=443
                grep -q '127.0.0.1:10080' /etc/nginx/conf.d/xray.conf && port=10443
            fi
            ;;
        haproxy) port=443 ;;
        dropbear) port=109 ;; dropbear-ws | ws-dropbear) port=2082 ;;
        stunnel-ws | ws-stunnel) port=2096 ;; stunnel4) port=10444 ;;
        udpgw) port=7300 ;;
        wg-quick@wg0)
            proto=udp
            port=51820
            ;;
        openvpn-server@server)
            proto=udp
            port=1194
            ;;
        zivpn)
            proto=udp
            port=5667
            ;;
        udp-custom)
            proto=udp
            port=36712
            ;;
        hysteria-server)
            proto=udp
            port=443
            ;;
        hysteria1-server)
            proto=udp
            port=2005
            ;;
        juicity-server)
            proto=udp
            port=8443
            ;;
        slowdns)
            proto=udp
            port=5300
            [[ ! -f /etc/vpn/dnsboost.conf ]] || port=5302
            ;;
        slowdns2)
            proto=udp
            port=5301
            ;;
        dns-router)
            proto=udp
            port=5300
            ;;
        slipstream)
            proto=udp
            port=5303
            ;;
        slowdns-xray)
            proto=udp
            port=5304
            ;;
        mita) port=9443 ;;
        strongswan-starter)
            proto=udp
            port=500
            ;;
    esac
    systemctl is-active --quiet "$svc" || {
        err "Service stopped after update: $svc"
        exit 1
    }
    [[ -z "$port" ]] || verify_listener "$proto" "" "$port" || exit 1
    if [[ "$svc" == sing-box ]]; then
        [[ ! -f /etc/vpn/anytls.conf ]] || verify_listener tcp 127.0.0.1 14443 || exit 1
        [[ ! -f /etc/sing-box/tuic-users.db ]] || verify_listener udp "" 9443 || exit 1
    fi
done
# Install missing optional protocols explicitly from their setup/menu action.
# Updating running services must not silently provision new protocols or reset
# a deliberately incomplete/disabled installation.
install -m 644 "$TMP/VERSION" /etc/autoscriptvpn/.VERSION.new &&
    mv -f /etc/autoscriptvpn/.VERSION.new /etc/autoscriptvpn/VERSION || exit 1
ok "Updated $CUR -> $NEW. Managed services passed startup checks."
echo "Private recovery snapshot: $BACKUP"
echo "Account DBs were retained. The source checkout was left unchanged."
