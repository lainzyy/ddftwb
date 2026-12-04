#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/license.sh
#  Offline license verification (Ed25519, v2.50).
#
#  The admin signs license codes with a PRIVATE key that is NEVER
#  in this repo and NEVER on the server. The script embeds only the
#  PUBLIC key (install/license.pub, safe to share) and verifies the
#  signature with it, then checks the expiry date. A forged code
#  (made without the private key) cannot pass verification, and no
#  network or license server is needed at install time.
#
#  Code format: AVP1-<base32 groups of 4 chars>
#    The base32 payload is 68 bytes: a 4-byte big-endian expiry
#    Unix timestamp, followed by the 64-byte Ed25519 signature
#    over those 4 expiry bytes. Base32 (RFC 4648, A-Z2-7) has no
#    ambiguous 0/1/8/9 characters, so a code survives being read
#    out loud or retyped.
#
#  Only standard tools on a fresh Ubuntu 24.04 are used: openssl
#  (Ed25519 verify) and python3 (base32 decode). No extra packages.
#
#  Sourced by setup.sh — never run directly. Standalone-safe: it
#  prints its own messages and does not depend on install/common.sh.
# ==========================================================

# Path of the embedded public key, resolved relative to this file.
license_pubkey_file() {
    if [[ -n "${LICENSE_PUB_KEY:-}" && -f "$LICENSE_PUB_KEY" ]]; then
        printf '%s\n' "$LICENSE_PUB_KEY"
        return 0
    fi
    local here
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    printf '%s\n' "$here/license.pub"
}

# Where a successfully verified license is recorded, so a resumed
# install (./setup.sh run again) does not ask for the code again.
# This is install-time state only — tools/update.sh never reads it
# and never prompts for a license.
LICENSE_RECORD_FILE="${LICENSE_RECORD_FILE:-/etc/vpn/license.conf}"

# Set by license_verify on success: expiry as Unix epoch + YYYY-MM-DD.
LICENSE_EXPIRY_EPOCH=""
LICENSE_EXPIRY_DATE=""

license_msg()  { printf '[LICENSE] %s\n' "$*" >&2; }
license_err()  { printf '[LICENSE] ERROR: %s\n' "$*" >&2; }

# license_normalize CODE -> prints the bare base32 body (no prefix,
# no dashes, no spaces, uppercase). Empty output = unusable input.
license_normalize() {
    local code="$1"
    code="$(printf '%s' "$code" | tr -d '[:space:]-' | tr 'a-z' 'A-Z')"
    code="${code#AVP1}"
    printf '%s' "$code"
}

# license_verify CODE — returns 0 when the code is genuine and not
# expired, 1 otherwise (with a clear message on stderr). On success
# sets LICENSE_EXPIRY_EPOCH / LICENSE_EXPIRY_DATE.
license_verify() {
    local code="${1:-}"
    local body tmpdir binfile payload sigfile expiry now
    LICENSE_EXPIRY_EPOCH=""
    LICENSE_EXPIRY_DATE=""

    if [[ -z "$code" ]]; then
        license_err "No license code given."
        return 1
    fi
    body="$(license_normalize "$code")"
    # 68 bytes -> 109 base32 chars (padding stripped).
    if [[ "${#body}" -ne 109 ]]; then
        license_err "License code has the wrong length (expected an AVP1- code of 109 base32 characters, got ${#body}). Check for a missing or extra character."
        return 1
    fi
    if ! printf '%s' "$body" | grep -qE '^[A-Z2-7]+$'; then
        license_err "License code contains characters outside the base32 alphabet (A-Z, 2-7)."
        return 1
    fi

    local pubkey
    pubkey="$(license_pubkey_file)"
    if [[ ! -f "$pubkey" ]]; then
        license_err "Embedded public key not found ($pubkey) — the install cannot verify a license."
        return 1
    fi
    command -v openssl >/dev/null 2>&1 || { license_err "openssl is required to verify the license but is not installed."; return 1; }
    command -v python3 >/dev/null 2>&1 || { license_err "python3 is required to verify the license but is not installed."; return 1; }

    tmpdir="$(mktemp -d)"
    binfile="$tmpdir/code.bin"
    payload="$tmpdir/payload.bin"
    sigfile="$tmpdir/sig.bin"
    # Base32-decode (re-adding the stripped padding). Failure here
    # means the code is not decodable at all.
    if ! python3 -c 'import base64,sys; s=sys.argv[1]; s += "=" * (-len(s) % 8); sys.stdout.buffer.write(base64.b32decode(s))' \
            "$body" > "$binfile" 2>/dev/null; then
        license_err "License code could not be decoded."
        rm -rf "$tmpdir"
        return 1
    fi
    if [[ "$(stat -c %s "$binfile" 2>/dev/null || echo 0)" -ne 68 ]]; then
        license_err "License code decoded to the wrong size — it is not a genuine AutoVPN-Pro code."
        rm -rf "$tmpdir"
        return 1
    fi
    head -c 4 "$binfile" > "$payload"
    tail -c 64 "$binfile" > "$sigfile"
    expiry="$(python3 -c 'import struct,sys; print(struct.unpack(">I", open(sys.argv[1],"rb").read(4))[0])' "$payload")"

    # 1) Signature: only a code signed with the admin's private key
    #    verifies against the embedded public key.
    if ! openssl pkeyutl -verify -pubin -inkey "$pubkey" -rawin \
            -in "$payload" -sigfile "$sigfile" >/dev/null 2>&1; then
        rm -rf "$tmpdir"
        license_err "Invalid license code — the signature does not match. The code was not issued by the AutoVPN-Pro admin (or it was mistyped)."
        return 1
    fi
    rm -rf "$tmpdir"
    # 2) Expiry: the signed payload itself carries the expiry, so it
    #    cannot be extended by editing the code (that breaks the sig).
    now="$(date +%s)"
    if [[ "$expiry" -le "$now" ]]; then
        LICENSE_EXPIRY_DATE="$(date -d "@$expiry" '+%Y-%m-%d' 2>/dev/null || echo "$expiry")"
        license_err "License code expired on $LICENSE_EXPIRY_DATE. Ask the admin for a new code."
        return 1
    fi
    LICENSE_EXPIRY_EPOCH="$expiry"
    LICENSE_EXPIRY_DATE="$(date -d "@$expiry" '+%Y-%m-%d' 2>/dev/null || echo "$expiry")"
    return 0
}

