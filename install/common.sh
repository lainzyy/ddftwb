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

# ---------- live progress UI ----------
# run_with_progress LABEL CMD... — runs a long command (apt, git clone,
# a build) and shows its REAL output live on the terminal, so the user
# sees the actual operations as they happen (which package is
# downloading, what is being unpacked, ...), instead of a spinner
# label that hides everything. The command's full output is also saved
# to $INSTALL_LOG (default /root/log-install.txt). Prints ✔ LABEL (Ns)
# on success and ✗ LABEL on failure, and returns the command's exit
# code — so callers can still use `|| warn ...` after it.
# Why no spinner: the braille spinner (v2.22–v2.40) rendered as a
# garbled wall of repeated "Base packages —" lines on the user's phone
# terminal, and it hid the real progress so a slow step looked stuck.
# Streaming the real output is honest and works on any terminal.
# v2.38: apt/apt-get commands are bounded with `timeout` (15 min by
# default, AUTOVPN_APT_TIMEOUT to tune it) — a stalled mirror used
# to block apt forever with no output at all. Other commands (git
# clone, go build) are left unbounded: a slow ARM build must not be
# killed for being slow. A timeout ends with rc 124 and a clear
# [ERROR] naming the timeout.
# v2.41: apt/apt-get run with DEBIAN_FRONTEND=noninteractive, so a
# debconf prompt (iptables-persistent asking to save rules) can never
# hang the install waiting for an answer nobody can see.
# v2.42: stdin is /dev/null for every command. `timeout` runs its
# command in a background process group, and a background process that
# reads from the terminal gets SIGTTIN and stops (state T, wchan
# do_signal_stop) — that is exactly how the Base packages step stalled
# twice on a fresh Hostinger install, at "Processing triggers for
# libc-bin", with apt sitting in state T and load 0.00. With stdin
# from /dev/null no read can ever block or stop the install.
INSTALL_LOG="${INSTALL_LOG:-/root/log-install.txt}"
AUTOVPN_APT_TIMEOUT="${AUTOVPN_APT_TIMEOUT:-900}"
run_with_progress() {
    local label="$1"; shift
    local tmp start rc cmd_timeout=0
    tmp="$(mktemp)"
    start=$(date +%s)
    # Bound only apt/apt-get (see header comment). `timeout` may be
    # absent on a minimal image — then the command runs unguarded,
    # exactly as before, instead of failing outright.
    if command -v timeout >/dev/null 2>&1; then
        # v2.48: dpkg gets the same bound as apt — a direct dpkg -i
        # (Mieru, SSH) could stall forever on a broken package the
        # same way apt used to.
        case "${1:-}" in apt|apt-get|dpkg) cmd_timeout="$AUTOVPN_APT_TIMEOUT" ;; esac
    fi
    # Never let a package prompt hang the install: iptables-persistent
    # (and others) ask via debconf, and with the output hidden the
    # user could neither see nor answer the question.
    case "${1:-}" in apt|apt-get|dpkg) export DEBIAN_FRONTEND=noninteractive ;; esac
    step "$label..."
    if [[ -t 2 ]]; then
        # Interactive: stream the command's real output live and tee
        # a copy to the temp log. PIPESTATUS[0] is the command's exit
        # code (tee's is PIPESTATUS[1]). stdin is /dev/null (see the
        # v2.42 note in the header comment): a background process
        # that reads from the terminal gets SIGTTIN and stops.
        if (( cmd_timeout > 0 )); then
            timeout "$cmd_timeout" "$@" < /dev/null 2>&1 | tee "$tmp" >&2
            rc=${PIPESTATUS[0]}
        else
            "$@" < /dev/null 2>&1 | tee "$tmp" >&2
            rc=${PIPESTATUS[0]}
        fi
    else
        # Non-tty (piped / nohup): run quietly to the temp log.
        if (( cmd_timeout > 0 )); then
            timeout "$cmd_timeout" "$@" < /dev/null >"$tmp" 2>&1
        else
            "$@" < /dev/null >"$tmp" 2>&1
        fi
        rc=$?
    fi
    local elapsed=$(( $(date +%s) - start ))
    if (( rc == 0 )); then
        printf '\033[1;38;5;48m✔ %s (%ss)\033[0m\n' "$label" "$elapsed" >&2
    elif (( rc == 124 )); then
        # 124 is `timeout`'s exit code: the command was still running
        # when the limit hit, so it was stopped. Say so plainly —
        # without this the line below just reads "failed" and the
        # user retries the same stalled mirror.
        err "$label timed out after ${cmd_timeout}s — the command was still running, so it was stopped. Check the network / apt mirror and re-run; see $INSTALL_LOG."
        printf '\033[1;38;5;203m✗ %s timed out after %ss (see %s)\033[0m\n' "$label" "$cmd_timeout" "$INSTALL_LOG" >&2
    else
        printf '\033[1;38;5;203m✗ %s failed after %ss (see %s)\033[0m\n' "$label" "$elapsed" "$INSTALL_LOG" >&2
    fi
    { printf '\n===== %s =====\n' "$label"; cat "$tmp"; } >> "$INSTALL_LOG" 2>/dev/null || true
    rm -f "$tmp"
    return "$rc"
}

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
        *)              err "Unsupported architecture: $(uname -m) — AutoVPN-Pro needs x86_64, aarch64 or armv7." >&2; exit 1 ;;
    esac
}

