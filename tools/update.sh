#!/bin/bash
# 2026//ddftwb
# AutoVPN-Pro - tools/update.sh — one-command update.
# Pulls the latest AutoVPN-Pro from GitHub and replaces the
# installed scripts and managed transports. Existing account records
# are retained; managed gateway listeners and certificate hooks may
# be migrated after validation. A backup of the current
# install is kept under /root/autovpn-backup-<date> so a bad
# update can be rolled back by copying it back.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

REPO="https://github.com/PacketBreaker/AutoVPN-Pro.git"
TMP="/tmp/autovpn-update"
BACKUP="/root/autovpn-backup-$(date +%Y%m%d-%H%M%S)"

[[ $EUID -eq 0 ]] || { theme_err "Run as root."; exit 1; }
[[ -d /etc/autoscriptvpn ]] || { theme_err "AutoVPN-Pro is not installed (/etc/autoscriptvpn missing)."; exit 1; }

clear
theme_banner "UPDATE AUTOVPN-PRO"
echo ""
CUR=$(cat /etc/autoscriptvpn/VERSION 2>/dev/null || echo "unknown")
echo "  Current version : $CUR"
echo ""

# Fetch the latest code (fresh clone — robust even if the local
# checkout was edited or is not a git repo at all).
rm -rf "$TMP"
if ! git clone --depth 1 "$REPO" "$TMP" 2>/dev/null; then
    theme_err "Could not download the latest version. Check the network and try again."
    exit 1
fi
NEW=$(cat "$TMP/VERSION" 2>/dev/null || echo "unknown")
echo "  Latest version  : $NEW"
echo ""
# Run the NEW update script, not the old one. The copy step below
# overwrites /etc/autoscriptvpn/tools/update.sh while it is running,
# and bash then reads the new file mid-run — a partial update where
# new directories (e.g. slipstream/ in v2.37) are never copied,
# because the copy section already ran under the old script. Re-exec
# from a copy outside the clone dir so the whole update runs under
# the new script. (The re-execed script re-clones and finds $0
# identical to the clone, so it does not loop.)
if ! cmp -s "$0" "$TMP/tools/update.sh" 2>/dev/null; then
    cp -f "$TMP/tools/update.sh" /tmp/autovpn-update-new.sh
    exec bash /tmp/autovpn-update-new.sh
fi
if [[ "$CUR" == "$NEW" && "$CUR" != "unknown" ]]; then
    echo "You are already on the latest version ($CUR)."
    rm -rf "$TMP"
    # v2.52: on a non-interactive session there is no menu to return
    # to — just exit instead of exec-looping tools-menu on closed stdin.
    if [[ -t 0 ]]; then pause; exec tools-menu; else exit 0; fi
fi
# v2.52: on EOF (non-interactive SSH) the read fails — exit instead
# of falling through to pause + exec tools-menu, which re-execs
# forever on a closed stdin.
if ! read -rp "Update $CUR -> $NEW ? Type YES to confirm: " confirm; then
    echo "Cancelled (no input)."
    rm -rf "$TMP"
    exit 1
fi
[[ "$confirm" == "YES" ]] || { echo "Cancelled."; rm -rf "$TMP"; if [[ -t 0 ]]; then pause; exec tools-menu; else exit 0; fi; }

# Back up the current install before touching it.
echo ""
echo "Backing up the current install to $BACKUP ..."
cp -a /etc/autoscriptvpn "$BACKUP" 2>/dev/null \
    || { theme_err "Backup failed — update aborted, nothing changed."; rm -rf "$TMP"; exit 1; }
# v2.48: also back up the user data (users, Xray config/certs,
# accounts) — the old backup held scripts only, so a bad update
# that touched data had no rollback.
cp -a /etc/vpn "$BACKUP/vpn" 2>/dev/null || true
cp -a /etc/xray "$BACKUP/xray" 2>/dev/null || true
cp -a /root/accounts "$BACKUP/accounts" 2>/dev/null || true
# v2.52: also back up the service configs a bad update could touch —
# the old backup held scripts + 3 dirs only, so WireGuard peers, the
# OpenVPN PKI, ZiVPN users and the nginx/haproxy/Hysteria/sing-box/
# Mieru/IKEv2 configs had no rollback.
for _d in wireguard openvpn zivpn hysteria hysteria1 sing-box mieru ikev2 haproxy; do
    cp -a "/etc/$_d" "$BACKUP/$_d" 2>/dev/null || true
