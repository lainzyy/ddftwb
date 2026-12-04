#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - tools/license-gen.sh
#  ADMIN tool: generate AutoVPN-Pro license codes (v2.50).
#
#  Run this on the ADMIN's own machine — never on a customer's
#  server, and never from inside the repo checkout. It signs a
#  license code with the admin's PRIVATE key (Ed25519). The script
#  that gets installed embeds only the PUBLIC key, so only codes
#  signed here can ever pass verification.
#
#  Usage:
#    license-gen.sh keygen [--keydir DIR]
#        Create the admin keypair (Ed25519). Private key is stored
#        chmod 600 and is NEVER printed or copied into the repo.
#    license-gen.sh pubkey [--keydir DIR]
#        Print the PUBLIC key in PEM format — copy this into
#        install/license.pub in the repo when the key is (re)created.
#    license-gen.sh gen <1|3|6|12> [--keydir DIR] [--expiry YYYY-MM-DD]
#        Generate a license code valid for the given number of
#        months. Prints the code and its expiry date. --expiry
#        overrides the duration (mainly for testing an expired code).
#    license-gen.sh list [--keydir DIR]
#        List codes this tool has issued (date, months, expiry,
#        code hash — the codes themselves are not stored).
#    license-gen.sh revoke <CODE> [--keydir DIR]
#        Record a code as revoked in the local revocation file.
#        LIMITATION (read this): verification is OFFLINE — the
#        installer only checks the signature and the expiry, it
#        never contacts the admin. A revoked code therefore still
#        installs on a server that has never seen the revocation
#        list. Revocation here is bookkeeping only; real revocation
#        needs a remote license server (see LICENSE-SYSTEM.md).
#    license-gen.sh verify <CODE> [--keydir DIR]
#        Verify a code against the keypair's public key (same check
#        the installer performs, using the public key in the repo
#        when run from a repo checkout).
#
#  Key storage (default): ~/.autovpn-license/
#    private.key  — SECRET. chmod 600. Back it up somewhere safe
#                   (encrypted USB / password manager). If it is
#                   lost, no new codes can ever be issued with the
#                   public key embedded in the script; if it leaks,
#                   anyone can forge codes and the key must be
#                   rotated (see LICENSE-SYSTEM.md).
#    public.key   — the public key (PEM). Safe to share; this is
#                   what goes into install/license.pub.
#    issued.tsv   — record of issued codes (hashes, not codes).
#    revoked.txt  — hashes of revoked codes (bookkeeping only).
#
#  Only standard tools are used: openssl (Ed25519) and python3
#  (base32 encoding). Portable: x86_64 and ARM64, Ubuntu 24.04.
# ==========================================================

set -u

KEYDIR_DEFAULT="$HOME/.autovpn-license"
KEYDIR="${AUTOVPN_LICENSE_KEYDIR:-$KEYDIR_DEFAULT}"

usage() {
    sed -n '2,45p' "$0" | sed 's/^# \?//'
    exit "${1:-0}"
}

# Parse --keydir DIR out of the arguments; remaining args in REMAIN.
REMAIN=()
parse_keydir() {
    REMAIN=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --keydir) KEYDIR="$2"; shift 2 ;;
            --keydir=*) KEYDIR="${1#--keydir=}"; shift ;;
            *) REMAIN+=("$1"); shift ;;
        esac
    done
}

privkey() { printf '%s/private.key' "$KEYDIR"; }
pubkey()  { printf '%s/public.key' "$KEYDIR"; }

ensure_keypair() {
    if [[ -f "$(privkey)" && -f "$(pubkey)" ]]; then
        return 0
    fi
    echo "No keypair found in $KEYDIR — generating a new Ed25519 keypair." >&2
    keygen
}

