#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/common.sh
#  Shared helpers for every installer module.
#  Sourced by setup.sh and by install/*.sh — never run directly.
# ==========================================================

COPYRIGHT_LINE="Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved."
REPO_URL="https://github.com/PacketBreaker/AutoVPN-Pro"
REPO_DIR="/root/AutoVPN-Pro"

# ---------- logging (all installer chatter goes to stderr) ----------
# IMPORTANT: setup_domain() output is captured with $(...) by callers.
# Anything printed to stdout there would corrupt the domain string
# (this corrupted the Nginx server_name in a real install). So every
# helper below logs to stderr only, and setup_domain prints the domain
# as its ONLY stdout output.
step() { printf '\033[1;38;5;99m[STEP]\033[0m %s\n' "$*" >&2; }
ok()   { printf '\033[1;38;5;48m[ OK ]\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[1;38;5;220m[WARN]\033[0m %s\n' "$*" >&2; }
err()  { printf '\033[1;38;5;203m[ERROR]\033[0m %s\n' "$*" >&2; }

# ---------- copyright protection ----------
# verify_copyright FILE — if the copyright line is missing or altered,
# restore it (prepend it) and warn. Called by setup.sh for every
# installed file. The line must never be removable.
verify_copyright() {
    local f="$1"
    [[ -f "$f" ]] || return 0
    if ! grep -qF "$COPYRIGHT_LINE" "$f" 2>/dev/null; then
        warn "Copyright notice missing or altered in $f — restoring it."
        { printf '# %s\n' "$COPYRIGHT_LINE"; cat "$f"; } > "$f.tmp" \
            && mv "$f.tmp" "$f"
    fi
}

# ---------- architecture ----------
# detect_arch -> amd64 | arm64 | armv7 (used to pick matching binaries)
detect_arch() {
    case "$(uname -m)" in
        x86_64|amd64)   echo "amd64" ;;
        aarch64|arm64)  echo "arm64" ;;
        armv7l|armv7*)  echo "armv7" ;;
        *)              echo "amd64" ;;
    esac
}

# ---------- domain ----------
# setup_domain -> prints ONLY the domain on stdout; all logs to stderr.
# Reads /root/domain if present, otherwise asks the user.
setup_domain() {
    local domain=""
    if [[ -s /root/domain ]]; then
        domain=$(tr -d '[:space:]' < /root/domain)
        step "Using saved domain: $domain"
    fi
    while [[ -z "$domain" ]]; do
        read -rp "Enter your domain: " domain >&2
        domain=$(printf '%s' "$domain" | tr -d '[:space:]')
        [[ -z "$domain" ]] && err "Domain must not be empty."
    done
    mkdir -p /etc/xray /etc/v2ray
    printf '%s\n' "$domain" > /root/domain
    printf '%s\n' "$domain" > /etc/xray/domain
    printf '%s\n' "$domain" > /etc/v2ray/domain
    printf '%s\n' "$domain" > /root/scdomain 2>/dev/null || true
    printf '%s\n' "$domain"
}

# ---------- certificate paths ----------
# cert_paths -> prints three lines: CERT_FILE, KEY_FILE, KIND
# KIND is "letsencrypt" when /etc/ssl/certs/vpn.crt exists, else "xray".
# Callers must use: read -r CERT KEY KIND < <(cert_paths) || true
# (the trailing "|| true" is REQUIRED: read returns 1 at EOF and under
# set -e that would silently kill the whole module.)
cert_paths() {
    if [[ -f /etc/ssl/certs/vpn.crt && -f /etc/ssl/private/vpn.key ]]; then
        printf '%s\n%s\n%s\n' "/etc/ssl/certs/vpn.crt" "/etc/ssl/private/vpn.key" "letsencrypt"
    else
        printf '%s\n%s\n%s\n' "/etc/xray/cert.crt" "/etc/xray/private.key" "xray"
    fi
}

# ---------- module runner ----------
# run_module NAME SCRIPT — runs an installer module, records failures,
# never aborts the whole install. setup.sh always installs the menu
# afterwards, even when modules failed.
FAILED_MODULES=()
run_module() {
    local name="$1" script="$2"
    step "Installing $name..."
    # Modules are always run via bash, so -f (not -x) is the right check:
    # a repo checkout may lose the exec bit and -x would skip every module.
    if [[ -f "$script" ]]; then
        if bash "$script"; then
            ok "$name installed."
        else
            warn "$name failed; continuing with the rest of the install."
            FAILED_MODULES+=("$name")
        fi
    else
        warn "Module script $script not found; skipping $name."
        FAILED_MODULES+=("$name")
    fi
}

# ---------- safe download ----------
# download URL DEST — curl with retries; returns 1 on failure, never exits.
download() {
    local url="$1" dest="$2"
    curl -fsSL --retry 2 --max-time 60 -o "$dest" "$url" 2>/dev/null
}

# ---------- service helper ----------
enable_service() {  # enable_service NAME
    systemctl daemon-reload 2>/dev/null || true
    systemctl enable "$1" >/dev/null 2>&1 || warn "Could not enable $1."
    systemctl restart "$1" >/dev/null 2>&1 || warn "Could not start $1."
    if systemctl is-active --quiet "$1" 2>/dev/null; then
        ok "Service $1 is active."
    else
        warn "Service $1 is not active — check 'systemctl status $1'."
    fi
}