done
cp -a /etc/nginx/conf.d "$BACKUP/nginx-conf.d" 2>/dev/null || true
for _unit in dropbear-ws stunnel-ws udp-custom; do
    [[ ! -f /etc/systemd/system/$_unit.service ]] || cp -p "/etc/systemd/system/$_unit.service" "$BACKUP/$_unit.service" || exit 1
done

# Replace the installed scripts (same set setup.sh installs).
# User data is NOT in /etc/autoscriptvpn, so it is untouched.
# NOTE: cp -rf SRC/* DEST/ fails silently when DEST does not exist
# yet (multiple sources cannot be copied into a missing directory),
# so create every target directory first — a server updated from
# an older version has no hysteria/ or anytls/ directory at all,
# and without this the new scripts (incl. rebuild-config.sh) never
# arrive, leaving Hysteria2/AnyTLS with no config and OFFLINE.
mkdir -p /etc/autoscriptvpn/ssh /etc/autoscriptvpn/xray \
         /etc/autoscriptvpn/wg /etc/autoscriptvpn/udp \
         /etc/autoscriptvpn/openvpn \
         /etc/autoscriptvpn/hysteria /etc/autoscriptvpn/hysteria1 /etc/autoscriptvpn/anytls \
         /etc/autoscriptvpn/juicity /etc/autoscriptvpn/mieru \
         /etc/autoscriptvpn/tuic /etc/autoscriptvpn/ikev2 \
         /etc/autoscriptvpn/dnsboost /etc/autoscriptvpn/reality \
         /etc/autoscriptvpn/slipstream \
         /etc/autoscriptvpn/tools /etc/autoscriptvpn/webui
cp -f "$TMP/theme.sh" /etc/autoscriptvpn/theme.sh
cp -f "$TMP/lib.sh"   /etc/autoscriptvpn/lib.sh
cp -f "$TMP/menu.sh"  /etc/autoscriptvpn/menu.sh
cp -f "$TMP/uninstall.sh" /etc/autoscriptvpn/uninstall.sh
cp -f "$TMP/VERSION"  /etc/autoscriptvpn/VERSION 2>/dev/null || true
cp -rf "$TMP/ssh/"*  /etc/autoscriptvpn/ssh/ 2>/dev/null || true
cp -rf "$TMP/xray/"* /etc/autoscriptvpn/xray/ 2>/dev/null || true
cp -rf "$TMP/wg/"*   /etc/autoscriptvpn/wg/ 2>/dev/null || true
cp -rf "$TMP/udp/"*  /etc/autoscriptvpn/udp/ 2>/dev/null || true
cp -rf "$TMP/openvpn/"* /etc/autoscriptvpn/openvpn/ 2>/dev/null || true
cp -rf "$TMP/hysteria/"* /etc/autoscriptvpn/hysteria/ 2>/dev/null || true
cp -rf "$TMP/hysteria1/"* /etc/autoscriptvpn/hysteria1/ 2>/dev/null || true
cp -rf "$TMP/anytls/"* /etc/autoscriptvpn/anytls/ 2>/dev/null || true
cp -rf "$TMP/juicity/"* /etc/autoscriptvpn/juicity/ 2>/dev/null || true
cp -rf "$TMP/mieru/"* /etc/autoscriptvpn/mieru/ 2>/dev/null || true
cp -rf "$TMP/tuic/"* /etc/autoscriptvpn/tuic/ 2>/dev/null || true
cp -rf "$TMP/ikev2/"* /etc/autoscriptvpn/ikev2/ 2>/dev/null || true
cp -rf "$TMP/dnsboost/"* /etc/autoscriptvpn/dnsboost/ 2>/dev/null || true
cp -rf "$TMP/reality/"* /etc/autoscriptvpn/reality/ 2>/dev/null || true
cp -rf "$TMP/slipstream/"* /etc/autoscriptvpn/slipstream/ 2>/dev/null || true
cp -rf "$TMP/tools/"* /etc/autoscriptvpn/tools/ 2>/dev/null || true
if [[ -d "$TMP/webui" ]]; then
    cp -rf "$TMP/webui/"* /etc/autoscriptvpn/webui/ 2>/dev/null || true
