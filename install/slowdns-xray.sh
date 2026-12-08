#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - install/slowdns-xray.sh
#  SlowDNS-Xray: reach Xray over a DNSTT DNS tunnel.
#
#  This module is purely additive — it replaces nothing:
#    * a fourth DNSTT branch behind the DNS Boost router, UDP 5304;
#    * two loopback Xray inbounds the tunnel targets:
#        dnstt-entry  127.0.0.1:14018  VLESS entry + path fallbacks
#        dnstt-vmess  127.0.0.1:23458  plain VMess TCP (default dest)
#    * the slowdns-xray.service unit.
#
#  Why a router branch instead of UDP 53: only one process can own
#  UDP 53, and install/slowdns.sh already redirects it to :5300 for
#  the SSH tunnel. The DNS Boost router demuxes by QNAME, so this
#  tunnel only ever receives queries for its own NS domain and the
#  existing SlowDNS / DNS Boost / Slipstream paths are untouched.
#
#  Client side (no new credential is created — existing Xray
#  accounts ride this tunnel as-is):
#    dnstt-client -privkey <pubkey> <ns-domain> 127.0.0.1:10000
#    then point a VMess/VLESS client at 127.0.0.1:10000.
#
#  The entry inbound demultiplexes by HTTP path, so one port carries
#  every existing protocol:
#    /vless      -> vless-ws-tls (14016)   /vmess   -> vmess-ws-tls (23456)
#    /trojan-ws  -> trojan-ws-tls (25432)  /ss-ws   -> ssws-ws-tls (30300)
#    no path     -> dnstt-vmess (23458)    raw VLESS TCP is answered by
#                                          the entry itself.
#
#  Limit: Trojan and Shadowsocks work only over WebSocket here. Xray
#  routes a fallback by HTTP path, a raw TCP stream has no path, and
#  one inbound allows only one default fallback destination. Raw
#  VMess TCP and raw VLESS TCP both work.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"
# lib.sh holds ns_record_status(), the delegation check printed at the
# end of this installer; menus source the same file at runtime.
# shellcheck disable=SC1090,SC1091  # same runtime fallback loop as the menus.
for _l in "$SCRIPT_DIR/lib.sh" /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

installer_begin "xray slowdns-xray dns-router" \
    /usr/local/bin/dnstt-server \
    /usr/local/bin/dns-router.py \
    /etc/vpn/dnstt-xray.key \
    /etc/vpn/dnstt-xray.pub \
    /etc/vpn/slowdns-xray.conf \
    /etc/systemd/system/slowdns-xray.service \
    /etc/systemd/system/dns-router.service \
    /etc/xray/config.json || exit 1

step "Installing SlowDNS-Xray (DNSTT -> Xray)..."

command -v jq >/dev/null 2>&1 || {
    err "jq is missing."
    exit 1
}
command -v xray >/dev/null 2>&1 || {
    err "xray is missing — install Xray first (install/xray.sh)."
    exit 1
}
[[ -x /usr/local/bin/dnstt-server ]] || {
    err "dnstt-server is missing — install SlowDNS first (install/slowdns.sh)."
    exit 1
}
[[ -s /etc/xray/config.json ]] || {
    err "No Xray config found — install Xray first (install/xray.sh)."
    exit 1
}
[[ -f /etc/systemd/system/dns-router.service ]] || {
    err "dns-router.service not found — install DNS Boost first (install/dnsboost.sh)."
    exit 1
}

# The router is the only thing that can hand us UDP 53 queries, and
# the copy on disk must understand our branch before we pass it the
# arguments. Installing an older router and then appending unknown
# flags would make argparse exit and take every tunnel down with it.
ROUTER_SRC=""
for _r in /etc/autoscriptvpn/dnsboost/dns-router.py "$SCRIPT_DIR/dnsboost/dns-router.py"; do
    [[ -f "$_r" ]] && {
        ROUTER_SRC="$_r"
        break
    }
done
[[ -n "$ROUTER_SRC" ]] || {
    err "dns-router.py not found — install DNS Boost first (install/dnsboost.sh)."
    exit 1
}
if ! cmp -s "$ROUTER_SRC" /usr/local/bin/dns-router.py 2>/dev/null; then
    step "Updating the DNS router (adds the SlowDNS-Xray branch)..."
    cp -f "$ROUTER_SRC" /usr/local/bin/dns-router.py || exit 1
    chmod 755 /usr/local/bin/dns-router.py || exit 1
fi
if ! python3 /usr/local/bin/dns-router.py --help 2>&1 | grep -q -- '--dnstt-xray-domain'; then
    err "The installed dns-router.py does not support --dnstt-xray-domain; refusing to route queries to it."
    exit 1
fi