# ---------- cloud provider ----------
# detect_cloud -> oracle | "" (empty = not a recognised cloud)
# Oracle Cloud VMs report vendor "Oracle Corporation" in DMI, so this
# needs no network access and works before any package is installed.
detect_cloud() {
    local vendor product board
    vendor=$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null || true)
    product=$(cat /sys/class/dmi/id/product_name 2>/dev/null || true)
    board=$(cat /sys/class/dmi/id/board_vendor 2>/dev/null || true)
    if [[ "$vendor" == *Oracle* || "$product" == *Oracle* || "$board" == *Oracle* ]]; then
        echo "oracle"
        return 0
    fi
    echo ""
}

# ---------- ports warning ----------
# print_ports_warning — prominent firewall/ports reminder. Shown at
# the start of setup.sh and again in the finish banner, because a
# closed cloud firewall is the #1 reason a fresh install "does not
# work" even though every service is running (found on Oracle: the
# security list must allow ALL UDP, not just a few ports).
print_ports_warning() {
    echo ""
    echo "  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "  IMPORTANT — OPEN THESE PORTS IN YOUR CLOUD FIREWALL"
    echo "  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "  TCP : 22, 80, 443, 109, 143, 8443 (Reality), 9443 (Mieru)"
    echo "  UDP : 53 (SlowDNS), 1194 (OpenVPN), 51820 (WireGuard),"
    echo "        5667 (ZiVPN), 36712 (UDP Custom), 443 (Hysteria2),"
    echo "        500 + 4500 (IKEv2), 8443 (Juicity), 9443 (TUIC),"
    echo "        16491/16492 (mKCP), 16493 (XHTTP-H3)"
    echo ""
    echo "  Oracle Cloud: the security list must allow ALL UDP"
    echo "  (destination 1-65535, source 0.0.0.0/0, stateful)."
    echo "  The script routes UDP itself — a narrow list blocks"
    echo "  UDP Custom / ZiVPN even though the services are running."
    echo "  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
}

# ---------- domain ----------
# valid_domain DOMAIN -> 0 when it is a plausible FQDN (same shape as
# the Web UI regex in webui/app.py edit_domain()). v2.48.
valid_domain() {
    [[ "$1" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]]
}

