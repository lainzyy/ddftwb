#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - install/slowdns.sh
#  Installs SlowDNS (DNSTT): DNS tunnelling on UDP 53.
#
#  ORIGINAL module for AutoVPN-Pro — the AutoscriptXRAY base
#  has no SlowDNS/DNSTT at all, so this was written for this
#  project. DNSTT is built from the Bam Software git source
#  ONLY (https://www.bamsoftware.com/git/dnstt.git): the
#  dnsgt/dnstt GitHub repository has NO releases, so any
#  GitHub-release download of DNSTT always fails with 404.
#
#  The installer asks for the NS domain (e.g.
#  dns.example.com) whose NS record points at this VPS.
#  DNSTT listens on UDP 5300; iptables redirects UDP 53 to it.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"
installer_begin "slowdns" \
    /usr/local/bin/dnstt-server \
    /etc/vpn/slowdns.conf \
    /etc/vpn/dnstt.key \
    /etc/vpn/dnstt.pub \
    /etc/systemd/system/slowdns.service || exit 1

step "Installing SlowDNS (DNSTT)..."
run_with_progress "Updating package lists" apt update -y || warn "apt update failed; continuing."
run_with_progress "Installing SlowDNS dependencies" apt install -y git iptables ||
    warn "Some SlowDNS dependencies failed to install."

mkdir -p /etc/vpn /etc/slowdns || exit 1

# ---------- NS domain ----------
# Asked up front by setup.sh (setup_slowdns_domain) so the installer
# prompts for it like the main domain. This module only asks when it
# is run standalone and no saved domain exists.
NS_DOMAIN="$(setup_slowdns_domain)" || exit 1
step "SlowDNS NS domain: $NS_DOMAIN"
warn "SlowDNS needs an NS record at your DNS provider: $NS_DOMAIN NS -> $(cat /root/domain 2>/dev/null | tr -d '[:space:]') — without it, no client can reach the tunnel."

# ---------- build DNSTT from Bam Software git source ONLY ----------
if ! command -v dnstt-server >/dev/null 2>&1 && [[ ! -x /usr/local/bin/dnstt-server ]]; then
    step "Building DNSTT from Bam Software git source..."
    DNSTT_STAGE=$(mktemp -d) || exit 1
    _INSTALL_CLEANUP_PATHS+=("$DNSTT_STAGE")
    ensure_go || {
        err "No usable Go toolchain for DNSTT."
        exit 1
    }
    export HOME="${HOME:-/root}" GOFLAGS="-buildvcs=false"
    _cloned=0
    # Bam Software uses dumb HTTP and cannot serve shallow clones.
    for _try in 1 2 3; do
        rm -rf -- "$DNSTT_STAGE/source"
        if run_with_progress "Cloning DNSTT (try $_try/3)" git clone https://www.bamsoftware.com/git/dnstt.git "$DNSTT_STAGE/source"; then
            _cloned=1
            break
        fi
        sleep 5
    done
    ((_cloned == 1)) || {
        err "Could not clone the DNSTT git source."
        exit 1
    }
    # SC2016 is intentional: $1 must expand in the INNER shell, so the go
    # build command line stays single-quoted in the outer shell.
    # shellcheck disable=SC2016
    if ! (cd "$DNSTT_STAGE/source" && run_with_progress "Building DNSTT" \
        bash -c 'go build -o "$1" ./dnstt-server || go build -o "$1" ./cmd/dnstt-server' _ "$DNSTT_STAGE/dnstt-server"); then
        err "DNSTT build failed; the live binary was not replaced."
        exit 1
    fi
    install_binary "$DNSTT_STAGE/dnstt-server" /usr/local/bin/dnstt-server || exit 1

fi
# v2.47: a failed build must not be recorded DONE (poisoning resume).
# Fail loudly when the binary is still absent after the build attempt.
[[ -x /usr/local/bin/dnstt-server ]] || {
    err "DNSTT build failed — /usr/local/bin/dnstt-server is missing after the build attempt."
    exit 1
}

# ---------- keypair ----------
if [[ -e /etc/vpn/dnstt.key || -e /etc/vpn/dnstt.pub ]]; then
    [[ -s /etc/vpn/dnstt.key && -s /etc/vpn/dnstt.pub ]] ||
        {
            err "Incomplete DNSTT keypair; restore the missing key from backup. Reinstall will not rotate client keys."
            exit 1
        }
