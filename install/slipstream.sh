#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - install/slipstream.sh
#  Installs Slipstream (Mygod/slipstream-rust): a QUIC-over-DNS
#  tunnel, ~5x faster than classic DNSTT per the upstream
#  benchmarks. It is a THIRD DNS tunnel next to the two DNSTT
#  ones — it does not replace or stop them.
#
#  What it adds (nothing existing is removed or moved):
#    * slipstream-server (prebuilt binary, Mygod/slipstream-rust
#      v0.1.1, arm64/amd64) on 127.0.0.1:5303, NS domain
#      slip.<base-domain>, own TLS cert + key + reset-seed,
#      forwarding to the Xray SOCKS inbound on 127.0.0.1:10808
#      (localhost only, same one slowdns2 uses).
#    * A third branch in the DNS router: *.slip.<base> goes to
#      the slipstream server. The old (dns. -> SSH) and new
#      (v2dns. -> V2Ray) branches are untouched; the iptables
#      REDIRECT (UDP 53 -> 5300) is NOT changed.
#    * Roll back with slipstream/rollback.sh (stops slipstream
#      and removes the router branch; the old paths keep working).
#
#  Slipstream needs no public key: the client only needs the
#  tunnel domain (QUIC/TLS 1.3 inside the tunnel). The server
#  cert is self-signed — the client does not verify it against
#  a public CA (use --cert to pin it if wanted).
#
#  Non-interactive by design: the NS domain defaults to
#  slip.<base-domain> and is saved in /etc/vpn/slipstream.conf,
#  so an update never prompts. The user only has to add the NS
#  record at the DNS provider (printed at the end).
#
#  NOTE: Slipstream is a NEW upstream (Mygod/slipstream-rust),
#  not from the old AutoscriptXRAY repo — the user approved it
#  (2026-12-03), same as Hysteria2/AnyTLS/Juicity before it.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"
installer_begin "xray slipstream dns-router" \
    /etc/xray/config.json \
    /usr/local/bin/slipstream-server \
    /etc/vpn/slipstream/cert.pem \
    /etc/vpn/slipstream/key.pem \
    /etc/vpn/slipstream/reset-seed \
    /etc/vpn/slipstream.conf \
    /usr/local/bin/dns-router.py \
    /etc/systemd/system/slipstream.service \
    /etc/systemd/system/dns-router.service || exit 1

step "Installing Slipstream (QUIC over DNS, third DNS tunnel)..."

# ---------- preconditions: fail BEFORE touching the old paths ----------
command -v curl >/dev/null 2>&1 || {
    err "curl is missing."
    exit 1
}
command -v openssl >/dev/null 2>&1 || {
    err "openssl is missing."
    exit 1
}
command -v jq >/dev/null 2>&1 || {
    err "jq is missing."
    exit 1
}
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
SLIP_DOMAIN="slip.$BASE_DOMAIN"
if [[ -s /etc/vpn/slipstream.conf ]]; then
    SAVED=$(grep -oP '^SLIPSTREAM_NS_DOMAIN="\K[^"]+' /etc/vpn/slipstream.conf 2>/dev/null || true)
    [[ -n "$SAVED" ]] && SLIP_DOMAIN="$SAVED"
fi
SLIP_DOMAIN=$(normalize_domain "$SLIP_DOMAIN")
valid_domain "$SLIP_DOMAIN" || {
    err "Invalid Slipstream tunnel domain. Repair slipstream.conf before reinstalling."
    exit 1
}
# The router routes by QNAME suffix: a domain another tunnel already
# answers for (or one nested under it) would go to the wrong backend.
if SLIP_CONFLICT=$(ns_domain_conflict "$SLIP_DOMAIN" /etc/vpn/slipstream.conf); then
    err "Slipstream domain $SLIP_DOMAIN is already used by ${SLIP_CONFLICT%% *} (${SLIP_CONFLICT#* }) - each DNS tunnel needs its own NS domain."
    exit 1
