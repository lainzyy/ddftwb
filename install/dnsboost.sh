#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/dnsboost.sh
#  Installs DNS Boost: parallel DNSTT tunnels + V2Ray inside
#  the DNS tunnel, for users whose SIM leaves only UDP 53 open.
#
#  What it adds (nothing existing is removed or moved):
#    * A second dnstt-server (slowdns2) on 127.0.0.1:5301, NS
#      domain v2dns.<base-domain>, own keypair, forwarding to an
#      Xray SOCKS inbound on 127.0.0.1:10808 (localhost only).
#    * A DNS router (dns-router) on UDP 5300 that forwards each
#      query to the right tunnel by its domain name:
#      dns.<base> -> old tunnel (SSH), v2dns.<base> -> new one.
#    * The OLD dnstt-server keeps its binary, NS domain, keypair
#      and SSH target — only its listen port moves 5300 -> 5302,
#      behind the router. The iptables REDIRECT (UDP 53 -> 5300)
#      is NOT changed. Roll back with dnsboost/rollback.sh.
#
#  Parallelism is client-side: the phone runs one dnstt-client
#  per resolver (carrier DNS, 8.8.8.8, 1.1.1.1, 9.9.9.9), all
#  asking for the v2dns domain. Each resolver rate-limits on its
#  own, so the total speed scales with the resolver count. The
#  server only needs this one extra tunnel to serve them all.
#
#  Non-interactive by design: the NS domain defaults to
#  v2dns.<base-domain> and is saved in /etc/vpn/dnsboost.conf,
#  so an update never prompts. The user only has to add the NS
#  record at the DNS provider (printed at the end).
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

step "Installing DNS Boost (parallel DNSTT + V2Ray over DNS)..."

# ---------- preconditions: fail BEFORE touching the old path ----------
[[ -x /usr/local/bin/dnstt-server ]] || {
    err "dnstt-server is missing — install SlowDNS first (install/slowdns.sh)."
    exit 1
}
# v2.48: also require the SlowDNS unit file (or a listening old
# tunnel) before moving it behind the router — without the unit,
# the move below has nothing to move and the router would own
# 5300 with no backend behind it.
if [[ ! -f /etc/systemd/system/slowdns.service ]] && ! ss -uln 2>/dev/null | grep -q ':5300 '; then
    err "SlowDNS unit /etc/systemd/system/slowdns.service is missing and nothing listens on UDP 5300 — install SlowDNS first (install/slowdns.sh)."
    exit 1
fi
ROUTER_SRC=""
for _r in /etc/autoscriptvpn/dnsboost/dns-router.py "$SCRIPT_DIR/dnsboost/dns-router.py"; do
    [[ -f "$_r" ]] && { ROUTER_SRC="$_r"; break; }
done
[[ -n "$ROUTER_SRC" ]] || {
    err "dns-router.py not found in the repo — DNS Boost was not installed."
    exit 1
}
command -v python3 >/dev/null 2>&1 || {
    err "python3 is missing — the DNS router needs it."
    exit 1
}
command -v jq >/dev/null 2>&1 || {
    err "jq is missing — the Xray SOCKS inbound cannot be added."
    exit 1
}

# ---------- domains ----------
DOMAIN="$(cat /root/domain 2>/dev/null | tr -d '[:space:]')"
[[ -n "$DOMAIN" ]] || { err "File /root/domain not found. Run setup.sh first."; exit 1; }
BASE_DOMAIN="$DOMAIN"
if [[ "$DOMAIN" == *.*.* ]]; then
    BASE_DOMAIN="${DOMAIN#*.}"
