#!/bin/bash
# 2026//ddftwb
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
installer_begin "xray slowdns slowdns2 dns-router" \
    /etc/xray/config.json \
    /etc/vpn/dnstt2.key \
    /etc/vpn/dnstt2.pub \
    /etc/vpn/dnsboost.conf \
    /usr/local/bin/dns-router.py \
    /etc/systemd/system/slowdns.service \
    /etc/systemd/system/slowdns2.service \
    /etc/systemd/system/dns-router.service || exit 1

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
    [[ -f "$_r" ]] && {
        ROUTER_SRC="$_r"
        break
    }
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
DOMAIN=$(normalize_domain "$(cat /root/domain 2>/dev/null)")
valid_domain "$DOMAIN" || {
    err "Valid /root/domain is required. Run setup.sh first."
    exit 1
}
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
NS_DOMAIN=$(normalize_domain "$NS_DOMAIN")
NS2_DOMAIN=$(normalize_domain "$NS2_DOMAIN")
valid_domain "$NS_DOMAIN" && valid_domain "$NS2_DOMAIN" && [[ "$NS_DOMAIN" != "$NS2_DOMAIN" ]] ||
    {
        err "DNS Boost needs two valid, distinct saved tunnel domains. Repair the domain settings before reinstalling."
        exit 1
    }
# The router routes by QNAME suffix, so this domain must not duplicate
# or nest under a domain another tunnel (Slipstream, SlowDNS-Xray)
# already answers for - the branch checked first would swallow it.
if NS2_CONFLICT=$(ns_domain_conflict "$NS2_DOMAIN" /etc/vpn/dnsboost.conf); then
    err "DNS Boost domain $NS2_DOMAIN is already used by ${NS2_CONFLICT%% *} (${NS2_CONFLICT#* }) - each DNS tunnel needs its own NS domain."
    exit 1
fi
step "Old SlowDNS NS domain : $NS_DOMAIN"
step "DNS Boost NS domain  : $NS2_DOMAIN"
warn "DNS Boost needs an NS record at your DNS provider: $NS2_DOMAIN NS -> $DOMAIN — without it, no client can reach the new tunnel."

# ---------- keypair for the second tunnel (own key, own domain) ----------
if [[ -e /etc/vpn/dnstt2.key || -e /etc/vpn/dnstt2.pub ]]; then
    [[ -s /etc/vpn/dnstt2.key && -s /etc/vpn/dnstt2.pub ]] ||
        {
            err "Incomplete DNSTT keypair; restore the missing key from backup. Reinstall will not rotate client keys."
            exit 1
        }
else
    /usr/local/bin/dnstt-server -gen-key -privkey-file /etc/vpn/dnstt2.key \
        -pubkey-file /etc/vpn/dnstt2.pub >/dev/null 2>&1 ||
        {
            err "DNSTT key generation failed."
            exit 1
        }
fi
chmod 600 /etc/vpn/dnstt2.key || exit 1
chmod 644 /etc/vpn/dnstt2.pub || exit 1

if [[ -f /etc/vpn/dnstt2.pub ]]; then
    step "DNS Boost public key (give this to clients): $(cat /etc/vpn/dnstt2.pub)"
fi

# ---------- config ----------
mkdir -p /etc/vpn || exit 1
cat >/etc/vpn/dnsboost.conf <<EOF || exit 1
# 2026//ddftwb
DNSBOOST_NS_DOMAIN="$NS2_DOMAIN"
DNSBOOST_OLD_NS_DOMAIN="$NS_DOMAIN"
DNSBOOST_OLD_PORT="5302"
DNSBOOST_NEW_PORT="5301"
DNSBOOST_ROUTER_PORT="5300"
DNSBOOST_SOCKS_PORT="10808"
EOF
chmod 600 /etc/vpn/dnsboost.conf || exit 1

# ---------- router binary ----------
cp -f "$ROUTER_SRC" /usr/local/bin/dns-router.py || exit 1
chmod 755 /usr/local/bin/dns-router.py || exit 1
python3 -m py_compile /usr/local/bin/dns-router.py 2>/dev/null ||
    {
        err "dns-router.py has a Python syntax error."
        exit 1
    }