# license_save_record — remember a verified license so a resumed
# install does not re-prompt. Best-effort: a failure to write the
# record never fails the install (the user just gets asked again).
license_save_record() {
    local code_hash
    code_hash="$(printf '%s' "$1" | sha256sum 2>/dev/null | awk '{print $1}')"
    mkdir -p "$(dirname "$LICENSE_RECORD_FILE")" 2>/dev/null || return 0
    {
        printf '# AutoVPN-Pro license record (written by setup.sh after a successful verification).\n'
        printf '# Only the expiry and a hash of the code are stored — never the code itself.\n'
        printf 'LICENSE_EXPIRY=%s\n' "${LICENSE_EXPIRY_EPOCH:-}"
        printf 'LICENSE_EXPIRY_DATE=%s\n' "${LICENSE_EXPIRY_DATE:-}"
        printf 'LICENSE_CODE_SHA256=%s\n' "${code_hash:-}"
    } > "$LICENSE_RECORD_FILE" 2>/dev/null || return 0
    chmod 600 "$LICENSE_RECORD_FILE" 2>/dev/null || true
}

# license_saved_valid — 0 when a previous run recorded a license
# that is still unexpired; also fills LICENSE_EXPIRY_*.
license_saved_valid() {
    local saved_epoch now
    LICENSE_EXPIRY_EPOCH=""
    LICENSE_EXPIRY_DATE=""
    [[ -f "$LICENSE_RECORD_FILE" ]] || return 1
    # shellcheck disable=SC1090
    source "$LICENSE_RECORD_FILE" 2>/dev/null || return 1
    saved_epoch="${LICENSE_EXPIRY:-}"
    [[ "$saved_epoch" =~ ^[0-9]+$ ]] || return 1
    now="$(date +%s)"
    [[ "$saved_epoch" -gt "$now" ]] || return 1
    LICENSE_EXPIRY_EPOCH="$saved_epoch"
    LICENSE_EXPIRY_DATE="${LICENSE_EXPIRY_DATE:-$(date -d "@$saved_epoch" '+%Y-%m-%d' 2>/dev/null || echo "$saved_epoch")}"
    return 0
}

# license_gate [CODE_FROM_ARG] — the install-time gate used by
# setup.sh. Precedence: --license argument, AUTOVPN_LICENSE env var,
# a still-valid license recorded by a previous run, then an
# interactive prompt. Returns 0 on a valid license, 1 otherwise.
# Never prompts on a resumed run that already verified a license.
license_gate() {
    local arg_code="${1:-}"
    local code=""

    if [[ -n "$arg_code" ]]; then
        code="$arg_code"
    elif [[ -n "${AUTOVPN_LICENSE:-}" ]]; then
        code="$AUTOVPN_LICENSE"
    elif license_saved_valid; then
        license_msg "License already verified on this server — valid until $LICENSE_EXPIRY_DATE."
        return 0
    fi

    if [[ -z "$code" ]]; then
        # Interactive prompt. Read from the terminal when stdin is
        # not one (setup.sh may run with stdin redirected); in a
        # fully non-interactive run there is nowhere to ask, so fail
        # with instructions instead of hanging.
        if [[ -t 0 ]]; then
            printf 'Enter your AutoVPN-Pro license code: ' >&2
            read -r code </dev/stdin || true
        # NOTE: the </dev/tty open itself must be tested in a
        # subshell whose stderr is already redirected — on a machine
        # with no controlling terminal the open fails and the shell
        # prints the error before any 2>/dev/null on the same
        # command can apply.
        elif ( : </dev/tty ) 2>/dev/null; then
            printf 'Enter your AutoVPN-Pro license code: ' >&2
            read -r code </dev/tty || true
        else
            license_err "No license code supplied and no terminal to ask on."
            license_err "Run non-interactively with: ./setup.sh --license AVP1-XXXX-...  or  AUTOVPN_LICENSE=AVP1-XXXX-... ./setup.sh"
            return 1
        fi
        code="$(printf '%s' "$code" | tr -d '[:space:]')"
    fi

    if [[ -z "$code" ]]; then
        license_err "No license code entered. A valid license code from the AutoVPN-Pro admin is required to install."
        return 1
    fi
    if license_verify "$code"; then
        license_msg "License valid — expires $LICENSE_EXPIRY_DATE."
        license_save_record "$code"
        return 0
    fi
    license_err "Installation aborted: a valid, unexpired license code is required."
    return 1
}
