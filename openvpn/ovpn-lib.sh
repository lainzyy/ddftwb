#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - openvpn/ovpn-lib.sh
#  Shared helpers for the OpenVPN account scripts
#  (add/del/list/renew/show). Sourced, never run directly.
#
#  Paths (set by install/openvpn.sh — do NOT change here):
#    PKI          /etc/openvpn/easy-rsa  (easyrsa binary + pki/)
#    Server files /etc/openvpn/server/   (ca.crt, server.crt/key,
#                 dh.pem, ta.key, server.conf, crl.pem)
#    Template     /etc/openvpn/client-template/client.ovpn
#    Accounts     /root/accounts/<user>.ovpn
#  The server config and CA are never touched by these helpers:
#  only per-client certificates are built, revoked and bundled.
#
#  v2.50 fixes (account creation failed on a real server even
#  though the service was up):
#  * The service only needs /etc/openvpn/server/*, so it can be
#    ONLINE while the easy-rsa PKI that mints client certificates
#    is missing — add then failed every time with a generic "not
#    installed". ovpn_pki_status() now says exactly which piece is
#    missing, and ovpn_repair_pki() rebuilds the PKI (interactive,
#    confirmed — a rebuild creates a new CA, so every existing
#    client needs a new .ovpn file).
#  * easy-rsa 3.1 writes the issued certificate with its human
#    readable text dump in front of the PEM block (openssl ca
#    -text). The bundle now embeds pure PEM only.
#  * ovpn_build_bundle() verifies the finished .ovpn (all four
#    inline blocks, remote line, embedded cert/key parse) and the
#    .ovpn carries a short "how to connect" header.
#  * ovpn_revoke() returns 2 when the cert IS revoked and the CRL
#    IS installed but the service did not restart — callers must
#    not treat that as "nothing was revoked".
#  Telegram: @PacketBreaker
# ==========================================================

OVPN_EASYRSA_DIR="/etc/openvpn/easy-rsa"
OVPN_PKI="$OVPN_EASYRSA_DIR/pki"
OVPN_SERVER_DIR="/etc/openvpn/server"
OVPN_TEMPLATE="/etc/openvpn/client-template/client.ovpn"
OVPN_ACCOUNTS_DIR="/root/accounts"

# ovpn_installed -> 0 when OpenVPN + its PKI exist on this server.
ovpn_installed() {
    [[ -x "$OVPN_EASYRSA_DIR/easyrsa" && -f "$OVPN_PKI/ca.crt" \
        && -f "$OVPN_SERVER_DIR/server.conf" ]]
}

# ovpn_pki_status -> 0 when every piece account creation needs is
# present, 1 otherwise. Prints one line per missing piece so the
# user sees exactly what is wrong instead of "not installed".
# A server can be ONLINE while the PKI is gone: the service only
# reads /etc/openvpn/server/*, but minting a client certificate
# needs the easy-rsa PKI — that is the "service works but no
# account can be created" state.
ovpn_pki_status() {
    local missing=0
    [[ -x "$OVPN_EASYRSA_DIR/easyrsa" ]] \
        || { echo "  [missing] easy-rsa script: $OVPN_EASYRSA_DIR/easyrsa"; missing=1; }
    [[ -f "$OVPN_PKI/ca.crt" ]] \
        || { echo "  [missing] CA certificate: $OVPN_PKI/ca.crt (the PKI was never built, or it was deleted)"; missing=1; }
    [[ -f "$OVPN_SERVER_DIR/server.conf" ]] \
        || { echo "  [missing] server config: $OVPN_SERVER_DIR/server.conf"; missing=1; }
    [[ -f "$OVPN_SERVER_DIR/ta.key" ]] \
        || { echo "  [missing] tls-auth key: $OVPN_SERVER_DIR/ta.key"; missing=1; }
    if [[ ! -f "$OVPN_TEMPLATE" ]]; then
        echo "  [notice] client template missing: $OVPN_TEMPLATE (a built-in minimal config is used instead)"
    fi
    # A PKI built somewhere else (e.g. by hand) cannot be used from
    # here — mention it so the admin is not left guessing.
    if [[ "$missing" == "1" && -f /etc/openvpn/server/easy-rsa/pki/ca.crt ]]; then
        echo "  [hint] a PKI exists at /etc/openvpn/server/easy-rsa/pki/ — this project uses $OVPN_PKI instead."
    fi
    [[ "$missing" == "0" ]]
}