fi
NS_DOMAIN=""
[[ -s /etc/vpn/slowdns.conf ]] && NS_DOMAIN=$(grep -oP '^NS_DOMAIN="\K[^"]+' /etc/vpn/slowdns.conf 2>/dev/null || true)
[[ -z "$NS_DOMAIN" ]] && NS_DOMAIN="dns.$BASE_DOMAIN"
NS2_DOMAIN="v2dns.$BASE_DOMAIN"
if [[ -s /etc/vpn/dnsboost.conf ]]; then
    SAVED=$(grep -oP '^DNSBOOST_NS_DOMAIN="\K[^"]+' /etc/vpn/dnsboost.conf 2>/dev/null || true)
    [[ -n "$SAVED" ]] && NS2_DOMAIN="$SAVED"
fi
step "Old SlowDNS NS domain : $NS_DOMAIN"
step "DNS Boost NS domain  : $NS2_DOMAIN"
warn "DNS Boost needs an NS record at your DNS provider: $NS2_DOMAIN NS -> $DOMAIN — without it, no client can reach the new tunnel."

# ---------- keypair for the second tunnel (own key, own domain) ----------
if [[ ! -f /etc/vpn/dnstt2.key ]]; then
    /usr/local/bin/dnstt-server -gen-key -privkey-file /etc/vpn/dnstt2.key \
        -pubkey-file /etc/vpn/dnstt2.pub >/dev/null 2>&1 \
        || { err "DNSTT key generation failed."; exit 1; }
    chmod 600 /etc/vpn/dnstt2.key 2>/dev/null || true
    chmod 644 /etc/vpn/dnstt2.pub 2>/dev/null || true
fi
if [[ -f /etc/vpn/dnstt2.pub ]]; then
    step "DNS Boost public key (give this to clients): $(cat /etc/vpn/dnstt2.pub)"
fi

# ---------- config ----------
mkdir -p /etc/vpn
cat > /etc/vpn/dnsboost.conf <<EOF
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
DNSBOOST_NS_DOMAIN="$NS2_DOMAIN"
DNSBOOST_OLD_NS_DOMAIN="$NS_DOMAIN"
DNSBOOST_OLD_PORT="5302"
DNSBOOST_NEW_PORT="5301"
DNSBOOST_ROUTER_PORT="5300"
DNSBOOST_SOCKS_PORT="10808"
EOF
chmod 600 /etc/vpn/dnsboost.conf

# ---------- router binary ----------
cp -f "$ROUTER_SRC" /usr/local/bin/dns-router.py
chmod 755 /usr/local/bin/dns-router.py
python3 -m py_compile /usr/local/bin/dns-router.py 2>/dev/null \
    || { err "dns-router.py has a Python syntax error."; exit 1; }

# ---------- Xray SOCKS inbound (localhost only, no auth) ----------
# The template already has it for fresh installs; on an update the
# live config needs it added WITHOUT touching any user — a targeted
# jq append, never a template overwrite (v2.32 lesson).
if [[ -f /etc/xray/config.json ]] && command -v xray >/dev/null 2>&1; then
    if ! jq -e '.inbounds[] | select(.tag=="dns-socks")' /etc/xray/config.json >/dev/null 2>&1; then
        step "Adding the Xray SOCKS inbound (127.0.0.1:10808)..."
        tmpcfg=$(mktemp --suffix=.json)
        if jq '.inbounds += [{"listen":"127.0.0.1","port":10808,"protocol":"socks","settings":{"auth":"noauth","udp":true},"tag":"dns-socks"}]' \
                /etc/xray/config.json > "$tmpcfg" 2>/dev/null \
           && xray -test -config "$tmpcfg" >/dev/null 2>&1; then
            cp -f /etc/xray/config.json /etc/xray/config.json.bak 2>/dev/null || true
            mv -f "$tmpcfg" /etc/xray/config.json
            chmod 600 /etc/xray/config.json
            systemctl restart xray 2>/dev/null || warn "Xray restart failed after adding the SOCKS inbound."
            # Verify Xray came back with the SOCKS inbound up — a
            # bad config (or a port conflict) can leave Xray down
            # while the install carries on. Same pattern as
            # reality.sh: restore the backup and fail loudly.
            _XR_OK=0
            for _i in 1 2 3 4 5; do
                if systemctl is-active --quiet xray 2>/dev/null \
                    && ss -tln 2>/dev/null | grep -q '127.0.0.1:10808'; then _XR_OK=1; break; fi
                sleep 1
            done
            if (( _XR_OK == 0 )); then
                err "Xray failed to start after adding the SOCKS inbound — restoring backup."
                cp -f /etc/xray/config.json.bak /etc/xray/config.json
                systemctl restart xray 2>/dev/null || true
                exit 1
            fi
        else
            rm -f "$tmpcfg"
            err "Could not add the Xray SOCKS inbound — DNS Boost cannot start without it."
            exit 1
        fi
    fi
