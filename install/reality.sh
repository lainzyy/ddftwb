#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - install/reality.sh
#  Installs VLESS Reality (Xray REALITY inbound, TCP 8443).
#
#  What REALITY is: the server answers a TLS handshake that
#  looks exactly like the destination site (default
#  www.google.com) — no certificate of its own is presented,
#  and the SNI is the destination's, so DPI sees an ordinary
#  connection to a popular site. The client proves itself with
#  the server's X25519 public key, so only your users get in.
#
#  What it adds (nothing existing is removed or moved):
#    * /etc/vpn/reality.conf (600): the X25519 keypair, a short
#      ID, the dest and SNI. Generated once, reused forever.
#    * The "vless-reality" inbound in /etc/xray/config.json,
#      added with a targeted jq merge (never a template
#      overwrite, v2.32 lesson) and populated with the current
#      VLESS users, so every VLESS user gets Reality too.
#    * TCP 8443 needs an OCI ingress rule (it is NOT covered by
#      the all-UDP rule) — the server side needs no iptables
#      rule: INPUT is ACCEPT and the udp-custom DNAT is UDP-only.
#      Open TCP 8443 in the Oracle Cloud security list.
#
#  Idempotent: re-running it changes nothing when the keypair
#  and the inbound already exist. The private key is NEVER
#  printed and NEVER leaves /etc/vpn/reality.conf.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"
installer_begin "xray" \
    /etc/xray/config.json \
    /etc/vpn/reality.conf || exit 1

[[ $EUID -eq 0 ]] || {
    err "Run as root."
    exit 1
}
command -v xray >/dev/null 2>&1 || {
    err "Xray is not installed. Run install/xray.sh first."
    exit 1
}
command -v jq >/dev/null 2>&1 || {
    err "jq is missing."
    exit 1
}
[[ -f /etc/xray/config.json ]] || {
    err "/etc/xray/config.json not found. Run install/xray.sh first."
    exit 1
}

step "Installing VLESS Reality (TCP 8443)..."

# ---------- keypair + settings (generate once, reuse forever) ----------
# Same generation as install/xray.sh (which also writes this file
# when it substitutes the config template) — kept in sync by hand.
REALITY_DEST="www.google.com:443"
REALITY_SNI="www.google.com"
if [[ -s /etc/vpn/reality.conf ]]; then
    _rv=$(grep "^REALITY_PRIVATE_KEY=" /etc/vpn/reality.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]' | tr -d '"')
    [[ -n "$_rv" ]] && REALITY_PRIVKEY="$_rv"
    _rv=$(grep "^REALITY_PUBLIC_KEY=" /etc/vpn/reality.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]' | tr -d '"')
    [[ -n "$_rv" ]] && REALITY_PUBKEY="$_rv"
    _rv=$(grep "^REALITY_SHORT_ID=" /etc/vpn/reality.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]' | tr -d '"')
    [[ -n "$_rv" ]] && REALITY_SHORTID="$_rv"
    _rv=$(grep "^REALITY_DEST=" /etc/vpn/reality.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]' | tr -d '"')
    [[ -n "$_rv" ]] && REALITY_DEST="$_rv"
    _rv=$(grep "^REALITY_SNI=" /etc/vpn/reality.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]' | tr -d '"')
    [[ -n "$_rv" ]] && REALITY_SNI="$_rv"
fi
if [[ -z "${REALITY_PRIVKEY:-}" ]]; then
    _rk=$(xray x25519 2>/dev/null || true)
    REALITY_PRIVKEY=$(printf '%s' "$_rk" | awk -F': ' '/^PrivateKey/{print $2}' | tr -d '[:space:]')
    REALITY_PUBKEY=$(printf '%s' "$_rk" | awk '/PublicKey/{print $NF}' | tr -d '[:space:]')
    if [[ -z "${REALITY_PRIVKEY:-}" ]]; then
        REALITY_PRIVKEY=$(head -c 32 /dev/urandom | base64 -w0 | tr '+/' '-_' | tr -d '=')
        REALITY_PUBKEY=$(xray x25519 -i "$REALITY_PRIVKEY" 2>/dev/null | awk '/PublicKey/{print $NF}' | tr -d '[:space:]')
    fi
    REALITY_SHORTID=$(tr -dc 'a-f0-9' </dev/urandom | head -c 8)
    mkdir -p /etc/vpn || exit 1
    cat >/etc/vpn/reality.conf <<EOF || exit 1
# 2026//ddftwb
REALITY_PRIVATE_KEY="$REALITY_PRIVKEY"
REALITY_PUBLIC_KEY="$REALITY_PUBKEY"
REALITY_SHORT_ID="$REALITY_SHORTID"
REALITY_DEST="$REALITY_DEST"
REALITY_SNI="$REALITY_SNI"
REALITY_PORT="8443"
EOF
    chmod 600 /etc/vpn/reality.conf || exit 1