# ovpn_domain -> the domain clients connect to (fallback: public IP).
ovpn_domain() {
    local d=""
    d=$(cat /etc/xray/domain 2>/dev/null | tr -d '[:space:]')
    [[ -n "$d" ]] || d=$(cat /root/domain 2>/dev/null | tr -d '[:space:]')
    [[ -n "$d" ]] || d=$(get_public_ip 2>/dev/null)
    # get_public_ip prints "N/A" when it cannot reach any IP service —
    # that is not a usable remote address.
    [[ "$d" == "N/A" ]] && d=""
    printf '%s' "$d"
}

# ovpn_cert_exists USER -> 0 when a client cert (or pending request)
# for this user already exists in the PKI.
ovpn_cert_exists() {
    [[ -f "$OVPN_PKI/issued/$1.crt" || -f "$OVPN_PKI/reqs/$1.req" ]]
}

# ovpn_restart -> 0 when openvpn-server@server is active (and
# listening on UDP 1194 when ss can see it), 1 otherwise. Retries
# the restart: a single restart can lose a race with a process
# still releasing :1194 (same class as the HAProxy start race).
ovpn_restart() {
    local i
    for i in 1 2 3; do
        systemctl restart openvpn-server@server 2>/dev/null || true
        sleep 2
        if systemctl is-active --quiet openvpn-server@server 2>/dev/null; then
            if command -v ss >/dev/null 2>&1; then
                ss -uln 2>/dev/null | grep -q ':1194 ' && return 0
            else
                return 0
            fi
        fi
    done
    return 1
}

# ovpn_verify_bundle FILE -> 0 when the bundle is a complete,
# parseable client config, 1 otherwise (prints the reason).
ovpn_verify_bundle() {
    local file="$1" tmpdir="" cert="" key="" ca="" _b
    [[ -s "$file" ]] || { echo "Bundle is missing or empty: $file" >&2; return 1; }
    for _b in ca cert key tls-auth; do
        grep -q "^<$_b>$" "$file" || { echo "Bundle is missing the <$_b> block." >&2; return 1; }
        grep -q "^</$_b>$" "$file" || { echo "Bundle has an unclosed <$_b> block." >&2; return 1; }
    done
    grep -q '^remote [^ ]* 1194$' "$file" || { echo "Bundle has no usable 'remote ... 1194' line." >&2; return 1; }
    # Fail closed: without openssl the embedded cert/key cannot be
    # verified, so the bundle must not be accepted unchecked.
    command -v openssl >/dev/null 2>&1 || { echo "openssl is not installed — cannot verify the bundle." >&2; return 1; }
    tmpdir=$(mktemp -d 2>/dev/null) || { echo "Cannot create a temporary directory — cannot verify the bundle." >&2; return 1; }
    cert="$tmpdir/cert.pem"; key="$tmpdir/key.pem"; ca="$tmpdir/ca.pem"
    awk '/^<cert>$/{f=1;next}/^<\/cert>$/{f=0}f' "$file" > "$cert"
    awk '/^<key>$/{f=1;next}/^<\/key>$/{f=0}f' "$file" > "$key"
    awk '/^<ca>$/{f=1;next}/^<\/ca>$/{f=0}f' "$file" > "$ca"
    openssl x509 -in "$cert" -noout -subject </dev/null >/dev/null 2>&1 \
        || { echo "Bundle: the embedded client certificate does not parse." >&2; rm -rf "$tmpdir"; return 1; }
    openssl x509 -in "$ca" -noout -subject </dev/null >/dev/null 2>&1 \
        || { echo "Bundle: the embedded CA certificate does not parse." >&2; rm -rf "$tmpdir"; return 1; }
    openssl pkey -in "$key" -noout </dev/null >/dev/null 2>&1 \
        || { echo "Bundle: the embedded client key does not parse." >&2; rm -rf "$tmpdir"; return 1; }
    rm -rf "$tmpdir"
    return 0
}