else
    err "No Xray config found — the SOCKS inbound was not added."
    exit 1
fi

# ---------- services ----------
# slowdns2: second tunnel, v2dns domain -> Xray SOCKS.
cat > /etc/systemd/system/slowdns2.service <<EOF
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
[Unit]
Description=SlowDNS (DNSTT) Server - DNS Boost tunnel (V2Ray/SOCKS)
After=network.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/dnstt-server -udp 127.0.0.1:5301 -privkey-file /etc/vpn/dnstt2.key $NS2_DOMAIN 127.0.0.1:10808
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
chmod 644 /etc/systemd/system/slowdns2.service

# dns-router: owns UDP 5300, routes by queried domain name.
# If Slipstream is installed, keep its branch in the ExecStart —
# a dnsboost re-install must not silently drop the slip tunnel
# (the slipstream installer adds the same args; this keeps the
# unit correct when dnsboost is re-run on its own).
SLIP_ARGS=""
if [[ -s /etc/vpn/slipstream.conf ]]; then
    SLIP_DOM=$(grep -oP '^SLIPSTREAM_NS_DOMAIN="\K[^"]+' /etc/vpn/slipstream.conf 2>/dev/null || true)
    [[ -n "$SLIP_DOM" ]] && SLIP_ARGS=" --slip-domain $SLIP_DOM --slip-backend 127.0.0.1:5303"
fi
cat > /etc/systemd/system/dns-router.service <<EOF
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
[Unit]
Description=DNS Boost router (UDP 53 -> SlowDNS tunnels)
After=network.target slowdns.service slowdns2.service

[Service]
Type=simple
User=root
ExecStart=/usr/bin/python3 /usr/local/bin/dns-router.py --old-domain $NS_DOMAIN --new-domain $NS2_DOMAIN --listen :5300 --old-backend 127.0.0.1:5302 --new-backend 127.0.0.1:5301$SLIP_ARGS
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
chmod 644 /etc/systemd/system/dns-router.service

# ---------- move the OLD tunnel behind the router ----------
# Same binary, domain, keypair and SSH target — only the listen
# port changes 5300 -> 5302. The router takes over 5300 next, so
# the old server must be off 5300 first; the gap is ~1 second and
# DNS clients retry, so no tunnel session is lost for good.
if grep -q "dnstt-server -udp :5300" /etc/systemd/system/slowdns.service 2>/dev/null; then
    step "Moving the old SlowDNS tunnel 5300 -> 5302 (behind the router)..."
    sed -i -E 's|/usr/local/bin/dnstt-server -udp :5300|/usr/local/bin/dnstt-server -udp 127.0.0.1:5302|' \
        /etc/systemd/system/slowdns.service
    chmod 644 /etc/systemd/system/slowdns.service
fi

# ---------- iptables: UDP 53 -> 5300 (unchanged rule, re-asserted) ----------
iptables -t nat -D PREROUTING -p udp --dport 53 -j REDIRECT --to-ports 5300 2>/dev/null || true
iptables -t nat -C PREROUTING -p udp --dport 53 -j REDIRECT --to-ports 5300 2>/dev/null || \
iptables -t nat -I PREROUTING 1 -p udp --dport 53 -j REDIRECT --to-ports 5300 2>/dev/null || true
netfilter-persistent save >/dev/null 2>&1 || true