# setup_domain -> prints ONLY the domain on stdout; all logs to stderr.
# Reads /root/domain if present, otherwise asks the user.
setup_domain() {
    local domain=""
    if [[ -s /root/domain ]]; then
        domain=$(tr -d '[:space:]' < /root/domain)
        step "Using saved domain: $domain"
    fi
    while [[ -z "$domain" ]]; do
        # read fails (non-zero) on EOF — with no terminal that means
        # nobody can answer, so fail fast instead of spinning forever.
        if ! read -rp "Enter your domain: " domain >&2; then
            err "No domain given and no terminal to ask on (stdin is closed). Write the domain to /root/domain and re-run."
            return 1
        fi
        domain=$(printf '%s' "$domain" | tr -d '[:space:]')
        [[ -z "$domain" ]] && err "Domain must not be empty."
    done
    if ! valid_domain "$domain"; then
        err "Invalid domain name: '$domain'. Use a fully-qualified domain name (e.g. vpn.example.com)."
        return 1
    fi
    mkdir -p /etc/xray /etc/v2ray
    printf '%s\n' "$domain" > /root/domain
    printf '%s\n' "$domain" > /etc/xray/domain
    printf '%s\n' "$domain" > /etc/v2ray/domain
    printf '%s\n' "$domain" > /root/scdomain 2>/dev/null || true
    printf '%s\n' "$domain"
}