# ovpn_build_bundle USER [DOMAIN] -> writes /root/accounts/<user>.ovpn.
# Base is the client template (remote line refreshed to the current
# domain), then the CA, client cert/key and tls-auth key are embedded
# inline, so the single .ovpn file is all the client needs.
# Returns 0 on success, 1 when a required file is missing or the
# finished bundle fails verification (the bad file is removed).
ovpn_build_bundle() {
    local user="$1" domain="${2:-}" out="$OVPN_ACCOUNTS_DIR/$1.ovpn"
    local ca_cert="$OVPN_SERVER_DIR/ca.crt"
    local client_cert="$OVPN_PKI/issued/$user.crt"
    local client_key="$OVPN_PKI/private/$user.key"
    local ta_key="$OVPN_SERVER_DIR/ta.key"
    local tmpdir="" ca_pem="" cert_pem=""

    [[ -f "$client_cert" ]] || { echo "Client certificate not found: $client_cert" >&2; return 1; }
    [[ -f "$client_key" ]]   || { echo "Client key not found: $client_key" >&2; return 1; }
    [[ -f "$ca_cert" ]]      || ca_cert="$OVPN_PKI/ca.crt"
    [[ -f "$ca_cert" ]]      || { echo "CA certificate not found." >&2; return 1; }
    [[ -f "$ta_key" ]]       || ta_key="$OVPN_EASYRSA_DIR/ta.key"
    [[ -f "$ta_key" ]]       || { echo "TLS-auth key not found." >&2; return 1; }
    [[ -n "$domain" ]]       || domain=$(ovpn_domain)
    [[ -n "$domain" ]]       || { echo "No domain or public IP found for the remote line." >&2; return 1; }
    [[ "$domain" == "N/A" ]] && { echo "No domain or public IP found for the remote line." >&2; return 1; }

    # v3: the accounts directory holds .ovpn bundles (inline private
    # keys) and plaintext-password account files — it must be 700.
    mkdir -p "$OVPN_ACCOUNTS_DIR"
    chmod 700 "$OVPN_ACCOUNTS_DIR" 2>/dev/null || true

    # easy-rsa 3.1 writes the issued certificate with its human
    # readable text dump in front of the PEM block (openssl ca
    # -text). OpenVPN core tolerates the dump, but it is not a valid
    # PEM file and stricter clients/importers reject it — strip both
    # the CA and the client certificate down to pure PEM. openssl is
    # always present when easy-rsa works; if the strip fails, fall
    # back to the file as-is and let the verification below decide.
    tmpdir=$(mktemp -d 2>/dev/null) || tmpdir=""
    ca_pem="$ca_cert"; cert_pem="$client_cert"
    if [[ -n "$tmpdir" ]] && command -v openssl >/dev/null 2>&1; then
        if openssl x509 -in "$ca_cert" -out "$tmpdir/ca.pem" 2>/dev/null; then ca_pem="$tmpdir/ca.pem"; fi
        if openssl x509 -in "$client_cert" -out "$tmpdir/cert.pem" 2>/dev/null; then cert_pem="$tmpdir/cert.pem"; fi
    fi

    # Header: how to connect (also shown on screen by add-openvpn.sh).
    {
        printf '# OpenVPN config — AutoVPN-Pro\n'
        printf '# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved. Telegram: @PacketBreaker\n'
        printf '#\n'
        printf '# HOW TO CONNECT:\n'
        printf '# 1. Install "OpenVPN Connect" (iOS / Android / Windows / macOS) or "OpenVPN for Android".\n'
        printf '# 2. Copy this file to your phone or computer and open it in the app\n'
        printf '#    (Import / Import Profile from File).\n'
        printf '# 3. Tap Connect. Server: %s (UDP port 1194).\n' "$domain"
        printf '# 4. Keep this file private — it is your personal login. Do not share it.\n'
        printf '#\n'
    } > "$out" || { echo "Failed to write $out." >&2; [[ -n "$tmpdir" ]] && rm -rf "$tmpdir"; return 1; }

    # Base config: the template when present, otherwise a minimal
    # client config matching server.conf (UDP 1194, AES-256-GCM,
    # SHA256, tls-auth key-direction 1).
    if [[ -f "$OVPN_TEMPLATE" ]]; then
        grep -v '^[[:space:]]*remote[[:space:]]' "$OVPN_TEMPLATE" >> "$out" \
            || { echo "Failed to write $out." >&2; [[ -n "$tmpdir" ]] && rm -rf "$tmpdir"; return 1; }
    else
        cat >> "$out" <<EOF
client
dev tun
proto udp
resolv-retry infinite
nobind
persist-key
persist-tun
remote-cert-tls server
cipher AES-256-GCM
auth SHA256
key-direction 1
verb 3
EOF
    fi
    printf 'remote %s 1194\n' "$domain" >> "$out"

    {
        printf '<ca>\n'
        cat "$ca_pem"
        printf '</ca>\n'
        printf '<cert>\n'
        cat "$cert_pem"
        printf '</cert>\n'
        printf '<key>\n'
        cat "$client_key"
        printf '</key>\n'
        printf '<tls-auth>\n'
        cat "$ta_key"
        printf '</tls-auth>\n'
    } >> "$out" || { echo "Failed to write $out." >&2; [[ -n "$tmpdir" ]] && rm -rf "$tmpdir"; return 1; }
    chmod 600 "$out"

    # Verify the finished bundle before anyone reports success: it
    # must be non-empty, hold all four inline blocks with real PEM
    # in them, and the embedded cert/key must parse.
    if ! ovpn_verify_bundle "$out"; then
        echo "The .ovpn file failed verification and was removed." >&2
        rm -f "$out"
        [[ -n "$tmpdir" ]] && rm -rf "$tmpdir"
        return 1
    fi
    [[ -n "$tmpdir" ]] && rm -rf "$tmpdir"
    return 0
}