fi
step "Slipstream NS domain : $SLIP_DOMAIN"
warn "Slipstream needs an NS record at your DNS provider: $SLIP_DOMAIN NS -> $DOMAIN — without it, no client can reach the tunnel."

# ---------- binary (prebuilt, arch-aware) ----------
ARCH="$(detect_arch)"
BIN_URL=""
BIN_SHA_URL=""
TARBALL=""
case "$ARCH" in
    arm64)
        TARBALL="slipstream-linux-arm64.tar.gz"
        BIN_URL="https://github.com/Mygod/slipstream-rust/releases/download/v0.1.1/slipstream-linux-arm64.tar.gz"
        BIN_SHA_URL="https://github.com/Mygod/slipstream-rust/releases/download/v0.1.1/slipstream-linux-arm64.sha256"
        FALLBACK_URL="https://github.com/AliRezaBeigy/slipstream-rust-deploy/releases/latest/download/slipstream-server-linux-arm64"
        ;;
    amd64)
        TARBALL="slipstream-linux-x86_64.tar.gz"
        BIN_URL="https://github.com/Mygod/slipstream-rust/releases/download/v0.1.1/slipstream-linux-x86_64.tar.gz"
        BIN_SHA_URL="https://github.com/Mygod/slipstream-rust/releases/download/v0.1.1/slipstream-linux-x86_64.sha256"
        FALLBACK_URL="https://github.com/AliRezaBeigy/slipstream-rust-deploy/releases/latest/download/slipstream-server-linux-amd64"
        ;;
    *)
        warn "Slipstream has no prebuilt binary for arch '$ARCH' (only amd64/arm64) — skipping it on this server."
        exit 3
        ;;
esac
if [[ ! -x /usr/local/bin/slipstream-server ]]; then
    TMPD=$(mktemp -d)
    GOT_BIN=0
    if curl -fsSL -o "$TMPD/$TARBALL" "$BIN_URL" 2>/dev/null; then
        # v2.47: a checksum failure is FATAL. Never install an
        # unverified tarball — a mismatched or unverifiable download
        # aborts the install instead of being installed anyway.
        if ! curl -fsSL -o "$TMPD/slip.sha256" "$BIN_SHA_URL" 2>/dev/null; then
            err "Could not download the Slipstream checksum file — refusing to install an unverified tarball."
            rm -rf "$TMPD"
            exit 1
        fi
        if ! (cd "$TMPD" && sha256sum -c slip.sha256 >/dev/null 2>&1); then
            err "Slipstream checksum MISMATCH — the downloaded tarball does not match the published checksum. Refusing to install it."
            rm -rf "$TMPD"
            exit 1
        fi
        step "Slipstream checksum OK (upstream .sha256)."
        verify_sha256 "$TMPD/$TARBALL" "slipstream-$ARCH" ||
            {
                err "Slipstream tarball failed the pinned SHA-256 check."
                rm -rf "$TMPD"
                exit 1
            }
        if tar -xzf "$TMPD/$TARBALL" -C "$TMPD" 2>/dev/null; then
            BIN_SRC=$(find "$TMPD" -name "slipstream-server" -type f 2>/dev/null | head -1)
            if [[ -n "$BIN_SRC" ]]; then
                install_binary "$BIN_SRC" /usr/local/bin/slipstream-server || exit 1
                GOT_BIN=1
            fi
        fi
    fi
    if [[ "$GOT_BIN" != "1" ]]; then
        # Fallback only when the OFFICIAL download itself failed (not
        # on a checksum failure — that path already exited above).
        # The fallback build has no published checksum, so it is
        # unverified: say so loudly (v2.47).
        warn "Official release download failed — trying the fallback build (UNVERIFIED: no checksum exists for it)."
        if curl -fsSL -o /usr/local/bin/slipstream-server "$FALLBACK_URL" 2>/dev/null; then
            chmod 755 /usr/local/bin/slipstream-server || exit 1
            GOT_BIN=1
        fi
    fi
    rm -rf "$TMPD"
    [[ "$GOT_BIN" == "1" ]] || {
        err "Could not download slipstream-server for $ARCH."
        exit 1
    }