# ---------- start everything (new tunnel first, router last) ----------
enable_service slowdns2
# v3.0.2: slowdns MUST restart here — the sed above rewrote its unit
# file to 127.0.0.1:5302, but enable_service without the "restart" arg
# leaves an already-active service alone (Slice A). Without the
# restart the running process stays bound to :5300, the router can
# never bind 5300 (crash-loops), and nothing ever listens on 5302 —
# exactly the DNS Boost failure seen live on Hostinger v3.0.1
# (fresh install AND reinstall). The restart is a ~1s gap; DNS
# clients retry, so no tunnel session is lost for good.
enable_service slowdns restart
enable_service dns-router

# Safety net: if the router did not come up, the old tunnel would be
# stranded on 5302 with nothing on 5300 — put it back on 5300 at once
# instead of leaving the old path dead.
# NOTE: wait up to 10s for the port. Python needs a moment to start
# and bind after systemd reports the service active — a check in the
# same instant as the start sees nothing and rolls back a healthy
# router. Found live 2026-12-03: the first install killed a good
# router 18ms after starting it for exactly this reason.
ROUTER_UP=0
for _i in 1 2 3 4 5 6 7 8 9 10; do
    if ss -uln 2>/dev/null | grep -q ":5300 "; then
        ROUTER_UP=1
        break
    fi
    sleep 1
done
if [[ "$ROUTER_UP" != "1" ]]; then
    warn "DNS router did not start — restoring the old tunnel to 5300."
    systemctl stop dns-router slowdns2 2>/dev/null || true
    # v2.52: stopping is not enough — enabled units come back at the
    # next reboot and re-bind :5300 while slowdns also tries to bind
    # it, so SlowDNS (users' only free path) can stay dead. Disable
    # them and remove their unit files so the rollback survives a
    # reboot.
    systemctl disable dns-router slowdns2 2>/dev/null || true
    rm -f /etc/systemd/system/dns-router.service /etc/systemd/system/slowdns2.service 2>/dev/null || true
    sed -i -E 's|/usr/local/bin/dnstt-server -udp 127.0.0.1:5302|/usr/local/bin/dnstt-server -udp :5300|' \
        /etc/systemd/system/slowdns.service
    systemctl daemon-reload 2>/dev/null || true
    systemctl restart slowdns 2>/dev/null || true
    err "DNS Boost install failed (router would not start). Old SlowDNS path restored."
    exit 1
fi

# ---------- verify ----------
echo ""
step "DNS Boost status:"
# v3.0.1: poll each port with verify_listener (Slice A) — the old
# one-shot check fired before the just-started tunnels finished
# binding and marked the module FAILED while everything was actually
# up (found live 2026-12-06, Oracle instance-2 v3.0 first run).
_VERIFY_FAIL=0
for _p in "5300 dns-router udp" "5301 slowdns2 udp" "5302 slowdns udp" "10808 xray tcp"; do
    set -- $_p
    if verify_listener "$2" "$1" "$3" 10; then
        printf '  UDP/TCP %-6s %-12s listening\n' "$1" "$2" >&2
    else
        _VERIFY_FAIL=1
    fi
done
if [[ "$_VERIFY_FAIL" != "0" ]]; then
    err "DNS Boost install failed — one or more ports are not listening (see above)."
    exit 1
fi
echo ""
ok "DNS Boost installed."
echo "  Old tunnel : $NS_DOMAIN -> SSH (unchanged, now via the router)"
echo "  New tunnel : $NS2_DOMAIN -> V2Ray SOCKS 127.0.0.1:10808"
echo "  Public key : $(cat /etc/vpn/dnstt2.pub 2>/dev/null)"
echo "  Add this NS record at your DNS provider:"
echo "    $NS2_DOMAIN  NS  $DOMAIN"
echo ""
warn "Speed gain is NOT tested yet — it needs a live test from a phone with a parallel-tunnel client (Hiddify). A single-tunnel client (SlowDNS / SSH Custom) uses one tunnel only and will not go faster."