# ovpn_revoke USER -> revokes the client cert and regenerates the
# CRL into /etc/openvpn/server/crl.pem, enabling crl-verify in
# server.conf (appended once) so the revoked cert is actually
# rejected, then restarts OpenVPN.
# Returns 0 on success, 1 when the revoke or CRL step failed, 2
# when the cert IS revoked and the CRL IS installed but the service
# did not restart (the account is dead — only the restart needs
# attention; callers must NOT report "nothing was revoked").
# No-op (0) when the user has no certificate in the PKI.
ovpn_revoke() {
    local user="$1"
    ovpn_cert_exists "$user" || return 0
    cd "$OVPN_EASYRSA_DIR" || return 1
    # NOTE: do NOT export EASYRSA_BATCH — easy-rsa 3.1.7 treats an
    # option set both via environment and --batch as an "Option
    # conflict" (same rule as install/openvpn.sh).
    ./easyrsa --batch revoke "$user" >/dev/null 2>&1 \
        || echo "Warning: easyrsa revoke reported a failure for $user — continuing with the CRL rebuild." >&2
    ./easyrsa --batch gen-crl >/dev/null 2>&1 \
        || { echo "Failed to regenerate the CRL." >&2; return 1; }
    [[ -f "$OVPN_PKI/crl.pem" ]] || { echo "CRL not found after gen-crl." >&2; return 1; }
    cp -f "$OVPN_PKI/crl.pem" "$OVPN_SERVER_DIR/crl.pem" \
        || { echo "Failed to install the CRL." >&2; return 1; }
    chmod 644 "$OVPN_SERVER_DIR/crl.pem"
    # Revocation only bites when the server checks the CRL.
    if ! grep -q '^crl-verify' "$OVPN_SERVER_DIR/server.conf" 2>/dev/null; then
        printf 'crl-verify crl.pem\n' >> "$OVPN_SERVER_DIR/server.conf"
    fi
    ovpn_restart || {
        echo "OpenVPN failed to restart after revocation — check 'systemctl status openvpn-server@server'." >&2
        return 2
    }
    return 0
}

# ovpn_revoke_batch USER... -> revokes every listed user, then one
# CRL rebuild and one restart for the whole batch (used by
# tools/expire-accounts.sh). Return codes match ovpn_revoke:
# 0 ok, 1 revoke/CRL failed, 2 CRL installed but restart failed.
# 0 when none of the users has a certificate (nothing to do).
ovpn_revoke_batch() {
    local user="" any=0
    for user in "$@"; do
        ovpn_cert_exists "$user" || continue
        any=1
        ( cd "$OVPN_EASYRSA_DIR" && ./easyrsa --batch revoke "$user" >/dev/null 2>&1 ) \
            || echo "Warning: easyrsa revoke failed for $user." >&2
    done
    [[ "$any" == "1" ]] || return 0
    ( cd "$OVPN_EASYRSA_DIR" && ./easyrsa --batch gen-crl >/dev/null 2>&1 ) \
        || { echo "Failed to regenerate the CRL." >&2; return 1; }
    [[ -f "$OVPN_PKI/crl.pem" ]] || { echo "CRL not found after gen-crl." >&2; return 1; }
    cp -f "$OVPN_PKI/crl.pem" "$OVPN_SERVER_DIR/crl.pem" \
        || { echo "Failed to install the CRL." >&2; return 1; }
    chmod 644 "$OVPN_SERVER_DIR/crl.pem"
    if ! grep -q '^crl-verify' "$OVPN_SERVER_DIR/server.conf" 2>/dev/null; then
        printf 'crl-verify crl.pem\n' >> "$OVPN_SERVER_DIR/server.conf"
    fi
    ovpn_restart || {
        echo "OpenVPN failed to restart after revocation — check 'systemctl status openvpn-server@server'." >&2
        return 2
    }
    return 0
}