keygen() {
    mkdir -p "$KEYDIR"
    chmod 700 "$KEYDIR"
    if [[ -f "$(privkey)" ]]; then
        echo "A private key already exists at $(privkey) — refusing to overwrite it." >&2
        echo "If you really need a new keypair, move the old files away first (and read LICENSE-SYSTEM.md 'Rotating keys' — a new keypair invalidates every code issued with the old one)." >&2
        return 1
    fi
    openssl genpkey -algorithm ED25519 -out "$(privkey)" 2>/dev/null \
        || { echo "ERROR: openssl could not generate an Ed25519 key (needs OpenSSL 3.x, standard on Ubuntu 24.04)." >&2; return 1; }
    chmod 600 "$(privkey)"
    openssl pkey -in "$(privkey)" -pubout -out "$(pubkey)" 2>/dev/null \
        || { echo "ERROR: could not derive the public key." >&2; return 1; }
    chmod 644 "$(pubkey)"
    echo ""
    echo "Keypair created in $KEYDIR"
    echo "  private key: $(privkey)  (chmod 600 — SECRET, back it up, NEVER share it, NEVER put it in the repo)"
    echo "  public key:  $(pubkey)"
    echo ""
    echo "Next step — embed the PUBLIC key in the script (run from the repo checkout):"
    echo "  cp $(pubkey) install/license.pub"
    echo ""
}

print_pubkey() {
    ensure_keypair || return 1
    cat "$(pubkey)"
}

# build_code EXPIRY_EPOCH -> prints the AVP1- code on stdout.
build_code() {
    local expiry="$1" tmpdir payload sigfile body grouped
    tmpdir="$(mktemp -d)"
    payload="$tmpdir/payload.bin"
    sigfile="$tmpdir/sig.bin"
    python3 -c 'import struct,sys; sys.stdout.buffer.write(struct.pack(">I", int(sys.argv[1])))' "$expiry" > "$payload"
    openssl pkeyutl -sign -inkey "$(privkey)" -rawin -in "$payload" -out "$sigfile" 2>/dev/null \
        || { echo "ERROR: signing failed." >&2; rm -rf "$tmpdir"; return 1; }
    body="$(python3 -c 'import base64,sys; d=open(sys.argv[1],"rb").read()+open(sys.argv[2],"rb").read(); print(base64.b32encode(d).decode().rstrip("="))' "$payload" "$sigfile")"
    rm -rf "$tmpdir"
    grouped="$(printf '%s' "$body" | sed -E 's/(.{4})/\1-/g; s/-$//')"
    printf 'AVP1-%s\n' "$grouped"
}

cmd_gen() {
    local months="" expiry_override="" expiry now_human code code_hash
    # Parse: gen <months> [--expiry YYYY-MM-DD] (plus --keydir already stripped)
    local args=("$@")
    local i=0
    while [[ $i -lt ${#args[@]} ]]; do
        case "${args[$i]}" in
            --expiry) expiry_override="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --expiry=*) expiry_override="${args[$i]#--expiry=}"; i=$((i+1)) ;;
            *) [[ -z "$months" ]] && months="${args[$i]}"; i=$((i+1)) ;;
        esac
    done
    case "$months" in
        1|3|6|12) ;;
        *) echo "Usage: $0 gen <1|3|6|12> [--keydir DIR] [--expiry YYYY-MM-DD]" >&2; return 1 ;;
    esac
    ensure_keypair || return 1
    if [[ -n "$expiry_override" ]]; then
        expiry="$(date -d "$expiry_override" +%s 2>/dev/null)" \
            || { echo "ERROR: bad --expiry date '$expiry_override' (use YYYY-MM-DD)." >&2; return 1; }
    else
        expiry="$(date -d "+$months months" +%s)"
    fi
    code="$(build_code "$expiry")" || return 1
    now_human="$(date -d "@$expiry" '+%Y-%m-%d')"
    code_hash="$(printf '%s' "$code" | sha256sum | awk '{print $1}')"
    {
        printf '%s\t%s\t%s\t%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$months" "$now_human" "$code_hash"
    } >> "$KEYDIR/issued.tsv"
    echo ""
    echo "License code ($months month(s), expires $now_human):"
    echo ""
    echo "  $code"
    echo ""
    echo "Expiry: $now_human (Unix $expiry)"
    echo "Recorded in $KEYDIR/issued.tsv (code hash only — the code itself is not stored; keep the code above)."
    echo ""
}