# ---------- Xray SOCKS inbound (localhost only, no auth) ----------
# The template already has it for fresh installs; on an update the
# live config needs it added WITHOUT touching any user — a targeted
# jq append, never a template overwrite (v2.32 lesson).
if [[ -f /etc/xray/config.json ]] && command -v xray >/dev/null 2>&1; then
    if ! jq -e '.inbounds[] | select(.tag=="dns-socks")' /etc/xray/config.json >/dev/null 2>&1; then
        step "Adding the Xray SOCKS inbound (127.0.0.1:10808)..."
        tmpcfg=$(mktemp /etc/xray/.inbound.XXXXXX.json) || exit 1
        _INSTALL_CLEANUP_PATHS+=("$tmpcfg")
        if jq '.inbounds += [{"listen":"127.0.0.1","port":10808,"protocol":"socks","settings":{"auth":"noauth","udp":true},"tag":"dns-socks"}]' \
            /etc/xray/config.json >"$tmpcfg" 2>/dev/null &&
            xray -test -config "$tmpcfg" >/dev/null 2>&1; then
            cp -p /etc/xray/config.json /etc/xray/config.json.bak && chmod 600 /etc/xray/config.json.bak || exit 1
            mv -f "$tmpcfg" /etc/xray/config.json || exit 1
            chmod 600 /etc/xray/config.json || exit 1
            systemctl restart xray 2>/dev/null || {
                err "Xray restart failed after adding the SOCKS inbound."
                exit 1
            }
            # Verify Xray came back with the SOCKS inbound up — a
            # bad config (or a port conflict) can leave Xray down
            # while the install carries on. Same pattern as
            # reality.sh: restore the backup and fail loudly.
            _XR_OK=0
            for _i in 1 2 3 4 5; do
                if systemctl is-active --quiet xray 2>/dev/null &&
                    ss -tln 2>/dev/null | grep -q '127.0.0.1:10808'; then
                    _XR_OK=1
                    break
                fi
                sleep 1
            done
            if ((_XR_OK == 0)); then
                err "Xray failed to start after adding the SOCKS inbound — restoring backup."
                cp -f /etc/xray/config.json.bak /etc/xray/config.json || exit 1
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
cat >/etc/systemd/system/slowdns2.service <<EOF || exit 1
# 2026//ddftwb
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
chmod 644 /etc/systemd/system/slowdns2.service || exit 1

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
# Same rule for SlowDNS-Xray: a dnsboost re-install must not silently
# drop the fourth branch (install/slowdns-xray.sh adds these args; this
# keeps the unit correct when dnsboost is re-run on its own).
DNSTT_XRAY_ARGS=""
if [[ -s /etc/vpn/slowdns-xray.conf ]]; then
    DNSTT_DOM=$(grep -oP '^NS_DOMAIN="\K[^"]+' /etc/vpn/slowdns-xray.conf 2>/dev/null || true)
    [[ -n "$DNSTT_DOM" ]] && DNSTT_XRAY_ARGS=" --dnstt-xray-domain $DNSTT_DOM --dnstt-xray-backend 127.0.0.1:5304"
fi
cat >/etc/systemd/system/dns-router.service <<EOF || exit 1
# 2026//ddftwb
[Unit]
Description=DNS Boost router (UDP 53 -> SlowDNS tunnels)
After=network.target slowdns.service slowdns2.service

[Service]
Type=simple
User=root
ExecStart=/usr/bin/python3 /usr/local/bin/dns-router.py --old-domain $NS_DOMAIN --new-domain $NS2_DOMAIN --listen :5300 --old-backend 127.0.0.1:5302 --new-backend 127.0.0.1:5301$SLIP_ARGS$DNSTT_XRAY_ARGS
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
chmod 644 /etc/systemd/system/dns-router.service || exit 1

# ---------- move the OLD tunnel behind the router ----------
# Same binary, domain, keypair and SSH target — only the listen
# port changes 5300 -> 5302. The router takes over 5300 next, so
# the old server must be off 5300 first; the gap is ~1 second and
# DNS clients retry, so no tunnel session is lost for good.
if grep -q "dnstt-server -udp :5300" /etc/systemd/system/slowdns.service 2>/dev/null; then
    step "Moving the old SlowDNS tunnel 5300 -> 5302 (behind the router)..."
    sed -i -E 's|/usr/local/bin/dnstt-server -udp :5300|/usr/local/bin/dnstt-server -udp 127.0.0.1:5302|' \
        /etc/systemd/system/slowdns.service || exit 1
    chmod 644 /etc/systemd/system/slowdns.service || exit 1
fi

# ---------- iptables: UDP 53 -> 5300 (unchanged rule, re-asserted) ----------
iptables -t nat -D PREROUTING -p udp --dport 53 -j REDIRECT --to-ports 5300 2>/dev/null || true
iptables -t nat -C PREROUTING -p udp --dport 53 -j REDIRECT --to-ports 5300 2>/dev/null ||
    iptables -t nat -I PREROUTING 1 -p udp --dport 53 -j REDIRECT --to-ports 5300 2>/dev/null || true
netfilter-persistent save >/dev/null 2>&1 || true

# ---------- start everything (new tunnel first, router last) ----------
enable_service slowdns2 || exit 1
enable_service slowdns || exit 1
enable_service dns-router || exit 1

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
    if systemctl is-active --quiet dns-router && ss -uln 2>/dev/null | grep -q ":5300 "; then
        ROUTER_UP=1
        break
    fi
    sleep 1
done
if [[ "$ROUTER_UP" != "1" ]]; then
    err "DNS router did not start; restoring the previous DNS topology and services."
    exit 1
fi

# ---------- verify ----------
echo ""
step "DNS Boost status:"
_VERIFY_FAIL=0
for _p in "5300 dns-router" "5301 slowdns2" "5302 slowdns" "10808 xray-socks"; do
    # shellcheck disable=SC2086  # $_p is "PORT UNIT"; the split is intended.
    set -- $_p
    if ss -uln 2>/dev/null | grep -q ":$1 " || ss -tln 2>/dev/null | grep -q ":$1 "; then
        printf '  UDP/TCP %-6s %-12s listening\n' "$1" "$2" >&2
    else
        warn "Port $1 ($2) is NOT listening — check 'systemctl status $2'."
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