# ---------- SlowDNS domain ----------
# setup_slowdns_domain -> prints ONLY the NS domain on stdout; all
# logs to stderr (same rule as setup_domain: stdout is captured).
# Asks the user for the SlowDNS (DNSTT) NS domain, like setup_domain
# asks for the main domain. Default is dns.<base-domain>, where the
# base domain is the main domain with its first label stripped when
# it has more than two labels (cf.example.com -> dns.example.com,
# never dns.cf.example.com — that name has no DNS records).
# Reads /etc/vpn/slowdns.conf if it already exists, so a re-run or
# a standalone slowdns.sh never asks twice.
setup_slowdns_domain() {
    local ns="" domain="" base_domain=""
    if [[ -s /etc/vpn/slowdns.conf ]]; then
        ns=$(grep -oP '^NS_DOMAIN="\K[^"]+' /etc/vpn/slowdns.conf 2>/dev/null || true)
        if [[ -n "$ns" ]]; then
            step "Using saved SlowDNS NS domain: $ns"
            printf '%s\n' "$ns"
            return 0
        fi
    fi
    domain="$(cat /root/domain 2>/dev/null | tr -d '[:space:]')"
    base_domain="$domain"
    if [[ "$domain" == *.*.* ]]; then
        base_domain="${domain#*.}"
    fi
    local def="dns.$base_domain"
    read -rp "SlowDNS NS domain (e.g. $def) [$def]: " _ns >&2 || true
    ns="${_ns:-$def}"
    ns=$(printf '%s' "$ns" | tr -d '[:space:]')
    mkdir -p /etc/vpn
    printf 'NS_DOMAIN="%s"\n' "$ns" > /etc/vpn/slowdns.conf
    chmod 600 /etc/vpn/slowdns.conf
    printf '%s\n' "$ns"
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

# ---------- install state (v2.38 resume) ----------
# INSTALL_STATE_FILE — one line per install step, "KEY STATUS EPOCH",
# e.g. "xray DONE 1764850000" or "base-packages FAILED 1764850100".
# The key is the module script's basename without .sh (nginx, xray,
# reality, ..., mkcp-xhttp, webui, telegram, limits) or the step name
# "base-packages". It lives under /etc/vpn so it survives a reboot,
# and it is written atomically (temp file in the same directory +
# mv) so a kill mid-write can never leave a half-written file.
# setup.sh re-running with this file present resumes: run_module()
# skips every DONE step, retries FAILED / never-attempted ones, and
# ./setup.sh --force ignores the file entirely.
INSTALL_STATE_FILE="${INSTALL_STATE_FILE:-/etc/vpn/install-state}"
# Set to 1 by setup.sh (unless --force). update.sh never calls
# run_module(), so it never reads or writes this file.
INSTALL_RESUME="${INSTALL_RESUME:-0}"
install_state_get() {  # install_state_get KEY -> DONE|FAILED or empty
    awk -v k="$1" '$1 == k { s = $2 } END { if (s != "") print s }' \
        "$INSTALL_STATE_FILE" 2>/dev/null || true
}
install_state_is_done() {  # install_state_is_done KEY -> 0 if DONE
    [[ "$(install_state_get "$1")" == "DONE" ]]
}
install_state_count_done() {  # -> number of DONE steps (0 if no file)
    awk '$2 == "DONE" { n++ } END { print n + 0 }' \
        "$INSTALL_STATE_FILE" 2>/dev/null || echo 0
}
install_state_set() {  # install_state_set KEY DONE|FAILED — atomic
    local key="$1" status="$2" dir tmp
    dir="$(dirname "$INSTALL_STATE_FILE")"
    mkdir -p "$dir" 2>/dev/null || return 0
    tmp="$(mktemp "$dir/.install-state.XXXXXX" 2>/dev/null)" || return 0
    {
        [[ -f "$INSTALL_STATE_FILE" ]] \
            || printf '# AutoVPN-Pro install state — KEY STATUS UNIX-TIME\n'
        # Drop only the exact key (first field), never a substring of
        # another key.
        awk -v k="$key" '$1 != k' "$INSTALL_STATE_FILE" 2>/dev/null || true
        printf '%s %s %s\n' "$key" "$status" "$(date +%s)"
    } > "$tmp"
    mv -f "$tmp" "$INSTALL_STATE_FILE" 2>/dev/null || rm -f "$tmp"
}

# ---------- module runner ----------
# run_module NAME SCRIPT — runs an installer module, records failures,
# never aborts the whole install. setup.sh always installs the menu
# afterwards, even when modules failed.
# Progress: setup.sh sets MODULE_TOTAL before the modules run; each
# call prints a numbered, coloured section header so the install
# reads as clear numbered steps, not a wall of log lines.
# v2.38 resume: after a module succeeds its key is recorded DONE in
# $INSTALL_STATE_FILE (immediately, so an interrupt right after
# still counts it); a failure is recorded FAILED. On a later
# setup.sh run with INSTALL_RESUME=1 a DONE module is skipped with
# one "Skipped (already installed)" line — the [N/total] counter
# still advances so the numbering stays aligned with the full list.
FAILED_MODULES=()
MODULE_DONE=0
MODULE_TOTAL=0
run_module() {
    local name="$1" script="$2"
    MODULE_DONE=$(( MODULE_DONE + 1 ))
    local total="${MODULE_TOTAL:-0}"
    local head
    if (( total > 0 )); then
        head="[$MODULE_DONE/$total]"
    else
        head="[$MODULE_DONE]"
    fi
    # Resume key: the module script's basename without .sh
    # (xray, mkcp-xhttp, webui, ...). Stable across runs, no spaces.
    local key="${script##*/}"
    key="${key%.sh}"
    if [[ "${INSTALL_RESUME:-0}" == "1" ]] && install_state_is_done "$key"; then
        printf '  \033[1;38;5;48m✔ %s Skipped (already installed): %s\033[0m\n' "$head" "$name" >&2
        return 0
    fi
    # Section header: a violet rule, the numbered title, then the work.
    printf '\n\033[1;38;5;99m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m\n' >&2
    printf '\033[1;38;5;220m%s %s\033[0m\n' "$head" "$name" >&2
    printf '\033[1;38;5;99m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m\n' >&2
    # Modules are always run via bash, so -f (not -x) is the right check:
    # a repo checkout may lose the exec bit and -x would skip every module.
    if [[ -f "$script" ]]; then
        if bash "$script"; then
            printf '\033[1;38;5;48m✔ %s installed.\033[0m\n' "$name" >&2
            install_state_set "$key" DONE
        else
            warn "$name failed; continuing with the rest of the install."
            FAILED_MODULES+=("$name")
            install_state_set "$key" FAILED
        fi
    else
        warn "Module script $script not found; skipping $name."
        FAILED_MODULES+=("$name")
        install_state_set "$key" FAILED
    fi
}

# ---------- safe download ----------
# download URL DEST — curl with retries; returns 1 on failure, never exits.
# On an interactive terminal the curl progress bar is shown, so a big
# binary download is visible instead of a silent wait; in a piped run
# it stays quiet (output goes to the install log via the caller).
download() {
    local url="$1" dest="$2"
    if [[ -t 2 ]]; then
        curl -fSL --retry 2 --max-time 60 --progress-bar -o "$dest" "$url"
    else
        curl -fsSL --retry 2 --max-time 60 -o "$dest" "$url" 2>/dev/null
    fi
}

# ---------- SHA-256 verification (v2.47 supply-chain) ----------
# CHECKSUMS_FILE — install/checksums.sha256 in the repo (installed to
# /etc/autoscriptvpn/install/ by setup.sh / update.sh). Lines:
#   <sha256>  <key>        (pinned, verified against the upstream bytes)
#   TODO <key>             (hash not yet verified — warn only, see below)
# verify_sha256 FILE KEY — 0 when the file matches its pinned hash,
# 1 on mismatch (fail loudly: never install a binary whose hash does
# not match). When the key is TODO or absent from the file there is
# nothing to check against, so it warns and returns 0 — the install
# must not break for a binary whose hash the repo has not pinned yet,
# but the warning names the key so it gets pinned before the next
# release. Callers must check the return code and exit 1 on failure.
CHECKSUMS_FILE=""
for _cf in "${SCRIPT_DIR:-}/install/checksums.sha256" "/etc/autoscriptvpn/install/checksums.sha256" "/root/AutoVPN-Pro/install/checksums.sha256"; do
    [[ -f "$_cf" ]] && { CHECKSUMS_FILE="$_cf"; break; }
done
verify_sha256() {
    local file="$1" key="$2" want="" got=""
    [[ -f "$file" ]] || { err "Cannot verify $key: file $file is missing."; return 1; }
    if [[ -n "$CHECKSUMS_FILE" ]]; then
        if grep -qE "^TODO[[:space:]]+$key([[:space:]]|$)" "$CHECKSUMS_FILE" 2>/dev/null; then
            warn "No verified SHA-256 pinned for $key yet (TODO in install/checksums.sha256) — installing unverified. Pin the hash before the next release."
            return 0
        fi
        want=$(awk -v k="$key" '$2 == k && $1 != "TODO" { print $1 }' "$CHECKSUMS_FILE" 2>/dev/null | head -n1)
    fi
    if [[ -z "$want" ]]; then
        warn "No SHA-256 pinned for $key (not in install/checksums.sha256) — installing unverified."
        return 0
    fi
    # v2.56: a pinned hash that is not 64 hex chars can never match —
    # the truncated zivpn-amd64 hash (56 chars) broke ZiVPN on every
    # x86_64 fresh install. Fail loudly here so a bad pin is caught
    # at the source instead of silently failing every install.
    if [[ ! "$want" =~ ^[0-9a-f]{64}$ ]]; then
        err "Pinned SHA-256 for $key is malformed (not 64 hex chars): '$want'. Fix install/checksums.sha256 — refusing to install."
        return 1
    fi
    got=$(sha256sum "$file" 2>/dev/null | awk '{print $1}')
    if [[ "$got" == "$want" ]]; then
        step "SHA-256 verified for $key."
        return 0
    fi
    err "SHA-256 MISMATCH for $key: expected $want, got ${got:-?}. Refusing to install an unverified binary."
    return 1
}

# ---------- Web UI /panel/ location ----------
# ensure_panel_location — insert the /panel/ proxy location into every
# server block of /etc/nginx/conf.d/xray.conf (idempotent). The location
# lives in the Xray site file, NOT in its own server block: two servers
# with the same server_name on 443 make nginx ignore one of them.
# Called by install/webui.sh and by install/xray.sh (which regenerates
# xray.conf from the template and would otherwise wipe the location).
ensure_panel_location() {
    [[ -f /etc/nginx/conf.d/xray.conf ]] || return 0
    python3 - <<'PYEOF'
# /panel/ belongs ONLY in the 443 (TLS) server block (v2.47): the old
# version inserted it into EVERY server block, so the panel was served
# over plain HTTP on port 80 too. A stale /panel/ location in the
# port-80 block is removed. The ACME challenge location on :80 is
# untouched.
import re
path = "/etc/nginx/conf.d/xray.conf"
snippet = """    # AutoVPN-Pro Web UI (HTTPS only — never on port 80)
    location /panel/ {
        proxy_pass http://127.0.0.1:18080/;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        # v2.52: $remote_addr (overwrite), NOT $proxy_add_x_forwarded_for
        # (append) — ProxyFix trusts the first XFF entry, so appending
        # the real IP to a client-supplied value let the login rate
        # limit be evaded by rotating spoofed XFF values.
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
        # Flask needs this so url_for() generates /panel/... links and
        # redirects. Without it every redirect points at /login and
        # nginx answers 404 (the WebSocket proxy has no such path).
        proxy_set_header X-Forwarded-Prefix /panel;
    }
"""
with open(path) as f:
    text = f.read()
parts = text.split("server {")
out = [parts[0]]
changed = False
for block in parts[1:]:
    full = "server {" + block
    is_tls = bool(re.search(r"listen\s+(127\.0\.0\.1:10443|443)\b", full))
    has_panel = "location /panel/" in full
    if is_tls:
        # v2.48: check per-block — a previous buggy run could have
        # inserted the location twice in one block; drop the extras
        # and keep exactly one copy.
        _n = full.count("location /panel/ {")
        if _n > 1:
            _first = full.find("location /panel/ {")
            _head, _rest = full[:_first], full[_first:]
            _rest = re.sub(r"    location /panel/ \{.*?\n    \}\n", "", _rest, count=_n - 1, flags=re.S)
            # also drop the duplicated comment lines left behind
            _rest = re.sub(r"( *# AutoVPN-Pro Web UI[^\n]*\n)(?= *# AutoVPN-Pro Web UI)", "", _rest)
            # drop an orphaned comment left where a duplicate was removed
            _rest = re.sub(r" *# AutoVPN-Pro Web UI[^\n]*\n(?!\s*location /panel/ \{)", "", _rest)
            full = _head + _rest
            has_panel = True
            changed = True
            print("Duplicate /panel/ locations removed from a TLS block.")
        if not has_panel:
            idx = full.rfind("}")
            full = full[:idx] + snippet + full[idx:]
            changed = True
            print("Web UI location added to the Nginx site (443 block).")
        elif "X-Forwarded-Prefix /panel" not in full:
            full = full.replace(
                "proxy_set_header X-Forwarded-Proto $scheme;",
                "proxy_set_header X-Forwarded-Proto $scheme;\n        proxy_set_header X-Forwarded-Prefix /panel;",
                1)
            changed = True
            print("Web UI location updated with the /panel prefix header.")
    elif has_panel:
        # Port-80 block: strip the /panel/ location entirely (with or
        # without its comment line above it).
        full = re.sub(r" *# AutoVPN-Pro Web UI[^\n]*\n", "", full)
        full = re.sub(r"    location /panel/ \{.*?\n    \}\n", "", full, flags=re.S)
        changed = True
        print("Web UI location removed from the port-80 block (HTTPS only).")
    out.append(full)
if changed:
    with open(path, "w") as f:
        f.write("".join(out))
PYEOF
    nginx -t >/dev/null 2>&1 && systemctl reload nginx 2>/dev/null \
        || warn "Nginx reload failed after adding /panel/."
}

# ---------- service helper ----------
# wait_for_port UNIT PORT PROTO [TIMEOUT] — the ONE shared readiness
# primitive (v3). Polls until UNIT is active AND PORT is listening
# (PROTO tcp|udp), up to TIMEOUT seconds (default 10). Returns 0 when
# both hold, 1 on timeout. It NEVER restarts the service while
# polling: restarting opens a window where nothing listens, so a
# check that restarts on every failed attempt can report a healthy
# service as dead (the v2.56 ZiVPN bug). Pattern follows the robust
# 10-iterations-x-1s loop already in install/dnsboost.sh, which
# checks BOTH systemctl is-active and the ss output.
# PROTO must be tcp or udp. PORT is matched as ":PORT " (trailing
# space) so :5667 never matches :56671.
wait_for_port() {  # wait_for_port UNIT PORT PROTO [TIMEOUT]
    local _unit="$1" _port="$2" _proto="${3:-tcp}" _timeout="${4:-10}"
    case "$_proto" in
        tcp|udp) ;;
        *) err "wait_for_port: unknown protocol '$_proto' (want tcp|udp)."; return 1 ;;
    esac
    case "$_port" in
        ''|*[!0-9]*) err "wait_for_port: bad port '$_port'."; return 1 ;;
    esac
    case "$_timeout" in
        ''|*[!0-9]*|0) err "wait_for_port: bad timeout '$_timeout'."; return 1 ;;
    esac
    local _i
    for _i in $(seq 1 "$_timeout"); do
        if systemctl is-active --quiet "$_unit" 2>/dev/null; then
            if [[ "$_proto" == "udp" ]]; then
                ss -uln 2>/dev/null | grep -q ":$_port " && return 0
            else
                ss -tln 2>/dev/null | grep -q ":$_port " && return 0
            fi
        fi
        sleep 1
    done
    return 1
}