cmd_list() {
    if [[ ! -f "$KEYDIR/issued.tsv" ]]; then
        echo "No codes issued yet (no $KEYDIR/issued.tsv)."
        return 0
    fi
    echo "Issued codes (code hashes only — the codes themselves are not stored):"
    printf '%-22s %-7s %-12s %s\n' "ISSUED (UTC)" "MONTHS" "EXPIRY" "CODE SHA-256"
    while IFS=$'\t' read -r issued months exp hash; do
        local mark=""
        [[ -f "$KEYDIR/revoked.txt" ]] && grep -qx "$hash" "$KEYDIR/revoked.txt" 2>/dev/null && mark="  [REVOKED — bookkeeping only, see LICENSE-SYSTEM.md]"
        printf '%-22s %-7s %-12s %s%s\n' "$issued" "$months" "$exp" "$hash" "$mark"
    done < "$KEYDIR/issued.tsv"
}

cmd_revoke() {
    local code="${1:-}" hash
    [[ -n "$code" ]] || { echo "Usage: $0 revoke <CODE> [--keydir DIR]" >&2; return 1; }
    hash="$(printf '%s' "$code" | tr -d '[:space:]-' | tr 'a-z' 'A-Z' | sha256sum | awk '{print $1}')"
    mkdir -p "$KEYDIR"
    touch "$KEYDIR/revoked.txt"
    if grep -qx "$hash" "$KEYDIR/revoked.txt" 2>/dev/null; then
        echo "That code hash is already in $KEYDIR/revoked.txt."
        return 0
    fi
    printf '%s\n' "$hash" >> "$KEYDIR/revoked.txt"
    echo "Recorded as revoked (hash $hash) in $KEYDIR/revoked.txt."
    echo "WARNING: this is bookkeeping only. Offline verification cannot know about it — a revoked code still installs until its expiry date. For real revocation you need a remote license server (see LICENSE-SYSTEM.md)."
}

cmd_verify() {
    local code="${1:-}"
    [[ -n "$code" ]] || { echo "Usage: $0 verify <CODE> [--keydir DIR]" >&2; return 1; }
    ensure_keypair || return 1
    # Verify with the same code the installer uses, but against this
    # keydir's public key. Prefer the repo's embedded key when this
    # script is run from a repo checkout, so the check is end-to-end.
    local script_dir repo_pub=""
    script_dir="$(cd "$(dirname "$0")/.." && pwd 2>/dev/null || echo "")"
    [[ -f "$script_dir/install/license.pub" ]] && repo_pub="$script_dir/install/license.pub"
    local verify_script="$script_dir/install/license.sh"
    if [[ ! -f "$verify_script" ]]; then
        echo "ERROR: install/license.sh not found next to this tool (expected at $verify_script)." >&2
        return 1
    fi
    if [[ -n "$repo_pub" ]]; then
        LICENSE_PUB_KEY="$repo_pub" bash -c 'source "$0"; license_verify "$1"' "$verify_script" "$code"
    else
        LICENSE_PUB_KEY="$(pubkey)" bash -c 'source "$0"; license_verify "$1"' "$verify_script" "$code"
    fi
}

main() {
    local cmd="${1:-}"
    shift || true
    case "$cmd" in
        keygen)  parse_keydir "$@"; keygen ;;
        pubkey)  parse_keydir "$@"; print_pubkey ;;
        gen)     parse_keydir "$@"; cmd_gen "${REMAIN[@]}" ;;
        list)    parse_keydir "$@"; cmd_list ;;
        revoke)  parse_keydir "$@"; cmd_revoke "${REMAIN[@]}" ;;
        verify)  parse_keydir "$@"; cmd_verify "${REMAIN[@]}" ;;
        --help|-h|"") usage 0 ;;
        *) echo "Unknown command: $cmd" >&2; usage 1 ;;
    esac
}

main "$@"