# ---------- NS domain ----------
NS_DOMAIN="$(setup_slowdns_xray_domain)" || exit 1
step "SlowDNS-Xray NS domain: $NS_DOMAIN"
warn "SlowDNS-Xray needs an NS record at your DNS provider: $NS_DOMAIN NS -> $(cat /root/domain 2>/dev/null | tr -d '[:space:]') — without it, no client can reach the tunnel."

# ---------- keypair (never rotated by a reinstall) ----------
if [[ -e /etc/vpn/dnstt-xray.key || -e /etc/vpn/dnstt-xray.pub ]]; then
    [[ -s /etc/vpn/dnstt-xray.key && -s /etc/vpn/dnstt-xray.pub ]] || {
        err "Incomplete SlowDNS-Xray keypair; restore the missing key from backup. Reinstall will not rotate client keys."
        exit 1
    }
else
    /usr/local/bin/dnstt-server -gen-key -privkey-file /etc/vpn/dnstt-xray.key \
        -pubkey-file /etc/vpn/dnstt-xray.pub >/dev/null 2>&1 || {
        err "DNSTT key generation failed."
        exit 1
    }
fi
chmod 600 /etc/vpn/dnstt-xray.key || exit 1
chmod 644 /etc/vpn/dnstt-xray.pub || exit 1

# ---------- Xray inbounds (append only what is missing) ----------
# Targeted jq append, never a template overwrite (v2.32 lesson): the
# live config keeps every client, inbound and routing rule it has.
ENTRY_INBOUND='{"listen":"127.0.0.1","port":14018,"protocol":"vless","settings":{"clients":[],"decryption":"none","fallbacks":[{"dest":14016,"path":"/vless"},{"dest":23456,"path":"/vmess"},{"dest":25432,"path":"/trojan-ws"},{"dest":30300,"path":"/ss-ws"},{"dest":23458}]},"streamSettings":{"network":"tcp","security":"none"},"tag":"dnstt-entry"}'
VMESS_INBOUND='{"listen":"127.0.0.1","port":23458,"protocol":"vmess","settings":{"clients":[]},"streamSettings":{"network":"tcp","security":"none"},"tag":"dnstt-vmess"}'

if jq -e '.inbounds[] | select(.tag=="dnstt-entry")' /etc/xray/config.json >/dev/null 2>&1 &&
    jq -e '.inbounds[] | select(.tag=="dnstt-vmess")' /etc/xray/config.json >/dev/null 2>&1; then
    step "SlowDNS-Xray inbounds already present."
else
    step "Adding the SlowDNS-Xray inbounds (127.0.0.1:14018 / 23458)..."
    tmpcfg=$(mktemp /etc/xray/.inbound.XXXXXX.json) || exit 1
    _INSTALL_CLEANUP_PATHS+=("$tmpcfg")
    if jq --argjson entry "$ENTRY_INBOUND" --argjson vmess "$VMESS_INBOUND" '
            (.inbounds | map(.tag)) as $have
            | .inbounds += ([$entry, $vmess] | map(select(.tag as $t | $have | index($t) | not)))
        ' /etc/xray/config.json >"$tmpcfg" 2>/dev/null &&
        xray -test -config "$tmpcfg" >/dev/null 2>&1; then
        cp -p /etc/xray/config.json /etc/xray/config.json.bak && chmod 600 /etc/xray/config.json.bak || exit 1
        mv -f "$tmpcfg" /etc/xray/config.json || exit 1
        chmod 600 /etc/xray/config.json || exit 1
        systemctl restart xray 2>/dev/null || {
            err "Xray restart failed after adding the SlowDNS-Xray inbounds."
            exit 1
        }
        # A bad config or a port conflict can leave Xray down while
        # the install carries on — restore and fail loudly.
        _XR_OK=0
        for _i in 1 2 3 4 5; do
            if systemctl is-active --quiet xray 2>/dev/null &&
                ss -tln 2>/dev/null | grep -q '127.0.0.1:14018' &&
                ss -tln 2>/dev/null | grep -q '127.0.0.1:23458'; then
                _XR_OK=1
                break
            fi
            sleep 1
        done
        if ((_XR_OK == 0)); then
            err "Xray failed to start with the SlowDNS-Xray inbounds — restoring backup."
            cp -f /etc/xray/config.json.bak /etc/xray/config.json || exit 1
            systemctl restart xray 2>/dev/null || true
            exit 1
        fi
    else
        rm -f "$tmpcfg"
        err "Could not add the SlowDNS-Xray inbounds — the tunnel would have nothing to reach."
        exit 1
    fi
fi