fi
if [[ -d "$TMP/install" ]]; then
    mkdir -p /etc/autoscriptvpn/install
    cp -rf "$TMP/install/"* /etc/autoscriptvpn/install/ 2>/dev/null || true
fi

# v2.52: verify the copy actually landed — a truncated clone used to
# leave stale scripts while VERSION read new. Abort on failure; the
# backup above is the rollback.
for _key in theme.sh lib.sh menu.sh uninstall.sh VERSION tools/update.sh; do
    if [[ ! -s "/etc/autoscriptvpn/$_key" ]]; then
        theme_err "Update failed: /etc/autoscriptvpn/$_key is missing or empty after copying. The old install is backed up at $BACKUP — restore it and try again."
        rm -rf "$TMP"
        exit 1
    fi
done

# Repo checkouts lose the exec bit — restore it (same list as setup.sh).
chmod 755 /etc/autoscriptvpn/ssh/*.sh /etc/autoscriptvpn/xray/*.sh \
          /etc/autoscriptvpn/wg/*.sh /etc/autoscriptvpn/udp/*.sh \
          /etc/autoscriptvpn/openvpn/*.sh \
          /etc/autoscriptvpn/hysteria/*.sh /etc/autoscriptvpn/hysteria1/*.sh /etc/autoscriptvpn/anytls/*.sh \
          /etc/autoscriptvpn/juicity/*.sh /etc/autoscriptvpn/mieru/*.sh \
          /etc/autoscriptvpn/tuic/*.sh /etc/autoscriptvpn/ikev2/*.sh \
          /etc/autoscriptvpn/dnsboost/*.sh /etc/autoscriptvpn/reality/*.sh /etc/autoscriptvpn/slipstream/*.sh /etc/autoscriptvpn/tools/*.sh /etc/autoscriptvpn/uninstall.sh \
          /etc/autoscriptvpn/ssh/m-ssh /etc/autoscriptvpn/xray/m-vmess \
          /etc/autoscriptvpn/xray/m-vless /etc/autoscriptvpn/xray/m-trojan \
          /etc/autoscriptvpn/xray/m-ssws /etc/autoscriptvpn/wg/m-wg \
          /etc/autoscriptvpn/udp/m-zivpn /etc/autoscriptvpn/openvpn/m-openvpn /etc/autoscriptvpn/hysteria/m-hysteria /etc/autoscriptvpn/hysteria1/m-hysteria1 \
          /etc/autoscriptvpn/anytls/m-anytls /etc/autoscriptvpn/juicity/m-juicity \
          /etc/autoscriptvpn/mieru/m-mieru /etc/autoscriptvpn/tuic/m-tuic \
          /etc/autoscriptvpn/ikev2/m-ikev2 /etc/autoscriptvpn/dnsboost/m-dnsboost \
          /etc/autoscriptvpn/reality/m-reality /etc/autoscriptvpn/slipstream/m-slipstream \
          /etc/autoscriptvpn/tools/tools-menu \
          2>/dev/null || true
chmod 644 /etc/autoscriptvpn/theme.sh /etc/autoscriptvpn/lib.sh
chmod 755 /etc/autoscriptvpn/menu.sh /etc/autoscriptvpn/install/*.sh 2>/dev/null || true
ln -sf /etc/autoscriptvpn/menu.sh /usr/bin/menu
ln -sf /etc/autoscriptvpn/menu.sh /usr/local/bin/vpn
for m in m-ssh m-vmess m-vless m-trojan m-ssws m-wg m-zivpn m-openvpn m-hysteria m-hysteria1 m-anytls m-juicity m-mieru m-tuic m-ikev2 m-dnsboost m-reality m-slipstream tools-menu; do
    src=""
    for d in ssh xray wg udp openvpn hysteria hysteria1 anytls juicity mieru tuic ikev2 dnsboost reality slipstream tools; do
        [[ -f "/etc/autoscriptvpn/$d/$m" ]] && src="/etc/autoscriptvpn/$d/$m"
    done
    [[ -n "$src" ]] && ln -sf "$src" "/usr/bin/$m" 2>/dev/null || true
done

# Refresh the repo checkout too, so a later manual re-install uses
# the new code as well.
if [[ -d /root/AutoVPN-Pro/.git ]]; then
    # v2.48: warn LOUDLY on failure instead of `|| true` — a silently
    # stale checkout made the next manual re-install use old code.
    if ! git -C /root/AutoVPN-Pro fetch --depth 1 origin main 2>/dev/null \
        || ! git -C /root/AutoVPN-Pro reset --hard origin/main 2>/dev/null; then
        theme_warn "WARNING: the repo checkout at /root/AutoVPN-Pro could NOT be refreshed to the latest version — a later manual re-install would use STALE code. Check the network / git state and re-run the update."
    fi
fi


# Refresh the transport executables before removing the downloaded source.
# Merely replacing menu scripts would leave the old plaintext 2096 running.
source /etc/autoscriptvpn/install/common.sh
if [[ -f /usr/local/bin/stunnelws || -f /usr/local/bin/dropbearws ]]; then
    _ws_stage=$(mktemp -d /usr/local/bin/.autovpn-ws.XXXXXX) || exit 1
    if ! ensure_go \
        || ! (cd "$TMP/internal/go" && CGO_ENABLED=0 go build -buildvcs=false -o "$_ws_stage/dropbearws" ./dropbear-ws \
            && CGO_ENABLED=0 go build -buildvcs=false -o "$_ws_stage/stunnelws" ./stunnel-ws); then
        theme_err "SSH transport build failed; existing executables were retained. Backup: $BACKUP"
        rm -rf "$_ws_stage"
        exit 1
    fi
    for _binary in dropbearws stunnelws; do
        [[ -f /usr/local/bin/$_binary ]] && cp -p "/usr/local/bin/$_binary" "$BACKUP/$_binary"
        install -m 755 "$_ws_stage/$_binary" "/usr/local/bin/.$_binary.new" \
            && mv -f "/usr/local/bin/.$_binary.new" "/usr/local/bin/$_binary" || exit 1
    done
    cp "$TMP/internal/go/dropbear-ws.service" "$TMP/internal/go/stunnel-ws.service" /etc/systemd/system/ || exit 1
    rm -rf "$_ws_stage"
fi
for _python in ws-dropbear.py ws-stunnel.py; do
    [[ -f /usr/local/bin/$_python ]] && install -m 755 "$TMP/sshws/$_python" "/usr/local/bin/$_python"
done
if [[ -f /etc/systemd/system/udp-custom.service ]]; then
    install -m 755 "$TMP/tools/udp-gate.sh" /usr/local/sbin/autovpn-udp-gate || exit 1
    install -m 644 "$TMP/sshws/udp-custom.service" /etc/systemd/system/udp-custom.service || exit 1
fi
if [[ -f /etc/stunnel/stunnel.conf ]]; then
    cp -p /etc/stunnel/stunnel.conf "$BACKUP/stunnel.conf"
    sed -i -E 's/^[[:space:]]*sslVersion[[:space:]]*=[[:space:]]*TLSv1\.2[[:space:]]*$/sslVersionMin = TLSv1.2/' /etc/stunnel/stunnel.conf
fi
systemctl daemon-reload || exit 1
open_firewall_ports
configure_udp_gate || { theme_err "UDP gate update failed."; exit 1; }
if command -v haproxy >/dev/null 2>&1 && [[ -f /etc/nginx/conf.d/xray.conf ]]; then
    bash /etc/autoscriptvpn/tools/haproxy.sh regen || { theme_err "Gate migration failed; the previous gate was restored."; exit 1; }
fi
# Register the common deployment hook without forcing a new ACME order.
_domain=$(cat /etc/xray/domain 2>/dev/null)
if [[ -n "$_domain" && -f "$HOME/.acme.sh/${_domain}_ecc/fullchain.cer" ]]; then
    install_certificate "$_domain" || { theme_err "Certificate hook migration failed."; exit 1; }
fi
rm -rf "$TMP"

# Install any services that exist in the new version but not on this
# server yet. A fresh install gets them all; an update only replaces
# scripts, so a server updated from an older version would otherwise
# miss them entirely. Each installer is idempotent (it stops the
# service, reinstalls it, and restarts it).
if [[ ! -x /usr/local/bin/hysteria ]]; then
    echo ""
    echo "Hysteria2 is not installed yet — installing it..."
    bash /etc/autoscriptvpn/install/hysteria.sh 2>/dev/null || theme_warn "Hysteria2 install failed."
fi
if [[ ! -x /usr/local/bin/sing-box ]]; then
    echo ""
    echo "AnyTLS is not installed yet — installing it..."
    echo "(It will ask for the AnyTLS domain; press Enter for the default.)"
    bash /etc/autoscriptvpn/install/anytls.sh 2>/dev/null || theme_warn "AnyTLS install failed."
fi
if [[ ! -x /usr/local/bin/juicity-server ]]; then
    echo ""
    echo "Juicity is not installed yet — installing it..."
    bash /etc/autoscriptvpn/install/juicity.sh 2>/dev/null || theme_warn "Juicity install failed."
fi
if [[ ! -x /usr/bin/mita ]]; then
    echo ""
    echo "Mieru is not installed yet — installing it..."
    bash /etc/autoscriptvpn/install/mieru.sh 2>/dev/null || theme_warn "Mieru install failed."
fi
# v2.48: trigger on a missing TUIC user DB or a missing sing-box
# unit only. The old iptables ACCEPT-rule check re-installed TUIC
# on every update where that (optional) firewall rule was absent.
if [[ ! -f /etc/sing-box/tuic-users.db ]] || [[ ! -f /etc/systemd/system/sing-box.service ]]; then
    echo ""
    echo "TUIC is not installed yet — installing it..."
    bash /etc/autoscriptvpn/install/tuic.sh 2>/dev/null || theme_warn "TUIC install failed."
fi
if [[ ! -f /etc/ipsec.conf ]]; then
    echo ""
    echo "IKEv2 is not installed yet — installing it..."
    bash /etc/autoscriptvpn/install/ikev2.sh 2>/dev/null || theme_warn "IKEv2 install failed."
fi
if [[ ! -f /etc/vpn/dnsboost.conf ]]; then
    echo ""
    echo "DNS Boost is not installed yet — installing it..."
    bash /etc/autoscriptvpn/install/dnsboost.sh 2>/dev/null || theme_warn "DNS Boost install failed."
fi
if ! grep -q "vless-reality" /etc/xray/config.json 2>/dev/null; then
    echo ""
    echo "VLESS Reality is not installed yet — installing it..."
    bash /etc/autoscriptvpn/install/reality.sh 2>/dev/null || theme_warn "VLESS Reality install failed."
fi
# v2.48: servers updated from a pre-panel version have no Web UI
# or Telegram bot at all — install them now (their installers are
# idempotent and, with no terminal, generate a random admin password
# saved to /root/accounts/webui-admin-password.txt).
if [[ ! -f /etc/vpn/webui.conf ]] || [[ ! -f /etc/systemd/system/autovpn-webui.service ]]; then
    echo ""
    echo "Web UI is not installed yet — installing it..."
    bash /etc/autoscriptvpn/install/webui.sh 2>/dev/null || theme_warn "Web UI install failed."
fi
if [[ ! -f /etc/vpn/telegram.conf ]] || [[ ! -f /etc/systemd/system/autovpn-telegram.service ]]; then
    echo ""
    echo "Telegram bot is not installed yet — installing it..."
    bash /etc/autoscriptvpn/install/telegram.sh 2>/dev/null || theme_warn "Telegram bot install failed."
fi
if [[ ! -f /etc/vpn/slipstream.conf ]]; then
    echo ""
    echo "Slipstream is not installed yet — installing it..."
    bash /etc/autoscriptvpn/install/slipstream.sh 2>/dev/null || theme_warn "Slipstream install failed."
fi
# mKCP + XHTTP-H3: the inbounds live in the Xray config template, so
# an updated Xray config needs a re-install of the config (domain +
# seed substituted) plus the firewall rules. Re-run the port module
# (idempotent) and regenerate the Xray config from the new template.
if ! grep -q "vmess-mkcp" /etc/xray/config.json 2>/dev/null; then
    echo ""
    echo "mKCP/XHTTP-H3 inbounds are missing from the Xray config — adding them..."
    if [[ -f /etc/autoscriptvpn/install/xray.sh ]]; then
        # Re-run only the config-generation part by re-installing Xray's
        # config (the installer is idempotent for the config + cert).
        bash /etc/autoscriptvpn/install/xray.sh 2>/dev/null || theme_warn "Xray config refresh failed."
    fi
fi
bash /etc/autoscriptvpn/install/mkcp-xhttp.sh 2>/dev/null || theme_warn "mKCP/XHTTP-H3 ports failed."
if [[ ! -f /etc/cron.d/autovpn-notify ]]; then
    echo ""
    echo "Notification cron is missing — installing it..."
    bash /etc/autoscriptvpn/install/limits.sh 2>/dev/null || theme_warn "Limits install failed."
fi
# Keep the RUNNING router binary in sync with the repo. The service
# runs /usr/local/bin/dns-router.py, which install/dnsboost.sh copies
# only on a fresh install — so a plain update that changes the router
# (like v2.37's slip branch) would otherwise leave the old binary in
# place while the unit gains new args, and the router crash-loops.
# Copy it whenever it differs, before the services restart.
if [[ -f /etc/autoscriptvpn/dnsboost/dns-router.py ]]; then
    if ! cmp -s /etc/autoscriptvpn/dnsboost/dns-router.py /usr/local/bin/dns-router.py 2>/dev/null; then
        cp -f /etc/autoscriptvpn/dnsboost/dns-router.py /usr/local/bin/dns-router.py
        chmod 755 /usr/local/bin/dns-router.py
        echo "DNS router binary updated."
    fi
fi

# v2.53: the H2 fix (Xray config 600) lives in the installers, which only
# chmod when they write the config — an update that doesn't rewrite it
# leaves a world-readable config behind (both live servers needed a
# manual chmod after the v2.52 update). Enforce it on every update.
if [[ -f /etc/xray/config.json ]]; then
    chmod 600 /etc/xray/config.json
fi

# Restart the services so the new scripts take effect.
echo ""
echo "Restarting services ..."
# Only restart a unit that is active or enabled: a service the admin
# deliberately disabled must stay down, and restarting a unit that
# was never installed is noise (v2.47).
_TELEGRAM_HAS_TOKEN=0
if [[ -s /etc/vpn/telegram.conf ]]; then
    _tok=$(grep '^BOT_TOKEN=' /etc/vpn/telegram.conf 2>/dev/null | cut -d= -f2- | tr -d '"' | tr -d '[:space:]')
    [[ -n "$_tok" ]] && _TELEGRAM_HAS_TOKEN=1
fi
for _svc in xray nginx dropbear dropbear-ws stunnel-ws ws-dropbear ws-stunnel stunnel4 haproxy \
    wg-quick@wg0 openvpn-server@server zivpn udp-custom udpgw slowdns slowdns2 dns-router slipstream \
    autovpn-webui hysteria-server sing-box juicity-server \
    mita strongswan-starter; do
    if systemctl is-active --quiet "$_svc" 2>/dev/null \
        || [[ "$(systemctl is-enabled "$_svc" 2>/dev/null)" == "enabled" ]]; then
        systemctl restart "$_svc" 2>/dev/null || true
    fi
done
# The Telegram bot is skipped entirely when no BOT_TOKEN is
# configured — its unit can never start without one and would only
# crash-loop (v2.47).
if (( _TELEGRAM_HAS_TOKEN == 1 )); then
    if systemctl is-active --quiet autovpn-telegram 2>/dev/null \
        || [[ "$(systemctl is-enabled autovpn-telegram 2>/dev/null)" == "enabled" ]]; then
        systemctl restart autovpn-telegram 2>/dev/null || true
    fi
fi
# v2.52: `mita start` is runtime-only state — the restart loop above
# wiped it. Re-start the Mieru server when the daemon is up, or TCP
# 9443 stays dead and the check below reports mita FAILED.
if systemctl is-active --quiet mita 2>/dev/null; then
    mita start 2>/dev/null || true
    sleep 1
fi

# Verify the services actually came back up. A bare `systemctl
# restart ... || true` reports success even when a service dies
# on start (bad config, missing cert), leaving the server half
# dead while the update claims success. Check each restarted
# service's active state plus its key listener where one exists;
# units that are not installed on this server are skipped.
# TCP and UDP 9443 are different services (Mieru TCP, TUIC UDP),
# so the listener check uses TCP-only / UDP-only ss flags there.
_FAILED=""
_check_failed() { # append a unit once
    case " $_FAILED " in *" $1 "*) ;; *) _FAILED="$_FAILED $1";; esac
}
check_svc() { # $1=unit $2=ss pattern (empty = active state only) $3=ss flags (default -tuln)
    local _unit="$1" _pat="$2" _flags="${3:--tuln}"
    systemctl cat "$_unit" >/dev/null 2>&1 || return 0
    # v2.52: wait for the service to come up and its listener to
    # appear (up to 10s) — the old single check false-failed slow
    # starters (strongswan, Xray on a large config) right after the
    # restart loop.
    local _i
    for _i in $(seq 1 10); do
        if systemctl is-active --quiet "$_unit" 2>/dev/null; then
            if [[ -z "$_pat" ]] || ss "$_flags" 2>/dev/null | grep -qE "$_pat"; then
                return 0
            fi
        fi
        sleep 1
    done
    _check_failed "$_unit"; return 1
}
check_svc xray '127.0.0.1:(23456|14016)' -tln
check_svc nginx '127.0.0.1:10443' -tln  # loopback only: HAProxy's own :443 must not satisfy this
check_svc dropbear ':109 ' -tln
check_svc dropbear-ws ':2082 ' -tln  # Go dropbear-ws binds 0.0.0.0:2082, not loopback (v2.50)
check_svc stunnel-ws ':2096 ' -tln  # Go stunnel-ws binds 0.0.0.0:2096, not loopback (v2.50)
check_svc haproxy ':80 ' -tln
check_svc haproxy ':443 ' -tln
check_svc wg-quick@wg0 ':51820 ' -uln
check_svc openvpn-server@server ':1194 ' -uln
check_svc zivpn ':5667 ' -uln
check_svc udp-custom ':36712 ' -uln
check_svc udpgw ':7300 ' -tln  # BadVPN-udpgw listens on TCP 127.0.0.1:7300, not UDP
# Without DNS Boost SlowDNS listens on :5300; with it the old
# tunnel moves to :5302 behind the dns-router (v2.47).
if [[ -f /etc/vpn/dnsboost.conf ]]; then
    check_svc slowdns ':5302 ' -uln
else
    check_svc slowdns ':5300 ' -uln
fi
check_svc slowdns2 ':5301 ' -uln
check_svc dns-router ':5300 ' -uln
check_svc slipstream ':5303 ' -uln
check_svc autovpn-webui '127.0.0.1:18080' -tln
check_svc stunnel4 '127.0.0.1:10444' -tln
if (( _TELEGRAM_HAS_TOKEN == 1 )); then
    check_svc autovpn-telegram ''
fi
check_svc hysteria-server ':443 ' -uln
# AnyTLS (TCP 14443) and TUIC (UDP 9443) share the sing-box unit,
# so check each listener whose service is actually installed.
if [[ -f /etc/vpn/anytls.conf ]]; then
    check_svc sing-box ':14443 ' -tln
fi
if [[ -f /etc/sing-box/tuic-users.db ]]; then
    check_svc sing-box ':9443 ' -uln
fi
if [[ ! -f /etc/vpn/anytls.conf && ! -f /etc/sing-box/tuic-users.db ]]; then
    check_svc sing-box ''  # active state only: neither listener applies
fi
check_svc juicity-server ':8443 ' -uln
check_svc mita ':9443 ' -tln
check_svc strongswan-starter ':500 ' -uln
if [[ -n "$_FAILED" ]]; then
    echo ""
    theme_warn "Update finished, but these services FAILED to restart:${_FAILED}"
    echo "  Check them with: systemctl status <service>"
    echo ""
    [[ -t 0 ]] && pause
    exit 1
fi

echo ""
theme_ok "Updated $CUR -> $NEW."
echo "  Backup of the old install: $BACKUP"
echo "  User records were retained; gateway listeners and TLS deployment were refreshed."
echo ""
# v2.52: on a non-interactive session there is no menu to return to.
if [[ -t 0 ]]; then pause; exec tools-menu; else exit 0; fi
