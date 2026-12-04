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
# a build) and shows a LIVE one-line status instead of a frozen
# "[STEP] ..." line: the label, a spinner frame right next to it, and
# the command's last output line (e.g. "Unpacking liblsan0:arm64 ..."),
# so the user always sees what is happening instead of a screen that
# looks stuck for minutes.
# The command's full output is saved to $INSTALL_LOG (default
# /root/log-install.txt). On a non-tty (piped / nohup run) it prints
# plain start/finish lines instead of a spinner. Prints ✔ LABEL (Ns)
# on success and ✗ LABEL on failure, and returns the command's exit
# code — so callers can still use `|| warn ...` after it.
# Display: ONE clean line per real step — spinner right next to the
# label, then the live output detail. v2.22 rewrote the same line
# with \r on every tick, but the phone terminal does not overwrite
# on \r: it stacked a new identical "Base packages —" line each
# time and flooded the screen. So this prints only when the
# command's output actually changes (one line per real apt step),
# which stays clean on any terminal. Frames are an array (not
# ${frames:pos:1} byte-slicing) so multibyte braille stays whole
# under any locale, and the detail is stripped of ANSI escapes and
# truncated to the terminal width so it never wraps.
# v2.38: apt/apt-get commands are bounded with `timeout` (15 min by
# default, AUTOVPN_APT_TIMEOUT to tune it) — a stalled mirror used
# to block apt forever with no output at all. Other commands (git
# clone, go build) are left unbounded: a slow ARM build must not be
# killed for being slow. A timeout ends with rc 124 and a clear
# [ERROR] naming the timeout, never a leftover spinning line.
INSTALL_LOG="${INSTALL_LOG:-/root/log-install.txt}"
AUTOVPN_APT_TIMEOUT="${AUTOVPN_APT_TIMEOUT:-900}"
run_with_progress() {
    local label="$1"; shift
    local tmp start rc last prev_last cmd_timeout=0
    tmp="$(mktemp)"
    start=$(date +%s)
    prev_last=""
    # Bound only apt/apt-get (see header comment). `timeout` may be
    # absent on a minimal image — then the command runs unguarded,
    # exactly as before, instead of failing outright.
    if command -v timeout >/dev/null 2>&1; then
        case "${1:-}" in apt|apt-get) cmd_timeout="$AUTOVPN_APT_TIMEOUT" ;; esac
    fi
    if [[ -t 2 ]]; then
        # Interactive: run in background, spinner reads the temp log.
        if (( cmd_timeout > 0 )); then
            timeout "$cmd_timeout" "$@" >"$tmp" 2>&1 &
        else
            "$@" >"$tmp" 2>&1 &
        fi
        local pid=$!
        local frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
        local i=0 cols
        cols=$(tput cols 2>/dev/null || echo 80)
        (( cols < 40 )) && cols=40
        # Print the label once up front: a command that produces no
        # output for a while used to show nothing at all until it
        # finished, which looked exactly like a stuck install.
        printf '%s %s\n' "${frames[0]}" "$label" >&2
        while kill -0 "$pid" 2>/dev/null; do
            # Last NON-EMPTY line: apt often leaves the last line
            # blank (download progress uses \r), which used to print
            # "Base packages —" with nothing after it.
            last=$(grep -v '^[[:space:]]*$' "$tmp" 2>/dev/null | tail -n 1 | tr -d '\r' | sed -e 's/\x1b\[[0-9;]*[a-zA-Z]//g' -e 's/[[:space:]]*$//')
            if [[ "$last" != "$prev_last" ]]; then
                local line="${frames[$(( i % 10 ))]} ${label}"
                if [[ -n "$last" ]]; then
                    local max_detail=$(( cols - ${#line} - 4 ))
                    (( max_detail < 10 )) && max_detail=10
                    if (( ${#last} > max_detail )); then
                        last="${last:0:$(( max_detail - 1 ))}…"
                    fi
                    line="${line} — ${last}"
                fi
                printf '%s\n' "$line" >&2
                prev_last="$last"
            fi
            i=$(( i + 1 ))
            sleep 0.2
        done
        wait "$pid"; rc=$?
    else
        step "$label..."
        if (( cmd_timeout > 0 )); then
            timeout "$cmd_timeout" "$@" >"$tmp" 2>&1
        else
            "$@" >"$tmp" 2>&1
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
        *)              echo "amd64" ;;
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
    echo "  TCP : 22, 80, 443, 109, 143, 9443 (Mieru)"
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

# ---------- Web UI /panel/ location ----------
# ensure_panel_location — insert the /panel/ proxy location into every
# server block of /etc/nginx/conf.d/xray.conf (idempotent). The location
# lives in the Xray site file, NOT in its own server block: two servers
# with the same server_name on 443 make nginx ignore one of them.
# Called by install/webui.sh and by install/xray.sh (which regenerates
# xray.conf from the template and would otherwise wipe the location).
ensure_panel_location() {
    [[ -f /etc/nginx/conf.d/xray.conf ]] || return 0
    # Already correct: every /panel/ location sends the prefix header.
    grep -q "X-Forwarded-Prefix /panel" /etc/nginx/conf.d/xray.conf && return 0
    python3 - <<'PYEOF'
path = "/etc/nginx/conf.d/xray.conf"
snippet = """    # AutoVPN-Pro Web UI
    location /panel/ {
        proxy_pass http://127.0.0.1:18080/;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        # Flask needs this so url_for() generates /panel/... links and
        # redirects. Without it every redirect points at /login and
        # nginx answers 404 (the WebSocket proxy has no such path).
        proxy_set_header X-Forwarded-Prefix /panel;
    }
"""
with open(path) as f:
    text = f.read()
if "location /panel/" not in text:
    parts = text.split("server {")
    out = [parts[0]]
    for block in parts[1:]:
        idx = block.rfind("}")
        out.append("server {" + block[:idx] + snippet + block[idx:])
    text = "".join(out)
    print("Web UI location added to the Nginx site.")
else:
    # Locations exist from an older install: add the missing header to
    # each /panel/ block, right after its X-Forwarded-Proto line.
    lines = text.splitlines(keepends=True)
    out = []
    in_panel = False
    for line in lines:
        out.append(line)
        if "location /panel/" in line:
            in_panel = True
        elif in_panel and "proxy_set_header X-Forwarded-Proto" in line:
            out.append("        proxy_set_header X-Forwarded-Prefix /panel;\n")
            in_panel = False
    text = "".join(out)
    print("Web UI location updated with the /panel prefix header.")
with open(path, "w") as f:
    f.write(text)
PYEOF
    nginx -t >/dev/null 2>&1 && systemctl reload nginx 2>/dev/null \
        || warn "Nginx reload failed after adding /panel/."
}

# ---------- service helper ----------
# enable_service NAME — enable + (re)start a service and show its live
# status on one clear line, so the install output reads as an
# interactive checklist instead of a silent log.
# v2.38: two fixes for misleading output. (1) The restart is bounded
# with `timeout 60` when available: a service that hangs while
# starting used to block the installer forever with "activating ..."
# and no further output. If the client times out the start itself
# still proceeds on the systemd side, so the verdict below — not
# the restart's exit code — decides ACTIVE vs OFFLINE. (2) The
# verdict is polled for up to 10s instead of checked once: several
# services (Xray, sing-box) report inactive for a second or two
# while they are still coming up, and a single immediate check
# printed a false ✗ OFFLINE right after a successful install.
enable_service() {  # enable_service NAME
    systemctl daemon-reload 2>/dev/null || true
    systemctl enable "$1" >/dev/null 2>&1 || warn "Could not enable $1."
    printf '  activating %-24s ' "$1" >&2
    if command -v timeout >/dev/null 2>&1; then
        timeout 60 systemctl restart "$1" >/dev/null 2>&1 || true
    else
        systemctl restart "$1" >/dev/null 2>&1 || true
    fi
    local _i
    for _i in $(seq 1 10); do
        if systemctl is-active --quiet "$1" 2>/dev/null; then
            printf '\033[1;38;5;48m✔ ACTIVE\033[0m\n' >&2
            return 0
        fi
        sleep 1
    done
    printf '\033[1;38;5;203m✗ OFFLINE\033[0m\n' >&2
    warn "Service $1 is not active after 10s — check 'systemctl status $1'."
    return 1
}