fi
if [[ -n "${REALITY_PRIVKEY:-}" && -z "${REALITY_PUBKEY:-}" ]]; then
    REALITY_PUBKEY=$(xray x25519 -i "$REALITY_PRIVKEY" 2>/dev/null | awk '/PublicKey/{print $NF}' | tr -d '[:space:]')
fi
[[ -n "${REALITY_SHORTID:-}" ]] || REALITY_SHORTID=$(tr -dc 'a-f0-9' </dev/urandom | head -c 8)
[[ -n "${REALITY_PRIVKEY:-}" ]] || {
    err "Could not generate the REALITY keypair."
    exit 1
}
step "REALITY dest       : $REALITY_DEST (SNI $REALITY_SNI)"
step "REALITY public key : ${REALITY_PUBKEY:-unknown} (give this to clients in the link, never the private key)"

# ---------- inbound (targeted jq merge, never a template overwrite) ----------
if jq -e '.inbounds[] | select(.tag=="vless-reality")' /etc/xray/config.json >/dev/null 2>&1; then
    step "VLESS Reality inbound is already in the Xray config."
else
    step "Adding the VLESS Reality inbound (TCP 8443)..."
    tmpcfg=$(mktemp /etc/xray/.inbound.XXXXXX.json) || exit 1
    _INSTALL_CLEANUP_PATHS+=("$tmpcfg")
    if jq --arg priv "$REALITY_PRIVKEY" --arg sid "$REALITY_SHORTID" \
        --arg dest "$REALITY_DEST" --arg sni "$REALITY_SNI" '
        ((.inbounds[] | select(.tag=="vless-ws-tls") | .settings.clients) // []) as $vless
        | .inbounds += [{
            "listen": "0.0.0.0", "port": 8443, "protocol": "vless",
            "settings": {"clients": $vless, "decryption": "none"},
            "streamSettings": {
              "network": "tcp", "security": "reality",
              "realitySettings": {
                "show": false, "dest": $dest, "xver": 0,
                "serverNames": [$sni], "privateKey": $priv, "shortIds": [$sid]
              }
            },
            "tag": "vless-reality"
          }]
    ' /etc/xray/config.json >"$tmpcfg" 2>/dev/null &&
        xray -test -config "$tmpcfg" >/dev/null 2>&1; then
        cp -p /etc/xray/config.json /etc/xray/config.json.bak && chmod 600 /etc/xray/config.json.bak || exit 1
        mv -f "$tmpcfg" /etc/xray/config.json || exit 1
        chmod 600 /etc/xray/config.json || exit 1
        systemctl restart xray 2>/dev/null || {
            err "Xray restart failed after adding the Reality inbound."
            exit 1
        }
        # v2.52: poll up to ~10s for Xray to come back — the old
        # immediate is-active check fired on a slow start and
        # triggered a spurious backup restore + FAILED.
        _XR_OK=0
        for _i in $(seq 1 10); do
            if systemctl is-active --quiet xray 2>/dev/null; then
                _XR_OK=1
                break
            fi
            sleep 1
        done
        if ((_XR_OK == 0)); then
            err "Xray failed to start — restoring backup."
            cp -f /etc/xray/config.json.bak /etc/xray/config.json || exit 1
            systemctl restart xray 2>/dev/null || true
            exit 1
        fi
    else
        rm -f "$tmpcfg"
        err "Could not add the VLESS Reality inbound — check the Xray config."
        exit 1
    fi
fi

# ---------- verify (poll: Xray needs a moment to bind after restart) ----------
_listening=0
for _i in $(seq 1 10); do
    if ss -tln 2>/dev/null | grep -q ":8443 "; then
        _listening=1
        break
    fi
    sleep 1
done
if [[ $_listening -eq 1 ]]; then
    ok "VLESS Reality is listening on TCP 8443."
else
    err "TCP 8443 is NOT listening after the poll — aborting. Check 'systemctl status xray' and 'xray -test -config /etc/xray/config.json'."
    exit 1
fi
echo ""
ok "VLESS Reality installed."
echo "  Port           : 8443 (TCP, dedicated — HAProxy keeps 443)"
echo "  Dest / SNI     : $REALITY_DEST / $REALITY_SNI"
echo "  Public key     : ${REALITY_PUBKEY:-unknown}"
echo "  Clients        : Hiddify / v2rayNG / NekoBox / Streisand (NOT DarkTunnel)"
echo ""
warn "Open TCP 8443 in the Oracle Cloud security list (Default Security List for vcn-20260908-1836) — it is NOT covered by the all-UDP rule. Until then Reality works only from the server itself."
warn "Reality is NOT tested from a real client yet — test it from a phone first."