fi
# slipstream-server has no --version flag (it errors with
# "unexpected argument '--version' found") — --help is the smoke check.
/usr/local/bin/slipstream-server --help >/dev/null 2>&1 ||
    warn "slipstream-server does not run — check the binary for $ARCH."
step "slipstream-server installed: $(/usr/local/bin/slipstream-server --help 2>&1 | head -1 || echo unknown)"

# ---------- TLS cert + key + reset-seed (self-signed is fine) ----------
mkdir -p /etc/vpn/slipstream || exit 1
if [[ ! -f /etc/vpn/slipstream/cert.pem || ! -f /etc/vpn/slipstream/key.pem ]]; then
    openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout /etc/vpn/slipstream/key.pem \
        -out /etc/vpn/slipstream/cert.pem -days 3650 \
        -subj "/CN=slipstream" >/dev/null 2>&1 ||
        {
            err "Slipstream cert generation failed."
            exit 1
        }
    chmod 600 /etc/vpn/slipstream/key.pem /etc/vpn/slipstream/cert.pem || exit 1
fi
if [[ ! -f /etc/vpn/slipstream/reset-seed ]]; then
    # v2.52: xxd is not guaranteed present (an empty seed file was
    # never checked). Generate with od and fail loudly on an empty
    # result instead of starting with a broken seed.
    head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n' >/etc/vpn/slipstream/reset-seed
    [[ -s /etc/vpn/slipstream/reset-seed ]] ||
        {
            err "Failed to generate the Slipstream reset-seed (empty file)."
            rm -f /etc/vpn/slipstream/reset-seed
            exit 1
        }
    chmod 600 /etc/vpn/slipstream/reset-seed || exit 1
fi

# ---------- config ----------
cat >/etc/vpn/slipstream.conf <<EOF || exit 1
# 2026//ddftwb
SLIPSTREAM_NS_DOMAIN="$SLIP_DOMAIN"
SLIPSTREAM_PORT="5303"
SLIPSTREAM_TARGET="127.0.0.1:10808"
SLIPSTREAM_CERT="/etc/vpn/slipstream/cert.pem"
SLIPSTREAM_KEY="/etc/vpn/slipstream/key.pem"
SLIPSTREAM_RESET_SEED="/etc/vpn/slipstream/reset-seed"
EOF
chmod 600 /etc/vpn/slipstream.conf || exit 1

# ---------- Xray SOCKS inbound (localhost only, no auth) ----------
# Added by DNS Boost already on most servers; if it is missing (a
# server without DNS Boost), add it the same safe way — targeted jq
# append, never a template overwrite (v2.32 lesson).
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
            err "Could not add the Xray SOCKS inbound — Slipstream cannot start without it."
            exit 1
        fi
    fi
else
    err "No Xray config found — the SOCKS inbound was not added."
    exit 1
fi

# ---------- service ----------
cat >/etc/systemd/system/slipstream.service <<EOF || exit 1
# 2026//ddftwb
[Unit]
Description=Slipstream (QUIC over DNS) server - third DNS tunnel (V2Ray/SOCKS)
After=network.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/slipstream-server --dns-listen-host 127.0.0.1 --dns-listen-port 5303 --target-address 127.0.0.1:10808 --domain $SLIP_DOMAIN --cert /etc/vpn/slipstream/cert.pem --key /etc/vpn/slipstream/key.pem --reset-seed /etc/vpn/slipstream/reset-seed
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
chmod 644 /etc/systemd/system/slipstream.service || exit 1