# ---------- config ----------
cat >/etc/vpn/slowdns-xray.conf <<EOFCFG || exit 1
# 2026//ddftwb
NS_DOMAIN="$NS_DOMAIN"
DNSTT_XRAY_PORT="5304"
DNSTT_XRAY_TARGET="127.0.0.1:14018"
DNSTT_XRAY_ENTRY_PORT="14018"
DNSTT_XRAY_VMESS_PORT="23458"
EOFCFG
chmod 600 /etc/vpn/slowdns-xray.conf || exit 1

# ---------- service ----------
cat >/etc/systemd/system/slowdns-xray.service <<EOFUNIT || exit 1
# 2026//ddftwb
[Unit]
Description=SlowDNS-Xray (DNSTT) tunnel to Xray
After=network.target xray.service
Wants=xray.service

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/dnstt-server -udp 127.0.0.1:5304 -privkey-file /etc/vpn/dnstt-xray.key $NS_DOMAIN 127.0.0.1:14018
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOFUNIT
chmod 644 /etc/systemd/system/slowdns-xray.service || exit 1

# ---------- route our domain to the new backend ----------
# Idempotent: only append the branch when it is not there yet, exactly
# like install/slipstream.sh does for --slip-domain.
if ! grep -q -- "--dnstt-xray-domain" /etc/systemd/system/dns-router.service 2>/dev/null; then
    sed -i -E "s|(ExecStart=/usr/bin/python3 /usr/local/bin/dns-router.py.*)|\\1 --dnstt-xray-domain $NS_DOMAIN --dnstt-xray-backend 127.0.0.1:5304|" \
        /etc/systemd/system/dns-router.service || exit 1
    chmod 644 /etc/systemd/system/dns-router.service || exit 1
fi
grep -q -- "--dnstt-xray-domain" /etc/systemd/system/dns-router.service 2>/dev/null || {
    err "Failed to add the SlowDNS-Xray branch to dns-router.service — no query would ever reach the tunnel."
    exit 1
}
step "SlowDNS-Xray branch added to the DNS router ($NS_DOMAIN -> 127.0.0.1:5304)."

systemctl daemon-reload || exit 1

# Restart the router only after the unit is valid: a router that dies
# takes the SlowDNS, DNS Boost and Slipstream tunnels with it.
if ! systemctl restart dns-router 2>/dev/null; then
    err "DNS router restart failed — run 'systemctl status dns-router'."
    exit 1
fi

enable_service slowdns-xray || exit 1

# ---------- verify both ends ----------
_RR_OK=0
for _i in 1 2 3; do
    if systemctl is-active --quiet dns-router 2>/dev/null &&
        systemctl is-active --quiet slowdns-xray 2>/dev/null &&
        ss -uln 2>/dev/null | grep -q ':5304 ' &&
        ss -tln 2>/dev/null | grep -q '127.0.0.1:14018'; then
        _RR_OK=1
        break
    fi
    sleep 2
    systemctl restart slowdns-xray >/dev/null 2>&1 || true
done
if ((_RR_OK == 0)); then
    err "SlowDNS-Xray did not come up (UDP 5304 / TCP 14018) — check 'systemctl status slowdns-xray dns-router'."
    exit 1
fi

ok "SlowDNS-Xray installed."
echo "  NS domain   : $NS_DOMAIN"
echo "  Tunnel      : UDP 5304 -> 127.0.0.1:14018 (Xray entry)"
echo "  Public key  : /etc/vpn/dnstt-xray.pub ($(cat /etc/vpn/dnstt-xray.pub))"
echo "  Client runs : dnstt-client -privkey <pubkey> $NS_DOMAIN 127.0.0.1:10000"
echo "  Then point VMess/VLESS at 127.0.0.1:10000 — existing accounts work as-is."
# The NS record is the one piece of this tunnel the installer cannot
# create — it lives at the DNS provider — so verify it now rather than
# let the first client fail with a timeout. Never fatal.
MAIN_DOMAIN="$(cat /root/domain 2>/dev/null | tr -d '[:space:]')"
case "$(ns_record_status "$NS_DOMAIN" "$MAIN_DOMAIN")" in
    ok*)
        ok "NS record verified: $NS_DOMAIN NS -> $MAIN_DOMAIN"
        ;;
    missing)
        warn "No NS record answers for $NS_DOMAIN yet — add '$NS_DOMAIN NS $MAIN_DOMAIN' at your DNS provider (check with: dig +short NS $NS_DOMAIN)."
        ;;
    mismatch*)
        warn "NS record for $NS_DOMAIN names something other than $MAIN_DOMAIN — clients may reach a different server. Check: dig +short NS $NS_DOMAIN."
        ;;
    *)
        warn "Could not verify the NS record for $NS_DOMAIN (dig not installed) — run: dig +short NS $NS_DOMAIN."
        ;;
esac