else
    /usr/local/bin/dnstt-server -gen-key -privkey-file /etc/vpn/dnstt.key \
        -pubkey-file /etc/vpn/dnstt.pub >/dev/null 2>&1 ||
        {
            err "DNSTT key generation failed."
            exit 1
        }
fi
chmod 600 /etc/vpn/dnstt.key || exit 1
chmod 644 /etc/vpn/dnstt.pub || exit 1

if [[ -f /etc/vpn/dnstt.pub ]]; then
    step "DNSTT public key (give this to clients): $(cat /etc/vpn/dnstt.pub)"
fi

# ---------- service ----------
# DNSTT listen address: :5300 normally (all interfaces — the
# iptables REDIRECT delivers to the interface IP, not loopback,
# so a loopback-only socket would never receive the packets), but
# 127.0.0.1:5302 when DNS Boost is installed — the router owns
# 5300 then and forwards to the old tunnel on loopback. A re-run
# of this installer must never steal 5300 back from the router,
# or the new tunnel (and the old one behind it) goes dark.
DNSTT_LISTEN=":5300"
if [[ -f /etc/vpn/dnsboost.conf ]]; then
    DNSTT_LISTEN="127.0.0.1:5302"
    step "DNS Boost is installed — old tunnel stays on 5302 (behind the router)."
fi
cat >/etc/systemd/system/slowdns.service <<EOF || exit 1
# 2026//ddftwb
[Unit]
Description=SlowDNS (DNSTT) Server
After=network.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/dnstt-server -udp $DNSTT_LISTEN -privkey-file /etc/vpn/dnstt.key $NS_DOMAIN 127.0.0.1:22
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
chmod 644 /etc/systemd/system/slowdns.service || exit 1

# ---------- iptables: redirect UDP 53 to DNSTT on 5300 ----------
# Insert at the TOP of PREROUTING (-I 1), never append: udp-custom
# installs a catch-all DNAT (all UDP -> 36712) and iptables uses the
# first match, so an appended rule for port 53 would never fire and
# no query would ever reach DNSTT (verified live: resolvers got
# SERVFAIL while tcpdump showed the queries arriving). DNSTT listens
# on all interfaces (:5300) because REDIRECT delivers to the
# interface IP, not to 127.0.0.1, so a loopback-only socket would
# never receive the packets either.
iptables -t nat -D PREROUTING -p udp --dport 53 -j REDIRECT --to-ports 5300 2>/dev/null || true
iptables -t nat -C PREROUTING -p udp --dport 53 -j REDIRECT --to-ports 5300 2>/dev/null ||
    iptables -t nat -I PREROUTING 1 -p udp --dport 53 -j REDIRECT --to-ports 5300 2>/dev/null || true
netfilter-persistent save >/dev/null 2>&1 || true

if [[ -x /usr/local/bin/dnstt-server ]]; then
    enable_service slowdns || exit 1
    # Verify the listener — enable_service only checks is-active,
    # and a service can report active while not bound. v2.48: when
    # DNS Boost is installed the old tunnel listens on 127.0.0.1:5302
    # (the dns-router owns 5300), so checking :5300 then only proves
    # the router is up, not the tunnel. Check :5302 in that case.
    _LS_PORT="5300"
    [[ -f /etc/vpn/dnsboost.conf ]] && _LS_PORT="5302"
    _LS_OK=0
    for _i in 1 2; do
        if ss -uln 2>/dev/null | grep -q ":$_LS_PORT "; then
            _LS_OK=1
            break
        fi
        sleep 2
        systemctl restart slowdns >/dev/null 2>&1 || true
    done
    if ((_LS_OK == 0)); then
        warn "SlowDNS is not listening on UDP $_LS_PORT after 2 attempts — check 'systemctl status slowdns'."
        exit 1
    fi
else
    err "dnstt-server binary is missing — SlowDNS was not started."
    exit 1
fi
ok "SlowDNS installed. NS domain: $NS_DOMAIN | UDP 53 -> 5300 | Public key: /etc/vpn/dnstt.pub"