# ovpn_ensure_crl -> 0 when /etc/openvpn/server/crl.pem exists,
# 1 when no CRL could be produced. Generates an (initially empty)
# CRL from the current PKI and installs it, and appends crl-verify
# to an EXISTING server.conf (best-effort; the installer writes the
# directive itself when it regenerates server.conf).
# v3 (AVP-123): the old installer rewrote server.conf with no
# crl-verify, so a reinstall silently re-enabled every revoked
# certificate. Call this BEFORE writing server.conf and include
# crl-verify only when it succeeds — OpenVPN refuses to start
# when crl-verify points at a missing file, so never add the
# directive without the file.
ovpn_ensure_crl() {
    [[ -x "$OVPN_EASYRSA_DIR/easyrsa" && -f "$OVPN_PKI/ca.crt" ]] || return 1
    if [[ ! -f "$OVPN_SERVER_DIR/crl.pem" ]]; then
        ( cd "$OVPN_EASYRSA_DIR" && ./easyrsa --batch gen-crl >/dev/null 2>&1 ) || return 1
        [[ -f "$OVPN_PKI/crl.pem" ]] || return 1
        cp -f "$OVPN_PKI/crl.pem" "$OVPN_SERVER_DIR/crl.pem" 2>/dev/null || return 1
        chmod 644 "$OVPN_SERVER_DIR/crl.pem" 2>/dev/null || true
    fi
    [[ -f "$OVPN_SERVER_DIR/crl.pem" ]] || return 1
    if [[ -f "$OVPN_SERVER_DIR/server.conf" ]] && ! grep -q '^crl-verify' "$OVPN_SERVER_DIR/server.conf" 2>/dev/null; then
        printf 'crl-verify crl.pem\n' >> "$OVPN_SERVER_DIR/server.conf" 2>/dev/null || true
    fi
    return 0
}

# ovpn_refresh_crl -> 0 when the CRL is fresh (or was refreshed and
# OpenVPN restarted), 1 when no refresh was possible. Quiet success
# (0) when OpenVPN is not installed, so daily sweeps stay silent on
# servers without it.
# v3 (AVP-125): easy-rsa CRLs live 180 days (EASYRSA_CRL_DAYS) and
# nothing refreshed them — once nextUpdate passed, valid clients
# were rejected while OpenVPN still showed ONLINE. Regenerates
# when 30 days or less remain (gen-crl reads the PKI index, so
# existing revocations are preserved, not wiped) and restarts
# OpenVPN so the new CRL is loaded. Called by the daily expiry
# sweep (tools/expire-accounts.sh); a refresh happens at most
# once per ~150 days.
ovpn_refresh_crl() {
    ovpn_installed || return 0
    local crl="$OVPN_SERVER_DIR/crl.pem" _next _next_epoch _now _days_left _changed=0
    if [[ ! -f "$crl" ]]; then
        ovpn_ensure_crl || { echo "Warning: could not generate the OpenVPN CRL — revocation is not enforced until a CRL exists." >&2; return 1; }
        _changed=1
    fi
    command -v openssl >/dev/null 2>&1 || return 1
    _next=$(openssl crl -in "$crl" -noout -nextupdate 2>/dev/null | sed 's/^nextUpdate=//')
    [[ -n "$_next" ]] || return 1
    _next_epoch=$(date -d "$_next" +%s 2>/dev/null) || return 1
    _now=$(date +%s)
    _days_left=$(( (_next_epoch - _now) / 86400 ))
    if (( _days_left > 30 )); then
        # Fresh CRL. If we just created it (and its crl-verify
        # line), restart once so the directive takes effect.
        if (( _changed == 1 )); then
            ovpn_restart || return 1
        fi
        return 0
    fi
    ( cd "$OVPN_EASYRSA_DIR" && ./easyrsa --batch gen-crl >/dev/null 2>&1 ) || return 1
    [[ -f "$OVPN_PKI/crl.pem" ]] || return 1
    cp -f "$OVPN_PKI/crl.pem" "$crl" 2>/dev/null || return 1
    chmod 644 "$crl" 2>/dev/null || true
    ovpn_restart || return 1
    return 0
}