# verify_listener UNIT PORT PROTO [TIMEOUT] — thin wrapper around
# wait_for_port for modules to call: 0 when UNIT is active and PORT
# is listening, 1 otherwise (with a clear warning). One place for
# protocol, port and retry logic instead of the duplicated,
# inconsistent polling loops scattered across 15+ scripts.
verify_listener() {  # verify_listener UNIT PORT PROTO [TIMEOUT]
    local _unit="$1" _port="$2" _proto="${3:-tcp}" _timeout="${4:-10}"
    if wait_for_port "$_unit" "$_port" "$_proto" "$_timeout"; then
        return 0
    fi
    warn "$_unit is not listening on $_proto $_port after ${_timeout}s — check 'systemctl status $_unit'."
    return 1
}

# enable_service NAME [restart] — enable + start a service and show
# its live status on one clear line, so the install output reads as an
# interactive checklist instead of a silent log.
# v2.38: two fixes for misleading output. (1) The start/restart is
# bounded with `timeout 60` when available: a service that hangs
# while starting used to block the installer forever with
# "activating ..." and no further output. If the client times out the
# start itself still proceeds on the systemd side, so the verdict
# below — not the start's exit code — decides ACTIVE vs OFFLINE.
# (2) The verdict is polled for up to 10s instead of checked once:
# several services (Xray, sing-box) report inactive for a second or
# two while they are still coming up, and a single immediate check
# printed a false ✗ OFFLINE right after a successful install.
# v3: no longer restarts unconditionally. A healthy running service
# is NOT interrupted: if the unit is already active it is left alone
# (its config was already applied by the module's own rebuild/restart,
# or the module made no config change). A restart happens only when
# the unit is inactive/failed (then it is started, not restarted) or
# when the caller passes the second argument "restart" — the explicit
# signal that the module just changed the service's config and the
# new config must be loaded. All existing one-argument callers keep
# working; they simply stop interrupting a running service.
enable_service() {  # enable_service NAME [restart]
    local _name="$1" _want_restart="${2:-}"
    systemctl daemon-reload 2>/dev/null || true
    systemctl enable "$_name" >/dev/null 2>&1 || warn "Could not enable $_name."
    printf '  activating %-24s ' "$_name" >&2
    if [[ "$_want_restart" == "restart" ]]; then
        # Caller changed the config: load it into the running service.
        if command -v timeout >/dev/null 2>&1; then
            timeout 60 systemctl restart "$_name" >/dev/null 2>&1 || true
        else
            systemctl restart "$_name" >/dev/null 2>&1 || true
        fi
    elif ! systemctl is-active --quiet "$_name" 2>/dev/null; then
        # Not running: start it. A restart on a stopped unit is just
        # a start, but `start` states the intent and never touches a
        # running process.
        if command -v timeout >/dev/null 2>&1; then
            timeout 60 systemctl start "$_name" >/dev/null 2>&1 || true
        else
            systemctl start "$_name" >/dev/null 2>&1 || true
        fi
    fi
    # Else: already active — leave it alone (no interruption).
    local _i
    for _i in $(seq 1 10); do
        if systemctl is-active --quiet "$_name" 2>/dev/null; then
            printf '\033[1;38;5;48m✔ ACTIVE\033[0m\n' >&2
            return 0
        fi
        sleep 1
    done
    printf '\033[1;38;5;203m✗ OFFLINE\033[0m\n' >&2
    warn "Service $_name is not active after 10s — check 'systemctl status $_name'."
    return 1
}