# ---------- add the slip branch to the DNS router ----------
# The router unit is owned by install/dnsboost.sh; add the slip args
# to its ExecStart (idempotent — only when they are not there yet) so
# *.slip.<base> queries reach the new server. The old and new
# branches are untouched.
# CRITICAL: the router binary the service runs lives in
# /usr/local/bin/, NOT in /etc/autoscriptvpn/. The new args only
# work with the Slipstream-aware dns-router.py, so copy it first —
# otherwise the router crash-loops on "unrecognized arguments"
# and ALL DNS tunnels go down (this happened on the first v2.37
# deploy, 2026-12-03 — the router was down until the binary was
# copied by hand).
if [[ -f "$ROUTER_SRC" ]]; then
    if ! cmp -s "$ROUTER_SRC" /usr/local/bin/dns-router.py 2>/dev/null; then
        cp -f "$ROUTER_SRC" /usr/local/bin/dns-router.py || exit 1
        chmod 755 /usr/local/bin/dns-router.py || exit 1
        step "Router binary updated to the Slipstream-aware version."
    fi
fi
if [[ -f /etc/systemd/system/dns-router.service ]]; then
    if ! grep -q -- "--slip-domain" /etc/systemd/system/dns-router.service 2>/dev/null; then
        sed -i -E "s|(ExecStart=/usr/bin/python3 /usr/local/bin/dns-router.py.*)|\1 --slip-domain $SLIP_DOMAIN --slip-backend 127.0.0.1:5303|" \
            /etc/systemd/system/dns-router.service || exit 1
        # v2.52: the old sed was unchecked — a failed edit left the
        # router without the slip branch while the module reported
        # success. Verify the branch landed before continuing.
        grep -q -- "--slip-domain" /etc/systemd/system/dns-router.service ||
            {
                err "Failed to add the Slipstream branch (--slip-domain) to dns-router.service — the tunnel would have no queries routed to it."
                exit 1
            }
        chmod 644 /etc/systemd/system/dns-router.service || exit 1
        step "Slipstream branch added to the DNS router ($SLIP_DOMAIN -> 127.0.0.1:5303)."
    fi
else
    # v2.52: this used to only warn — but without the router the
    # tunnel starts on 5303 with nothing routing queries to it, so
    # the module must fail instead of reporting success.
    err "dns-router.service not found — the router was not updated. Run install/dnsboost.sh first."
    exit 1
fi

# ---------- start everything (slipstream first, router last) ----------
enable_service slipstream || exit 1
systemctl restart dns-router 2>/dev/null || {
    err "DNS router restart failed."
    exit 1
}

# ---------- verify ----------
echo ""
step "Slipstream status:"
SLIP_UP=0
for _i in 1 2 3 4 5 6 7 8 9 10; do
    if ss -uln 2>/dev/null | grep -q ":5303 "; then
        SLIP_UP=1
        break
    fi
    sleep 1
done
if [[ "$SLIP_UP" == "1" ]]; then
    ok "slipstream-server is listening on UDP 127.0.0.1:5303."
else
    # v2.52: a dead tunnel used to only warn and the module still
    # printed "Slipstream installed." — fail instead.
    err "Port 5303 (slipstream) is NOT listening — check 'systemctl status slipstream'."
    exit 1
fi
ROUTER_UP=0
for _i in 1 2 3 4 5 6 7 8 9 10; do
    if ss -uln 2>/dev/null | grep -q ":5300 "; then
        ROUTER_UP=1
        break
    fi
    sleep 1
done
if [[ "$ROUTER_UP" == "1" ]]; then
    ok "DNS router is listening on UDP 5300 (old + new + slip branches)."
else
    err "DNS router is NOT on 5300 — the old paths may be down. Check 'systemctl status dns-router'."
    exit 1
fi
echo ""
ok "Slipstream installed."
echo "  Tunnel domain: $SLIP_DOMAIN -> V2Ray SOCKS 127.0.0.1:10808 (QUIC over DNS)"
echo "  Old tunnel   : unchanged (dns. -> SSH)"
echo "  DNS Boost    : unchanged (v2dns. -> V2Ray)"
echo "  Add this NS record at your DNS provider:"
echo "    $SLIP_DOMAIN  NS  $DOMAIN"
echo ""
warn "The tunnel needs the NS record above before any client can reach it. Test it from a phone with the Hero app or the DNSTT-Client app (domain only, no key needed)."