# ovpn_repair_pki -> 0 when the PKI was rebuilt and OpenVPN is
# listening on UDP 1194 again, 1 otherwise.
# Rebuilds the easy-rsa PKI at the canonical path: restores the
# easy-rsa tree from /usr/share/easy-rsa when it is gone, creates
# a new CA + server certificate, reuses the existing DH params and
# tls-auth key when the server already has them (DH generation
# takes minutes on a small VPS and neither value is tied to the
# CA), and restarts the service.
#
# WARNING — callers must confirm this with the admin first: a
# rebuild creates a NEW certificate authority. The server
# certificate is re-issued and every existing OpenVPN client stops
# working until it is re-added (a new .ovpn file). The old client
# certificates cannot be revoked afterwards — the old CA is gone.
# Never call this from a non-interactive path (panel/bot).
ovpn_repair_pki() {
    local _users_dir="${USERS_DIR:-/etc/vpn/users}" _d=""
    if [[ ! -x "$OVPN_EASYRSA_DIR/easyrsa" ]]; then
        if [[ -x /usr/share/easy-rsa/easyrsa ]]; then
            echo "Restoring the easy-rsa files from /usr/share/easy-rsa/ ..."
            mkdir -p "$OVPN_EASYRSA_DIR"
            cp -r /usr/share/easy-rsa/* "$OVPN_EASYRSA_DIR/" 2>/dev/null || true
        fi
    fi
    [[ -x "$OVPN_EASYRSA_DIR/easyrsa" ]] || {
        echo "easy-rsa is not installed (no $OVPN_EASYRSA_DIR/easyrsa and no /usr/share/easy-rsa/easyrsa)." >&2
        echo "Install the OpenVPN module first (setup.sh) or run: apt install openvpn easy-rsa" >&2
        return 1
    }
    command -v openssl >/dev/null 2>&1 || { echo "openssl is not installed — cannot build a PKI." >&2; return 1; }

    if [[ -f "$OVPN_SERVER_DIR/ca.crt" ]] || [[ -n "$(ls "$_users_dir"/*.json 2>/dev/null)" ]]; then
        echo "WARNING: rebuilding the PKI creates a NEW certificate authority." >&2
        echo "The server certificate is re-issued and every existing OpenVPN client stops working" >&2
        echo "until it is re-added (a new .ovpn file). The old client certificates cannot be" >&2
        echo "revoked afterwards — the old CA is gone." >&2
    fi

    mkdir -p "$OVPN_SERVER_DIR"
    cd "$OVPN_EASYRSA_DIR" || { echo "Cannot enter $OVPN_EASYRSA_DIR." >&2; return 1; }
    [[ -f vars ]] || cp vars.example vars 2>/dev/null || true
    # NOTE: do NOT export EASYRSA_BATCH — easy-rsa 3.1.7 treats an
    # option set both via environment and --batch as an "Option
    # conflict" (same rule as install/openvpn.sh). --batch on
    # init-pki: a bare init-pki PROMPTS when a pki/ dir already
    # exists and hangs waiting for 'yes'; --batch wipes it.
    ./easyrsa --batch init-pki >/dev/null 2>&1 || { echo "Failed to initialise the PKI." >&2; return 1; }
    ./easyrsa --batch build-ca nopass >/dev/null 2>&1 \
        || { echo "Failed to build the OpenVPN CA." >&2; return 1; }
    ./easyrsa --batch build-server-full server nopass >/dev/null 2>&1 \
        || { echo "Failed to build the OpenVPN server certificate." >&2; return 1; }
    chmod 700 pki/private 2>/dev/null || true
    if [[ -f "$OVPN_SERVER_DIR/dh.pem" ]]; then
        cp -f "$OVPN_SERVER_DIR/dh.pem" pki/dh.pem 2>/dev/null || true
    fi
    if [[ ! -f pki/dh.pem ]]; then
        echo "Generating DH parameters (this takes a few minutes)..."
        ./easyrsa --batch gen-dh >/dev/null 2>&1 \
            || { echo "DH parameters generation failed." >&2; return 1; }
    fi
    if [[ -f "$OVPN_SERVER_DIR/ta.key" ]]; then
        cp -f "$OVPN_SERVER_DIR/ta.key" ta.key 2>/dev/null || true
    fi
    if [[ ! -f ta.key ]]; then
        if command -v openvpn >/dev/null 2>&1; then
            openvpn --genkey secret ta.key >/dev/null 2>&1 \
                || { echo "TLS-auth key generation failed." >&2; return 1; }
        else
            echo "openvpn is not installed — cannot generate the tls-auth key." >&2
            return 1
        fi
    fi
    cp pki/ca.crt pki/issued/server.crt pki/private/server.key \
       pki/dh.pem ta.key "$OVPN_SERVER_DIR/" 2>/dev/null \
        || { echo "Failed to copy OpenVPN certificates." >&2; return 1; }
    chmod 644 "$OVPN_SERVER_DIR/ca.crt" "$OVPN_SERVER_DIR/server.crt" "$OVPN_SERVER_DIR/dh.pem"
    chmod 600 "$OVPN_SERVER_DIR/server.key" "$OVPN_SERVER_DIR/ta.key"
    # v2.52: the old CA's CRL is still in the server dir and
    # server.conf still has crl-verify — a new-CA certificate fails
    # verification against the old CA's CRL, so the restart succeeds
    # while every client connection is rejected. Generate a fresh
    # (empty) CRL for the NEW CA and install it, like ovpn_revoke.
    ( cd "$OVPN_EASYRSA_DIR" && ./easyrsa --batch gen-crl >/dev/null 2>&1 ) \
        || { echo "Failed to generate a CRL for the new CA." >&2; return 1; }
    [[ -f "$OVPN_PKI/crl.pem" ]] || { echo "CRL not found after gen-crl." >&2; return 1; }
    cp -f "$OVPN_PKI/crl.pem" "$OVPN_SERVER_DIR/crl.pem" \
        || { echo "Failed to install the CRL." >&2; return 1; }
    chmod 644 "$OVPN_SERVER_DIR/crl.pem"
    # The client template may be gone too — recreate it from the
    # current domain so new accounts get a working remote line.
    if [[ ! -f "$OVPN_TEMPLATE" ]]; then
        mkdir -p "$(dirname "$OVPN_TEMPLATE")"
        _d=$(ovpn_domain); [[ -n "$_d" ]] || _d="autovpn-pro"
        cat > "$OVPN_TEMPLATE" <<EOF
client
dev tun
proto udp
remote $_d 1194
resolv-retry infinite
nobind
persist-key
persist-tun
remote-cert-tls server
cipher AES-256-GCM
auth SHA256
key-direction 1
verb 3
EOF
        chmod 644 "$OVPN_TEMPLATE"
    fi
    if ! ovpn_restart; then
        echo "PKI rebuilt, but OpenVPN did not restart — check 'systemctl status openvpn-server@server'." >&2
        return 1
    fi
    # A rebuild creates a new CA, so every old client certificate is
    # gone — the old records and .ovpn files only show up as
    # "NO CERT" afterwards. Offer to purge them instead of leaving
    # dead entries behind (interactive only; never from panel/bot).
    if [[ -t 0 ]]; then
        local _stale=() _f="" _u="" _purge=""
        for _f in "$_users_dir"/*.json; do
            [[ -f "$_f" ]] || continue
            _u=$(basename "$_f" .json)
            grep -q '"protocol"[[:space:]]*:[[:space:]]*"openvpn"' "$_f" 2>/dev/null || continue
            ovpn_cert_exists "$_u" && continue
            _stale+=("$_u")
        done
        if [[ ${#_stale[@]} -gt 0 ]]; then
            echo ""
            echo "These OpenVPN accounts no longer have a certificate (${#_stale[@]}): ${_stale[*]}"
            echo "Their records and .ovpn files no longer work with the new CA."
            read -rp "Delete their records and .ovpn files now? Type YES to confirm: " _purge
            if [[ "$_purge" == "YES" ]]; then
                for _u in "${_stale[@]}"; do
                    rm -f "$_users_dir/$_u.json" "$OVPN_ACCOUNTS_DIR/$_u.ovpn" "/etc/vpn/usage/$_u.json" "$_users_dir/$_u.locked"
                    echo "Deleted stale OpenVPN account: $_u"
                done
            fi
        fi
    fi
    return 0
}
