#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - install/common.sh
#  Shared helpers for every installer module.
#  Sourced by setup.sh and by install/*.sh — never run directly.
# ==========================================================

COPYRIGHT_LINE="2026//ddftwb"
# Ubuntu 22.04+ ships needrestart, which opens a TUI dialog after apt and hangs an
# unattended install. Make it automatic / silent.
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a NEEDRESTART_SUSPEND=1 UCF_FORCE_CONFFOLD=1
# shellcheck disable=SC2034  # read by setup.sh after sourcing this file.
REPO_URL="https://github.com/PacketBreaker/AutoVPN-Pro"
# shellcheck disable=SC2034
REPO_DIR="/root/AutoVPN-Pro"

# ---------- logging (all installer chatter goes to stderr) ----------
# IMPORTANT: setup_domain() output is captured with $(...) by callers.
# Anything printed to stdout there would corrupt the domain string
# (this corrupted the Nginx server_name in a real install). So every
# helper below logs to stderr only, and setup_domain prints the domain
# as its ONLY stdout output.
step() { printf '\033[1;38;5;99m[STEP]\033[0m %s\n' "$*" >&2; }
ok() { printf '\033[1;38;5;48m[ OK ]\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[1;38;5;220m[WARN]\033[0m %s\n' "$*" >&2; }
err() { printf '\033[1;38;5;203m[ERROR]\033[0m %s\n' "$*" >&2; }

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
_run_with_progress_once() {
    local label="$1"
    shift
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
        case "${1:-}" in apt | apt-get | dpkg) cmd_timeout="$AUTOVPN_APT_TIMEOUT" ;; esac
    fi
    # Never let a package prompt hang the install: iptables-persistent
    # (and others) ask via debconf, and with the output hidden the
    # user could neither see nor answer the question.
    case "${1:-}" in apt | apt-get | dpkg) export DEBIAN_FRONTEND=noninteractive ;; esac
    step "$label..."
    if [[ -t 2 ]]; then
        # Interactive: stream the command's real output live and tee
        # a copy to the temp log. PIPESTATUS[0] is the command's exit
        # code (tee's is PIPESTATUS[1]). stdin is /dev/null (see the
        # v2.42 note in the header comment): a background process
        # that reads from the terminal gets SIGTTIN and stops.
        if ((cmd_timeout > 0)); then
            timeout "$cmd_timeout" "$@" </dev/null 2>&1 | tee "$tmp" >&2
            rc=${PIPESTATUS[0]}
        else
            "$@" </dev/null 2>&1 | tee "$tmp" >&2
            rc=${PIPESTATUS[0]}
        fi
    else
        # Non-tty (piped / nohup): run quietly to the temp log.
        if ((cmd_timeout > 0)); then
            timeout "$cmd_timeout" "$@" </dev/null >"$tmp" 2>&1
        else
            "$@" </dev/null >"$tmp" 2>&1
        fi
        rc=$?
    fi
    local elapsed=$(($(date +%s) - start))
    if ((rc == 0)); then
        printf '\033[1;38;5;48m✔ %s (%ss)\033[0m\n' "$label" "$elapsed" >&2
    elif ((rc == 124)); then
        # 124 is `timeout`'s exit code: the command was still running
        # when the limit hit, so it was stopped. Say so plainly —
        # without this the line below just reads "failed" and the
        # user retries the same stalled mirror.
        err "$label timed out after ${cmd_timeout}s — the command was still running, so it was stopped. Check the network / apt mirror and re-run; see $INSTALL_LOG."
        printf '\033[1;38;5;203m✗ %s timed out after %ss (see %s)\033[0m\n' "$label" "$cmd_timeout" "$INSTALL_LOG" >&2
    else
        printf '\033[1;38;5;203m✗ %s failed after %ss (see %s)\033[0m\n' "$label" "$elapsed" "$INSTALL_LOG" >&2
    fi
    {
        printf '\n===== %s =====\n' "$label"
        cat "$tmp"
    } >>"$INSTALL_LOG" 2>/dev/null || true
    rm -f "$tmp"
    return "$rc"
}

# run_with_progress LABEL CMD... — resilient wrapper (v2.54).
# Non-apt commands run once, exactly as before. apt/apt-get/dpkg commands:
#  1. wait for the dpkg lock (unattended-upgrades / cloud-init on first boot)
#  2. `apt update` failing on an EOL Debian release -> switch to archive.debian.org
#  3. any other failure -> dpkg --configure -a / apt -f install, then retry
#  4. `apt install a b c` still failing -> install each package on its own and
#     skip the ones this OS release does not have (one missing package used to
#     abort the whole transaction, e.g. resolvconf / libtomcrypt1 on newer
#     releases, and with it every package in the same command).
run_with_progress() {
    local label="$1"
    shift
    local is_apt=0 rc a
    local -a pkgs=() failed=() skipped=()
    case "${1:-}" in apt | apt-get | dpkg) is_apt=1 ;; esac
    if ((is_apt == 0)); then
        _run_with_progress_once "$label" "$@"
        return $?
    fi
    apt_wait_lock || true
    _run_with_progress_once "$label" "$@"
    rc=$?
    ((rc == 0)) && return 0
    if [[ "${1:-}" != dpkg && "${2:-}" == update ]]; then
        if fix_apt_sources; then
            _run_with_progress_once "$label (archive mirror)" "$@"
            rc=$?
        fi
        if ((rc != 0)); then
            sleep 5
            _run_with_progress_once "$label (retry)" "$@"
            rc=$?
        fi
        return $rc
    fi
    warn "$label failed — repairing dpkg/apt and retrying..."
    repair_environment
    _run_with_progress_once "$label (retry)" "$@"
    rc=$?
    ((rc == 0)) && return 0
    if [[ "${1:-}" != dpkg && "${2:-}" == install ]]; then
        for a in "${@:3}"; do [[ "$a" == -* ]] || pkgs+=("$a"); done
        if ((${#pkgs[@]} > 1)); then
            warn "Installing the packages one by one to isolate the failure..."
            for a in "${pkgs[@]}"; do
                if ! pkg_has_candidate "$a"; then
                    skipped+=("$a")
                    continue
                fi
                apt_wait_lock || true
                _run_with_progress_once "  $a" "$1" install -y "$a" || failed+=("$a")
            done
            ((${#skipped[@]})) && warn "Not available on this OS release (skipped): ${skipped[*]}"
            if ((${#failed[@]} == 0)); then return 0; fi
            warn "Could not install: ${failed[*]}"
        fi
    fi
    return $rc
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
        {
            printf '# %s\n' "$COPYRIGHT_LINE"
            cat "$f"
        } >"$f.tmp" &&
            mv "$f.tmp" "$f"
    fi
}

# Merge clients into a fresh Xray template without reviving deliberately
# empty inbounds. Only inbounds absent from the old config inherit users.
xray_merge_clients() {
    jq --slurpfile old "$2" '
        ($old[0].inbounds | map({(.tag): (.settings.clients // [])}) | add // {}) as $clients
        | .inbounds |= map(.tag as $tag |
            if (.settings | has("clients")) then
                .settings.clients = (
                    if ($clients | has($tag)) then $clients[$tag]
                    elif $tag == "vmess-mkcp" or $tag == "dnstt-vmess"
                        then ($clients["vmess-ws-tls"] // [])
                    elif ($tag == "vless-mkcp" or $tag == "vless-xhttp-h3" or $tag == "vless-reality"
                          or $tag == "dnstt-entry")
                        then ($clients["vless-ws-tls"] // [])
                    else .settings.clients end
                )
            else . end
        )
    ' "$1" >"$3"
}

# ---------- architecture ----------
# detect_arch -> amd64 | arm64 | armv7 (used to pick matching binaries)
detect_arch() {
    # The dpkg architecture is what packages/binaries must match (a 64-bit
    # kernel can run a 32-bit userland). Never `exit` here: callers capture
    # this with $(...), where exit only ends the subshell. Prints "unknown"
    # for unsupported CPUs; setup.sh refuses to continue on that.
    local deb="" m
    command -v dpkg >/dev/null 2>&1 && deb="$(dpkg --print-architecture 2>/dev/null)"
    case "$deb" in
        amd64)
            echo "amd64"
            return 0
            ;;
        arm64)
            echo "arm64"
            return 0
            ;;
        armhf)
            echo "armv7"
            return 0
            ;;
    esac
    m="$(uname -m)"
    case "$m" in
        x86_64 | amd64) echo "amd64" ;;
        aarch64 | arm64) echo "arm64" ;;
        armv7* | armv8l | armhf) echo "armv7" ;;
        *)
            err "Unsupported architecture: $m (supported: x86_64, aarch64, armv7)."
            echo "unknown"
            return 1
            ;;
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
    ((${#1} <= 253)) && [[ "$1" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$ ]]
}

# normalize_domain STR -> lower-case host: trims outer spaces, http(s)://, paths, ports
# and a trailing dot (users paste URLs and mixed-case names; valid_domain is
# strictly lower-case).
normalize_domain() {
    printf '%s' "$1" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | tr '[:upper:]' '[:lower:]' | sed -E 's#^https?://##; s#/.*$##; s#:[0-9]+$##; s#\.$##'
}

save_main_domain() (
    local domain="$1" path
    valid_domain "$domain" || return 1
    mkdir -p /etc/xray /etc/v2ray || return 1
    # A subshell keeps this small snapshot independent of an outer module
    # transaction and restores earlier aliases if a later write fails.
    installer_begin "" /root/domain /etc/xray/domain /etc/v2ray/domain /root/scdomain || return 1
    for path in /root/domain /etc/xray/domain /etc/v2ray/domain; do
        printf '%s\n' "$domain" >"$path" || {
            err "Could not save the domain to $path."
            return 1
        }
    done
    [[ -s /root/scdomain ]] || printf '%s\n' "$domain" >/root/scdomain
)

# setup_domain -> prints ONLY the domain on stdout; all logs to stderr.
# Reads /root/domain if present, otherwise asks the user.
setup_domain() {
    local domain=""
    if [[ -s /root/domain ]]; then
        domain=$(normalize_domain "$(cat /root/domain)")
        if valid_domain "$domain"; then
            step "Using saved domain: $domain"
        else
            warn "Ignoring an invalid saved main domain."
            domain=""
        fi
    fi
    while ! valid_domain "$domain"; do
        # read fails (non-zero) on EOF — with no terminal that means
        # nobody can answer, so fail fast instead of spinning forever.
        if ! read -rp "Enter your domain: " domain >&2; then
            err "No domain given and no terminal to ask on (stdin is closed). Write the domain to /root/domain and re-run."
            return 1
        fi
        domain=$(normalize_domain "$domain")
        valid_domain "$domain" || err "Use a valid fully-qualified domain name (e.g. vpn.example.com)."
    done
    save_main_domain "$domain" || return 1
    printf '%s\n' "$domain"
}

# ---------- NS domain conflicts ----------
# domains_overlap A B -> 0 when the two names are equal or one is a
# parent zone of the other. The DNS router picks a backend by QNAME
# suffix (dnsboost/dns-router.py: pick_backend), so a nested name is
# answered by whichever branch is checked first instead of by the
# tunnel that owns it. Two tunnels can therefore never share a name,
# and one name can never sit under another.
domains_overlap() {
    local a b
    a=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')
    b=$(printf '%s' "${2:-}" | tr '[:upper:]' '[:lower:]')
    a="${a%.}"
    b="${b%.}"
    [[ -n "$a" && -n "$b" ]] || return 1
    [[ "$a" == "$b" || "$a" == *."$b" || "$b" == *."$a" ]]
}

# ns_domain_conflict CANDIDATE OWN_CONF -> prints "<file> <domain>"
# and returns 0 when another DNS tunnel already answers for CANDIDATE.
# SlowDNS, DNS Boost, Slipstream and SlowDNS-Xray each hold exactly one
# NS domain, so a tunnel joining them must pick a name none of them
# claims. OWN_CONF is the file the caller is about to write, which keeps
# a re-run from conflicting with its own saved domain.
ns_domain_conflict() {
    local candidate file used
    candidate=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')
    for file in /etc/vpn/slowdns.conf /etc/vpn/dnsboost.conf /etc/vpn/slipstream.conf /etc/vpn/slowdns-xray.conf; do
        [[ -s "$file" && "$file" != "${2:-}" ]] || continue
        used=$(grep -oP '^(NS_DOMAIN|DNSBOOST_NS_DOMAIN|SLIPSTREAM_NS_DOMAIN)="\K[^"]+' "$file" 2>/dev/null || true)
        [[ -n "$used" ]] || continue
        if domains_overlap "$candidate" "$used"; then
            printf '%s %s\n' "$file" "$used"
            return 0
        fi
    done
    return 1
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
    local ns="" domain base_domain def input candidate conflict
    if [[ -s /etc/vpn/slowdns.conf ]]; then
        ns=$(grep -oP '^NS_DOMAIN="\K[^"]+' /etc/vpn/slowdns.conf 2>/dev/null || true)
        ns=$(normalize_domain "$ns")
        if valid_domain "$ns"; then
            step "Using saved SlowDNS NS domain: $ns"
        else
            warn "Ignoring invalid saved SlowDNS domain settings."
            ns=""
        fi
    fi
    if [[ -z "$ns" ]]; then
        domain=$(normalize_domain "$(cat /root/domain 2>/dev/null)")
        base_domain="$domain"
        [[ "$domain" != *.*.* ]] || base_domain="${domain#*.}"
        def="dns.$base_domain"
        valid_domain "$domain" && valid_domain "$def" || def=""
        while ! valid_domain "$ns"; do
            input=""
            if ! read -rp "SlowDNS NS domain${def:+ [$def]}: " input >&2; then
                [[ -n "$def" ]] || {
                    err "No valid SlowDNS domain and stdin is closed."
                    return 1
                }
                ns="$def"
            else
                ns=$(normalize_domain "${input:-$def}")
            fi
            valid_domain "$ns" || err "Use a valid fully-qualified SlowDNS NS domain."
        done
    fi
    # Refuse a name another tunnel already answers for: two tunnels on
    # one NS name means one of them silently never receives a query.
    if conflict=$(ns_domain_conflict "$ns" /etc/vpn/slowdns.conf); then
        err "Domain $ns is already used by ${conflict%% *} (${conflict#* }) - every DNS tunnel needs its own NS domain (edit that file to reclaim it)."
        return 1
    fi
    mkdir -p /etc/vpn || return 1
    candidate=$(mktemp /etc/vpn/.slowdns.XXXXXX) || return 1
    {
        printf '# %s\n' "$COPYRIGHT_LINE"
        [[ ! -f /etc/vpn/slowdns.conf ]] || grep -vE '^(NS_DOMAIN=|# 2026//ddftwb$)' /etc/vpn/slowdns.conf
        printf 'NS_DOMAIN="%s"\n' "$ns"
    } >"$candidate"
    if ! chmod 600 "$candidate" || ! mv -f "$candidate" /etc/vpn/slowdns.conf; then
        rm -f "$candidate"
        return 1
    fi
    printf '%s\n' "$ns"
}

# setup_slowdns_xray_domain -> prints ONLY the SlowDNS-Xray NS domain on
# stdout, all logs to stderr (same rule as setup_domain). Mirrors
# setup_slowdns_domain but for the DNSTT tunnel that fronts Xray
# (install/slowdns-xray.sh): default dnstt.<base-domain>, saved in
# /etc/vpn/slowdns-xray.conf.
#
# DNSTT serves exactly one domain per instance and the router picks a
# backend by QNAME suffix, so this domain MUST differ from the SlowDNS
# (dns.<base>), DNS Boost (v2dns.<base>) and Slipstream (slip.<base>)
# domains - otherwise two tunnels would answer for the same name. A
# name nested under another tunnel's name is refused too: the suffix
# match would hand it to the wrong branch.
setup_slowdns_xray_domain() {
    local ns="" domain base_domain def input candidate conflict
    if [[ -s /etc/vpn/slowdns-xray.conf ]]; then
        ns=$(grep -oP '^NS_DOMAIN="\K[^"]+' /etc/vpn/slowdns-xray.conf 2>/dev/null || true)
        ns=$(normalize_domain "$ns")
        if valid_domain "$ns"; then
            step "Using saved SlowDNS-Xray NS domain: $ns"
        else
            warn "Ignoring invalid saved SlowDNS-Xray domain settings."
            ns=""
        fi
    fi
    if [[ -z "$ns" ]]; then
        domain=$(normalize_domain "$(cat /root/domain 2>/dev/null)")
        base_domain="$domain"
        [[ "$domain" != *.*.* ]] || base_domain="${domain#*.}"
        def="dnstt.$base_domain"
        valid_domain "$domain" && valid_domain "$def" || def=""
        while ! valid_domain "$ns"; do
            input=""
            if ! read -rp "SlowDNS-Xray NS domain${def:+ [$def]}: " input >&2; then
                [[ -n "$def" ]] || {
                    err "No valid SlowDNS-Xray domain and stdin is closed."
                    return 1
                }
                ns="$def"
            else
                ns=$(normalize_domain "${input:-$def}")
            fi
            valid_domain "$ns" || err "Use a valid fully-qualified SlowDNS-Xray NS domain."
        done
    fi
    # Refuse a domain another tunnel already answers for: two
    # dnstt-server instances on one name means one of them silently
    # never receives a query.
    if conflict=$(ns_domain_conflict "$ns" /etc/vpn/slowdns-xray.conf); then
        err "Domain $ns is already used by ${conflict%% *} (${conflict#* }) - SlowDNS-Xray needs its own NS domain (edit that file to reclaim it)."
        return 1
    fi
    mkdir -p /etc/vpn || return 1
    candidate=$(mktemp /etc/vpn/.slowdns-xray.XXXXXX) || return 1
    {
        printf '# %s\n' "$COPYRIGHT_LINE"
        [[ ! -f /etc/vpn/slowdns-xray.conf ]] || grep -vE '^(NS_DOMAIN=|# 2026//ddftwb$)' /etc/vpn/slowdns-xray.conf
        printf 'NS_DOMAIN="%s"\n' "$ns"
    } >"$candidate"
    if ! chmod 600 "$candidate" || ! mv -f "$candidate" /etc/vpn/slowdns-xray.conf; then
        rm -f "$candidate"
        return 1
    fi
    printf '%s\n' "$ns"
}

# Closed stdin uses the displayed default; malformed answers are retried.
ask_yes_no() {
    local prompt="$1" default="${2:-y}" answer
    while true; do
        answer=""
        read -rp "$prompt " answer >&2 || answer="$default"
        answer="${answer,,}"
        case "${answer:-$default}" in
            y | yes)
                printf 'y\n'
                return 0
                ;;
            n | no)
                printf 'n\n'
                return 0
                ;;
            *) err "Please answer yes or no." ;;
        esac
    done
}

# Hold the gateway lock across issuance/domain snapshots and the ACME hook.
# Python reuses the inherited descriptor instead of deadlocking on its parent.
gateway_lock() {
    local lock_file=/run/lock/autovpn-gateway.lock
    if [[ "${AUTOVPN_GATEWAY_LOCK_HELD:-0}" == 1 && -e /proc/$$/fd/8 && "$lock_file" -ef /proc/$$/fd/8 ]]; then return 0; fi
    mkdir -p "$(dirname "$lock_file")" || return 1
    (
        umask 077
        touch "$lock_file"
    ) || return 1
    exec 8>>"$lock_file" || return 1
    flock -w 15 8 || {
        err "Another gateway/certificate update is running."
        return 1
    }
    export AUTOVPN_GATEWAY_LOCK_HELD=1
}

valid_telegram_token() { [[ "$1" =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]]; }
valid_telegram_chat() { [[ "$1" =~ ^-?[0-9]+$ ]]; }

# Read configuration as data. Never source token/chat values as shell code.
configure_telegram() {
    local token="" chat="" input candidate
    if [[ -f /etc/vpn/telegram.conf ]]; then
        token=$(sed -n 's/^BOT_TOKEN=//p' /etc/vpn/telegram.conf)
        chat=$(sed -n 's/^CHAT_ID=//p' /etc/vpn/telegram.conf)
    fi
    if [[ "${AUTOVPN_TELEGRAM_RECONFIGURE:-0}" == 1 ]] || ! valid_telegram_token "$token" || ! valid_telegram_chat "$chat"; then
        if [[ "${AUTOVPN_RETRY:-0}" == 1 ]]; then
            err "Telegram credentials are not ready. Configure them explicitly from Tools > Telegram Settings."
            return 1
        fi
        while true; do
            input=""
            if ! read -rsp "Telegram bot token (empty to skip/cancel): " input; then
                echo "" >&2
                [[ -z "$input" ]] || {
                    err "Token input was interrupted."
                    return 1
                }
            fi
            echo "" >&2
            if [[ -z "$input" ]]; then
                if [[ "${AUTOVPN_TELEGRAM_RECONFIGURE:-0}" == 1 ]]; then
                    err "Telegram settings cancelled; existing settings were retained."
                    return 1
                fi
                warn "Telegram is not configured. Set it later in Tools > Telegram Settings."
                return 2
            fi
            valid_telegram_token "$input" && {
                token="$input"
                break
            }
            err "Invalid bot token format."
        done
        while true; do
            input=""
            read -rp "Telegram chat ID${chat:+ (Enter to keep current)}: " input || {
                err "Chat ID input is closed; settings were not saved."
                return 1
            }
            input="${input:-$chat}"
            valid_telegram_chat "$input" && {
                chat="$input"
                break
            }
            err "Chat ID must be a signed or unsigned integer."
        done
    fi
    # Token travels over stdin, never argv or log output.
    if ! printf '%s' "$token" | python3 -c '
import json, sys, urllib.request
try:
    with urllib.request.urlopen("https://api.telegram.org/bot" + sys.stdin.read() + "/getMe", timeout=15) as response:
        valid = json.load(response).get("ok") is True
except Exception:
    valid = False
sys.exit(0 if valid else 1)'; then
        err "Telegram authentication failed; settings were not replaced."
        return 1
    fi
    mkdir -p /etc/vpn || return 1
    candidate=$(mktemp /etc/vpn/.telegram.XXXXXX) || return 1
    if ! printf '# %s\nBOT_TOKEN=%s\nCHAT_ID=%s\n' "$COPYRIGHT_LINE" "$token" "$chat" >"$candidate" ||
        ! chmod 600 "$candidate" || ! mv -f "$candidate" /etc/vpn/telegram.conf; then
        rm -f "$candidate"
        return 1
    fi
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
install_state_get() { # install_state_get KEY -> DONE|FAILED or empty
    awk -v k="$1" '$1 == k { s = $2 } END { if (s != "") print s }' \
        "$INSTALL_STATE_FILE" 2>/dev/null || true
}
install_state_is_done() { # install_state_is_done KEY -> 0 if DONE
    [[ "$(install_state_get "$1")" == "DONE" ]]
}
install_state_count_done() { # -> number of DONE steps (0 if no file)
    awk '$2 == "DONE" { n++ } END { print n + 0 }' \
        "$INSTALL_STATE_FILE" 2>/dev/null || echo 0
}
install_state_set() { # install_state_set KEY DONE|FAILED — atomic
    local key="$1" status="$2" dir tmp
    dir="$(dirname "$INSTALL_STATE_FILE")"
    mkdir -p "$dir" 2>/dev/null || return 0
    tmp="$(mktemp "$dir/.install-state.XXXXXX" 2>/dev/null)" || return 0
    {
        [[ -f "$INSTALL_STATE_FILE" ]] ||
            printf '# AutoVPN-Pro install state — KEY STATUS UNIX-TIME\n'
        # Drop only the exact key (first field), never a substring of
        # another key.
        awk -v k="$key" '$1 != k' "$INSTALL_STATE_FILE" 2>/dev/null || true
        printf '%s %s %s\n' "$key" "$status" "$(date +%s)"
    } >"$tmp"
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
SKIPPED_MODULES=()
MODULE_DONE=0
MODULE_TOTAL=0
run_module() {
    local name="$1" script="$2"
    MODULE_DONE=$((MODULE_DONE + 1))
    local total="${MODULE_TOTAL:-0}"
    local head
    if ((total > 0)); then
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
        # v2.54: up to 3 attempts. Between attempts the environment is repaired
        # (dpkg/apt lock + half-configured packages, systemd reload) so a
        # transient mirror error / apt lock / flaky download does not leave the
        # module FAILED. Exit code 3 = "not supported on this server" (e.g.
        # Mieru on armv7): recorded SKIPPED, not retried, not counted as failed.
        local attempt=1 max_attempts="${AUTOVPN_MODULE_ATTEMPTS:-3}" rc=0 prompt_state
        prompt_state=$(mktemp) || {
            FAILED_MODULES+=("$name")
            install_state_set "$key" FAILED
            return 1
        }
        export AUTOVPN_PROMPT_STATE_FILE="$prompt_state"
        while :; do
            bash "$script"
            rc=$?
            ((rc == 0 || rc == 3)) && break
            if ((attempt >= max_attempts)); then break; fi
            warn "$name failed (attempt $attempt/$max_attempts) — repairing the environment and retrying in 10s..."
            repair_environment
            sleep 10
            attempt=$((attempt + 1))
            export AUTOVPN_RETRY=1
        done
        unset AUTOVPN_RETRY
        rm -f "$prompt_state"
        unset AUTOVPN_PROMPT_STATE_FILE
        if ((rc == 0)); then
            printf '\033[1;38;5;48m✔ %s installed.\033[0m\n' "$name" >&2
            install_state_set "$key" DONE
        elif ((rc == 3)); then
            warn "$name is not supported on this server (see the message above) — skipped."
            SKIPPED_MODULES+=("$name")
            install_state_set "$key" SKIPPED
        else
            warn "$name failed after $max_attempts attempts; continuing with the rest of the install."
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

# Verify privately, then replace the destination by rename. A failed download
# or checksum never truncates the executable used by the running service.
install_binary() {
    local source="$1" dest="$2" staged
    staged=$(mktemp "$dest.install.XXXXXX") || return 1
    if install -m 755 "$source" "$staged" && mv -f -- "$staged" "$dest"; then return 0; fi
    rm -f -- "$staged"
    return 1
}

download_verified_binary() {
    local url="$1" dest="$2" key="$3" soft="${4:-}" staged rc=0
    staged=$(mktemp "$dest.download.XXXXXX") || return 1
    download "$url" "$staged" && verify_sha256 "$staged" "$key" "$soft" &&
        chmod 755 "$staged" && mv -f -- "$staged" "$dest" || rc=$?
    rm -f -- "$staged"
    return "$rc"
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
    [[ -f "$_cf" ]] && {
        CHECKSUMS_FILE="$_cf"
        break
    }
done
# verify_sha256 FILE KEY [soft] — "soft" is for binaries downloaded from a FLOATING
# url (releases/latest, a git branch): upstream may legitimately publish a new
# build, so a hash mismatch warns instead of aborting the install (the old
# behaviour broke ZiVPN / UDP Custom on ARM whenever upstream updated). Set
# AUTOVPN_STRICT_CHECKSUMS=1 to make soft checks fatal again.
verify_sha256() {
    local file="$1" key="$2" soft="${3:-}" want="" got=""
    [[ -f "$file" ]] || {
        err "Cannot verify $key: file $file is missing."
        return 1
    }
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
    got=$(sha256sum "$file" 2>/dev/null | awk '{print $1}')
    if [[ "$got" == "$want" ]]; then
        step "SHA-256 verified for $key."
        return 0
    fi
    if [[ "$soft" == "soft" && "${AUTOVPN_STRICT_CHECKSUMS:-0}" != "1" ]]; then
        warn "SHA-256 differs for $key (floating upstream URL, newer build?) — expected $want, got ${got:-?}. Installing it anyway."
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
    if ! nginx -t >/dev/null 2>&1 || ! systemctl reload nginx 2>/dev/null; then
        warn "Nginx reload failed after adding /panel/."
    fi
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
enable_service() { # enable_service NAME
    systemctl daemon-reload 2>/dev/null || true
    systemctl enable "$1" >/dev/null 2>&1 || {
        err "Could not enable $1; installation would not survive reboot."
        return 1
    }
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

# verify_listener PROTO ADDR PORT [TIMEOUT] — poll until the
# listener appears (TIMEOUT seconds, default 30), then return 0;
# return 1 on timeout. PROTO is tcp or udp.
# Never restarts the service while polling: a service that is
# still starting up is killed by a restart, which re-opens the
# unbound window and makes the check fail forever. That is what
# happened live in the v2.54 fresh install — AnyTLS (E7) and the
# Web UI (E8) were both healthy and listening seconds after
# their 3x2s / 2x2s restart loops had already given up and
# failed the module. Callers that need a restart do ONE, only
# after the full wait, then poll again briefly.
verify_listener() {
    local proto="${1:-tcp}" addr="$2" port="$3" timeout="${4:-30}"
    local flag="-t" waited=0
    [[ "$proto" == "udp" ]] && flag="-u"
    while ((waited < timeout)); do
        if ss "${flag}ln" 2>/dev/null | grep -q "$addr:$port "; then
            return 0
        fi
        sleep 1
        waited=$((waited + 1))
    done
    return 1
}

# ==========================================================
#  v2.54 — portability + self-healing layer
#  Everything below exists so the SAME installer works on
#  Ubuntu 20.04 -> 26.04, Debian 10 -> 13+, and on amd64 /
#  arm64 / armv7 (Hostinger, Oracle Ampere ARM, any KVM VPS),
#  and so a failed step repairs itself instead of killing the
#  whole install.  Helpers never `exit` — they return a status.
# ==========================================================

# ---------- OS detection ----------
OS_ID=""
OS_VER=""
OS_CODENAME=""
OS_MAJOR=0
OS_LIKE=""
detect_os() {
    OS_ID=""
    OS_VER=""
    OS_CODENAME=""
    OS_MAJOR=0
    OS_LIKE=""
    if [[ -r /etc/os-release ]]; then
        OS_ID="$(
            . /etc/os-release 2>/dev/null
            printf '%s' "${ID:-}"
        )"
        OS_VER="$(
            . /etc/os-release 2>/dev/null
            printf '%s' "${VERSION_ID:-}"
        )"
        OS_CODENAME="$(
            . /etc/os-release 2>/dev/null
            printf '%s' "${VERSION_CODENAME:-}"
        )"
        OS_LIKE="$(
            . /etc/os-release 2>/dev/null
            printf '%s' "${ID_LIKE:-}"
        )"
    fi
    OS_MAJOR="${OS_VER%%.*}"
    [[ "$OS_MAJOR" =~ ^[0-9]+$ ]] || OS_MAJOR=0
}

# check_os_supported -> 0 supported (or tolerated), 1 refused.
# Supported: Ubuntu 20.04 -> 26.04 and Debian 10 and newer.
# Newer-than-tested releases only warn. AUTOVPN_ALLOW_UNSUPPORTED=1
# turns a refusal into a warning.
check_os_supported() {
    detect_os
    command -v apt-get >/dev/null 2>&1 || {
        err "apt-get not found — AutoVPN-Pro supports Ubuntu 20.04-26.04 and Debian 10+ only."
        return 1
    }
    local bad=0
    case "$OS_ID" in
        ubuntu)
            if ((OS_MAJOR < 20)); then
                bad=1
            elif ((OS_MAJOR > 26)); then
                warn "Ubuntu $OS_VER is newer than the tested range (20.04-26.04) — continuing."
            fi
            ;;
        debian)
            if ((OS_MAJOR > 0 && OS_MAJOR < 10)); then bad=1; fi
            ;;
        *)
            if [[ "$OS_LIKE" == *debian* || "$OS_LIKE" == *ubuntu* ]]; then
                warn "$OS_ID is a Debian/Ubuntu derivative — continuing (not officially tested)."
            else
                bad=1
            fi
            ;;
    esac
    if ((bad)); then
        if [[ "${AUTOVPN_ALLOW_UNSUPPORTED:-0}" == "1" ]]; then
            warn "Unsupported OS ($OS_ID $OS_VER) — continuing because AUTOVPN_ALLOW_UNSUPPORTED=1."
            return 0
        fi
        err "Unsupported OS: ${OS_ID:-unknown} ${OS_VER:-?}. Supported: Ubuntu 20.04-26.04, Debian 10+. (Override: AUTOVPN_ALLOW_UNSUPPORTED=1)"
        return 1
    fi
    return 0
}

# ---------- apt robustness ----------
# Fresh Ubuntu/Debian VPS images run unattended-upgrades / cloud-init
# on first boot and hold the dpkg lock for minutes; a plain apt call
# then fails with "Could not get lock". Wait for it.
apt_wait_lock() {
    local waited=0 max="${AUTOVPN_APT_LOCK_WAIT:-600}" busy
    while :; do
        busy=0
        pgrep -x apt >/dev/null 2>&1 && busy=1
        pgrep -x apt-get >/dev/null 2>&1 && busy=1
        pgrep -x dpkg >/dev/null 2>&1 && busy=1
        pgrep -x aptitude >/dev/null 2>&1 && busy=1
        # v2.55: the unattended-upgrade-shutdown --wait-for-signal daemon
        # also matches "unattended-upgrade", but it runs forever and never
        # holds the dpkg lock — waiting on it stalled fresh installs for
        # the full 600 s. Filter its command line out; a real upgrade run
        # (unattended-upgrade, no "shutdown") still sets busy.
        pgrep -af unattended-upgrade 2>/dev/null | grep -v shutdown | grep -q . && busy=1
        if ((busy == 0)) && command -v fuser >/dev/null 2>&1; then
            fuser /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock >/dev/null 2>&1 && busy=1
        fi
        ((busy == 0)) && return 0
        ((waited == 0)) && warn "Another package manager (unattended-upgrades / cloud-init) is running — waiting for it to finish..."
        if ((waited >= max)); then
            warn "Still locked after ${max}s — continuing anyway."
            return 1
        fi
        sleep 5
        waited=$((waited + 5))
    done
}

# fix_apt_sources — EOL Debian releases (10/buster, 11/bullseye...) are
# removed from deb.debian.org and security.debian.org; `apt update`
# then fails with 404 / "no longer has a Release file". Point them at
# archive.debian.org. Returns 0 when something was changed.
fix_apt_sources() {
    detect_os
    [[ "$OS_ID" == "debian" ]] || return 1
    case "$OS_CODENAME" in buster | stretch | jessie | bullseye) ;; *) return 1 ;; esac
    local changed=0 f
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list; do
        [[ -f "$f" ]] || continue
        if grep -Eq 'debian\.org|deb\.debian' "$f" && grep -Ev 'archive\.debian\.org' "$f" | grep -Eq 'debian\.org'; then
            cp -n "$f" "$f.autovpn-orig" 2>/dev/null || true
            sed -i -E \
                -e '/archive\.debian\.org/!s#https?://security\.debian\.org(/debian-security)?/?#http://archive.debian.org/debian-security/#g' \
                -e '/archive\.debian\.org/!s#https?://[A-Za-z0-9.-]*debian\.org/debian/?#http://archive.debian.org/debian/#g' \
                "$f"
            changed=1
        fi
    done
    if ((changed)); then
        mkdir -p /etc/apt/apt.conf.d
        printf 'Acquire::Check-Valid-Until "false";\n' >/etc/apt/apt.conf.d/98-autovpn-eol
        warn "Debian $OS_VER ($OS_CODENAME) is end-of-life — apt sources switched to archive.debian.org."
        return 0
    fi
    return 1
}

# repair_environment — safe to call any time; fixes the usual reasons an
# apt/dpkg step fails half way (interrupted dpkg, broken deps, stuck units).
repair_environment() {
    apt_wait_lock || true
    DEBIAN_FRONTEND=noninteractive dpkg --configure -a --force-confdef --force-confold </dev/null >/dev/null 2>&1 || true
    DEBIAN_FRONTEND=noninteractive apt-get -f install -y </dev/null >/dev/null 2>&1 || true
    systemctl daemon-reload >/dev/null 2>&1 || true
    local avail_mb
    avail_mb=$(df -Pm / 2>/dev/null | awk 'NR==2{print $4}')
    if [[ "$avail_mb" =~ ^[0-9]+$ ]] && ((avail_mb < 300)); then
        warn "Only ${avail_mb}MB free on / — installs may fail. Free some space (apt-get clean; journalctl --vacuum-size=50M)."
        apt-get clean >/dev/null 2>&1 || true
    fi
}

# pkg_has_candidate PKG -> 0 when apt knows an installable version.
pkg_has_candidate() {
    local c
    c="$(apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/{print $2}')"
    [[ -n "$c" && "$c" != "(none)" ]]
}

# ---------- network / system facts ----------
default_iface() {
    local i
    i="$(ip -4 route show default 2>/dev/null | awk '{for(k=1;k<=NF;k++) if($k=="dev"){print $(k+1); exit}}')"
    [[ -n "$i" ]] || i="$(ip -6 route show default 2>/dev/null | awk '{for(k=1;k<=NF;k++) if($k=="dev"){print $(k+1); exit}}')"
    printf '%s' "$i"
}

public_ip() {
    local u ip
    for u in https://api.ipify.org https://ifconfig.me/ip https://icanhazip.com https://ipv4.icanhazip.com; do
        ip="$(curl -4 -fsS --max-time 8 "$u" 2>/dev/null | tr -d '[:space:]')"
        [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] && {
            printf '%s' "$ip"
            return 0
        }
    done
    return 1
}

resolve_ipv4() { getent ahostsv4 "$1" 2>/dev/null | awk 'NR==1{print $1}'; }

# domain_dns_check DOMAIN — warns (never fails the install) when the
# domain does not point at this server: the #1 reason Let's Encrypt fails.
domain_dns_check() {
    local d="$1" dnsip pubip
    dnsip="$(resolve_ipv4 "$d")"
    pubip="$(public_ip || true)"
    if [[ -z "$dnsip" ]]; then
        warn "DNS: '$d' does not resolve yet. Create an A record -> ${pubip:-the server public IP} (DNS only / grey cloud)."
        return 1
    fi
    if [[ -n "$pubip" && "$dnsip" != "$pubip" ]]; then
        warn "DNS: '$d' resolves to $dnsip but this server is $pubip. If it is behind Cloudflare, switch the record to 'DNS only' (grey cloud) — otherwise Let's Encrypt validation can fail."
        return 1
    fi
    ok "DNS: $d -> $dnsip (matches this server)."
    return 0
}

ipv6_available() { [[ -r /proc/net/if_inet6 ]] && [[ "$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6 2>/dev/null || echo 0)" != "1" ]]; }

nginx_version_num() { # -> e.g. 1018001 for 1.18.1 (0 when unknown)
    local v
    v="$(nginx -v 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1)"
    [[ -n "$v" ]] || {
        echo 0
        return
    }
    awk -F. '{printf "%d", $1*1000000 + $2*1000 + $3}' <<<"$v"
}

# nginx_site_compat FILE — make a generated nginx site valid on EVERY
# nginx we may meet:
#  * nginx < 1.25.1 has no `http2 on;` directive (Ubuntu 20.04/22.04,
#    Debian 10-12 ship 1.14-1.22) -> `nginx -t` fails. Fold it into
#    `listen ... ssl http2;` there.
#  * nginx >= 1.25.1 deprecates `listen ... http2`; use `http2 on;`.
#  * hosts with IPv6 disabled cannot bind `listen [::]:...` -> drop them.
nginx_site_compat() {
    local f="${1:-/etc/nginx/conf.d/xray.conf}" ver
    [[ -f "$f" ]] || return 0
    ver="$(nginx_version_num)"
    if ((ver > 0 && ver < 1025001)); then
        sed -i -E '/^[[:space:]]*http2[[:space:]]+on;[[:space:]]*$/d' "$f"
        sed -i -E '/listen[^;]*443[^;]*ssl/{/http2/!s/ssl;/ssl http2;/}' "$f"
    else
        if ! grep -Eq '^[[:space:]]*http2[[:space:]]+on;' "$f" && grep -Eq 'listen[^;]*ssl[[:space:]]+http2;' "$f"; then
            sed -i -E 's/(listen[^;]*ssl)[[:space:]]+http2;/\1;/' "$f"
            sed -i -E '0,/(listen[^;]*443[^;]*ssl;)/s//\1\n    http2 on;/' "$f"
        else
            sed -i -E 's/(listen[^;]*ssl)[[:space:]]+http2;/\1;/' "$f"
        fi
    fi
    if ! ipv6_available; then
        sed -i -E '/^[[:space:]]*listen[[:space:]]+\[[^]]*\]/d' "$f"
        [[ -f /etc/nginx/conf.d/default.conf ]] && sed -i -E '/^[[:space:]]*listen[[:space:]]+\[[^]]*\]/d' /etc/nginx/conf.d/default.conf
    fi
    return 0
}

# free_web_ports — stop other web servers that squat on 80/443
# (Apache on Hostinger "LAMP" images, Caddy, lighttpd...).
free_web_ports() {
    local svc
    for svc in apache2 httpd caddy lighttpd; do
        if systemctl is-active --quiet "$svc" 2>/dev/null; then
            warn "$svc is using port 80/443 — stopping and disabling it (nginx needs them)."
            systemctl stop "$svc" >/dev/null 2>&1 || true
            systemctl disable "$svc" >/dev/null 2>&1 || true
        fi
    done
}

# ensure_swap — Go builds / BadVPN builds get OOM-killed on 512MB-1GB VPSes.
ensure_swap() {
    local mem_kb swap_kb f=/swapfile-autovpn
    mem_kb=$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null)
    swap_kb=$(awk '/^SwapTotal:/{print $2}' /proc/meminfo 2>/dev/null)
    [[ "$mem_kb" =~ ^[0-9]+$ && "$swap_kb" =~ ^[0-9]+$ ]] || return 0
    ((mem_kb < 1500000 && swap_kb < 500000)) || return 0
    if [[ ! -f "$f" ]]; then
        fallocate -l 1G "$f" 2>/dev/null || dd if=/dev/zero of="$f" bs=1M count=1024 status=none 2>/dev/null || return 0
        chmod 600 "$f"
        mkswap "$f" >/dev/null 2>&1 || {
            rm -f "$f"
            return 0
        }
    fi
    swapon "$f" >/dev/null 2>&1 && step "Low memory (${mem_kb}kB): temporary 1GB swap enabled for builds." || true
}

# ---------- firewall (OS level) ----------
# Oracle Cloud Ubuntu images ship iptables rules that REJECT everything
# except SSH — port 80 is closed, so Let's Encrypt validation (and every
# service) fails even though the cloud security list is open. Insert
# ACCEPT rules at the TOP of INPUT. Packets are seen AFTER the project's
# nat REDIRECT/DNAT, so the post-NAT ports are listed too.
open_firewall_ports() {
    local tcp="22 80 443 109 143 2082 2096 8443 9443" udp="53 5300 1194 2005 51820 5667 36712 443 500 4500 8443 9443 16491 16492 16493" p
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi '^Status: active'; then
        for p in $tcp; do ufw allow "$p/tcp" >/dev/null 2>&1 || true; done
        for p in $udp; do ufw allow "$p/udp" >/dev/null 2>&1 || true; done
        ufw allow proto esp from any to any >/dev/null 2>&1 || true
    fi
    if systemctl is-active --quiet firewalld 2>/dev/null && command -v firewall-cmd >/dev/null 2>&1; then
        for p in $tcp; do firewall-cmd --permanent --add-port="$p/tcp" >/dev/null 2>&1 || true; done
        for p in $udp; do firewall-cmd --permanent --add-port="$p/udp" >/dev/null 2>&1 || true; done
        firewall-cmd --reload >/dev/null 2>&1 || true
    fi
    local ipt
    for ipt in iptables ip6tables; do
        command -v "$ipt" >/dev/null 2>&1 || continue
        for p in $tcp; do
            "$ipt" -C INPUT -p tcp --dport "$p" -j ACCEPT 2>/dev/null || "$ipt" -I INPUT 1 -p tcp --dport "$p" -j ACCEPT 2>/dev/null || true
        done
        for p in $udp; do
            "$ipt" -C INPUT -p udp --dport "$p" -j ACCEPT 2>/dev/null || "$ipt" -I INPUT 1 -p udp --dport "$p" -j ACCEPT 2>/dev/null || true
        done
        "$ipt" -C INPUT -p esp -j ACCEPT 2>/dev/null || "$ipt" -I INPUT 1 -p esp -j ACCEPT 2>/dev/null || true
    done
    command -v netfilter-persistent >/dev/null 2>&1 && netfilter-persistent save >/dev/null 2>&1 || true
}

# Install the same NAT repair helper used by UDP Custom's restart hook.
configure_udp_gate() {
    local source_dir
    source_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../tools" && pwd)"
    install -m 755 "$source_dir/udp-gate.sh" /usr/local/sbin/autovpn-udp-gate || return 1
    bash /usr/local/sbin/autovpn-udp-gate "$@"
}

# ---------- Go toolchain ----------
# The stdlib-only WS binaries require this reviewed stable toolchain.
# Bump it with internal/go/go.mod and the three go-* checksum pins.
GO_MIN_VERSION="1.27.4"
_go_ok() {
    local g="$1" version major minor patch min_major min_minor min_patch
    [[ -x "$g" ]] || return 1
    version="$("$g" version 2>/dev/null)" || return 1
    version="$(awk '{print $3}' <<<"$version")"
    [[ "$version" =~ ^go([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || return 1
    major="${BASH_REMATCH[1]}"
    minor="${BASH_REMATCH[2]}"
    patch="${BASH_REMATCH[3]}"
    IFS=. read -r min_major min_minor min_patch <<<"$GO_MIN_VERSION"
    ((major > min_major || (major == min_major && minor > min_minor) || (\
    major == min_major && minor == min_minor && patch >= min_patch)))
}
ensure_go() {
    local g arch garch ver tgz staging want
    for g in /usr/local/go/bin/go "$(command -v go 2>/dev/null)" /usr/bin/go; do
        if [[ -n "$g" ]] && _go_ok "$g"; then
            PATH="$(dirname "$g"):$PATH"
            HOME="${HOME:-/root}"
            export PATH HOME
            return 0
        fi
    done
    arch="$(detect_arch)" || return 1
    case "$arch" in amd64) garch=amd64 ;; arm64) garch=arm64 ;; armv7) garch=armv6l ;; *) garch="" ;; esac
    if [[ -n "$garch" ]]; then
        ver="go$GO_MIN_VERSION"
        want=""
        [[ ! -r "$CHECKSUMS_FILE" ]] || want="$(awk -v k="go-$arch" '$2 == k { print $1; exit }' "$CHECKSUMS_FILE")"
        step "Installing verified Go toolchain $ver ($garch)..."
        if [[ "$want" =~ ^[a-fA-F0-9]{64}$ ]] && staging="$(mktemp -d /usr/local/.autovpn-go.XXXXXX)"; then
            tgz="$staging/toolchain.tar.gz"
            # Both sources must match the same pin. Keep downloads private,
            # and validate the new tree before moving a working installation.
            if { { download "https://go.dev/dl/${ver}.linux-${garch}.tar.gz" "$tgz" && verify_sha256 "$tgz" "go-$arch"; } ||
                { download "https://dl.google.com/go/${ver}.linux-${garch}.tar.gz" "$tgz" && verify_sha256 "$tgz" "go-$arch"; }; } &&
                tar -C "$staging" -xzf "$tgz" && _go_ok "$staging/go/bin/go"; then
                if [[ -e /usr/local/go || -L /usr/local/go ]] && ! mv /usr/local/go "$staging/previous-go"; then
                    warn "Could not move the previous Go toolchain."
                elif mv "$staging/go" /usr/local/go; then
                    rm -rf "$staging"
                    ln -sf /usr/local/go/bin/go /usr/local/bin/go
                    ln -sf /usr/local/go/bin/gofmt /usr/local/bin/gofmt
                    export PATH="/usr/local/go/bin:$PATH" HOME="${HOME:-/root}"
                    return 0
                elif [[ -e "$staging/previous-go" || -L "$staging/previous-go" ]] &&
                    ! mv "$staging/previous-go" /usr/local/go; then
                    err "Go installation and rollback failed; the previous toolchain is preserved at $staging/previous-go."
                    return 1
                fi
            fi
            rm -rf "$staging"
        fi
        warn "Could not install the verified Go toolchain — trying the distro package."
    fi
    run_with_progress "Installing Go (distro package)" apt-get install -y golang-go || true
    for g in /usr/local/go/bin/go "$(command -v go 2>/dev/null)" /usr/bin/go; do
        if [[ -n "$g" ]] && _go_ok "$g"; then
            PATH="$(dirname "$g"):$PATH"
            HOME="${HOME:-/root}"
            export PATH HOME
            return 0
        fi
    done
    warn "No supported Go toolchain found (need >= $GO_MIN_VERSION) — use the Python fallback."
    return 1
}

# Preserve the shared core across installer failures, including a late
# AnyTLS gate rejection. Account databases are never rolled back here.
singbox_install_begin() {
    installer_lock || return 1
    local i path
    mkdir -p /etc/vpn || return 1
    _SB_INSTALL_BACKUP=$(mktemp -d /etc/vpn/.singbox-install.XXXXXX) || return 1
    _SB_INSTALL_PATHS=(/usr/local/bin/sing-box /etc/sing-box/config.json
        /etc/systemd/system/sing-box.service /etc/vpn/anytls.conf /etc/vpn/tuic-installed)
    _SB_WAS_ACTIVE=0
    _SB_WAS_ENABLED=0
    systemctl is-active --quiet sing-box 2>/dev/null && _SB_WAS_ACTIVE=1
    systemctl is-enabled --quiet sing-box 2>/dev/null && _SB_WAS_ENABLED=1
    for i in "${!_SB_INSTALL_PATHS[@]}"; do
        path="${_SB_INSTALL_PATHS[$i]}"
        if [[ -L "$path" || (-e "$path" && ! -f "$path") ]]; then
            err "Cannot snapshot a non-regular sing-box install file: $path"
            rm -rf "$_SB_INSTALL_BACKUP"
            return 1
        fi
        if [[ -f "$path" ]] && ! cp -p "$path" "$_SB_INSTALL_BACKUP/$i"; then
            err "Could not back up sing-box; no installer changes were applied."
            rm -rf "$_SB_INSTALL_BACKUP"
            return 1
        fi
    done
    trap 'singbox_install_finish $?' EXIT
    systemctl stop sing-box >/dev/null 2>&1 || {
        if ((_SB_WAS_ACTIVE)); then
            err "Could not stop sing-box for installation."
            return 1
        fi
    }
    return 0
}

singbox_install_finish() {
    # _sb_failed is deliberately not named "failed": another helper in
    # this file already declares an array by that name.
    local rc="$1" i path staged _sb_failed=0
    if ((rc != 0)); then
        systemctl stop sing-box >/dev/null 2>&1 || true
        if ((! _SB_WAS_ENABLED)) && [[ -f /etc/systemd/system/sing-box.service ]]; then
            systemctl disable sing-box >/dev/null 2>&1 || _sb_failed=1
        fi
        for i in "${!_SB_INSTALL_PATHS[@]}"; do
            path="${_SB_INSTALL_PATHS[$i]}"
            if [[ -f "$_SB_INSTALL_BACKUP/$i" ]]; then
                staged=$(mktemp "$path.restore.XXXXXX") || {
                    _sb_failed=1
                    continue
                }
                if ! cp -p "$_SB_INSTALL_BACKUP/$i" "$staged" || ! mv -f "$staged" "$path"; then
                    rm -f "$staged"
                    _sb_failed=1
                fi
            else
                rm -f "$path" || _sb_failed=1
            fi
        done
        systemctl daemon-reload >/dev/null 2>&1 || _sb_failed=1
        if ((_SB_WAS_ENABLED)); then
            systemctl enable sing-box >/dev/null 2>&1 || _sb_failed=1
        fi
        if ((_SB_WAS_ACTIVE)); then
            if ! systemctl start sing-box >/dev/null 2>&1 ||
                ! systemctl is-active --quiet sing-box 2>/dev/null; then
                _sb_failed=1
            fi
        fi
        if ((_sb_failed)); then
            err "Sing-box rollback incomplete; private recovery files: $_SB_INSTALL_BACKUP"
            return 1
        fi
        warn "The previous sing-box files and service state were restored."
    fi
    rm -rf "$_SB_INSTALL_BACKUP"
}

# Check expiry, exact hostname and the keypair; file presence is insufficient.
certificate_usable() {
    openssl x509 -in "$2" -noout -checkend 0 >/dev/null 2>&1 &&
        openssl x509 -in "$2" -noout -checkhost "$1" >/dev/null 2>&1 &&
        python3 -c 'import ssl, sys; ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER).load_cert_chain(sys.argv[1], sys.argv[2])' "$2" "$3" >/dev/null 2>&1
}

# ---------- certificates ----------
# install_acme — pinned acme.sh (no curl|sh). 0 when ~/.acme.sh/acme.sh exists.
install_acme() {
    [[ -f ~/.acme.sh/acme.sh ]] && {
        chmod +x ~/.acme.sh/acme.sh 2>/dev/null || true
        return 0
    }
    local ACME_VER="3.1.1" tgz
    tgz="/tmp/acme.sh-${ACME_VER}.tar.gz"
    step "Installing acme.sh (pinned v$ACME_VER)..."
    command -v crontab >/dev/null 2>&1 || apt-get install -y cron >/dev/null 2>&1 || true
    systemctl enable --now cron >/dev/null 2>&1 || true
    if download "https://github.com/acmesh-official/acme.sh/archive/refs/tags/${ACME_VER}.tar.gz" "$tgz" &&
        [[ -s "$tgz" ]] && tar -tzf "$tgz" 2>/dev/null | grep -q "acme.sh-${ACME_VER}/acme.sh"; then
        rm -rf "/tmp/acme.sh-${ACME_VER}"
        tar -xzf "$tgz" -C /tmp 2>/dev/null || {
            err "Failed to extract the acme.sh archive."
            return 1
        }
        if grep -q 'PROJECT_NAME="acme.sh"' "/tmp/acme.sh-${ACME_VER}/acme.sh" 2>/dev/null; then
            (cd "/tmp/acme.sh-${ACME_VER}" && sh acme.sh --install >/dev/null 2>&1) || warn "acme.sh install reported an error."
            [[ -f ~/.acme.sh/acme.sh ]] && touch /etc/vpn/acme-project-installed 2>/dev/null || true
        else
            err "Downloaded acme.sh archive failed the marker check — refusing to run it."
        fi
        rm -rf "$tgz" "/tmp/acme.sh-${ACME_VER}"
    else
        err "Failed to download the pinned acme.sh ${ACME_VER} archive."
    fi
    [[ -f ~/.acme.sh/acme.sh ]] && {
        chmod +x ~/.acme.sh/acme.sh
        return 0
    }
    return 1
}

# make_selfsigned_cert DOMAIN — last-resort cert so EVERY service that
# reads /etc/xray/cert.crt still starts. Marked with /etc/vpn/cert-selfsigned
# so a later run (or tools/cert-renew.sh) replaces it with a real one.
make_selfsigned_cert() {
    local d="$1"
    install_gateway_helper || return 1
    python3 /etc/autoscriptvpn/tools/gateway.py selfsigned-certificate "$d"
}

# Install a stable hook before ACME records it (setup copies tools later).
install_gateway_helper() {
    local source_dir
    source_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../tools" && pwd)"
    mkdir -p /etc/autoscriptvpn/tools /etc/vpn/tls
    chmod 700 /etc/vpn/tls
    if [[ "$source_dir/gateway.py" != /etc/autoscriptvpn/tools/gateway.py ]]; then
        install -m 644 "$source_dir/gateway.py" /etc/autoscriptvpn/tools/gateway.py || return 1
    fi
}

# ACME writes a private staging pair. The hook validates key/SANs, promotes
# all live copies, and reloads every active TLS consumer with rollback.
install_certificate() {
    local d="$1"
    install_gateway_helper || return 1
    ~/.acme.sh/acme.sh --install-cert -d "$d" --ecc \
        --key-file /etc/vpn/tls/private.key --fullchain-file /etc/vpn/tls/cert.crt \
        --reloadcmd "python3 /etc/autoscriptvpn/tools/gateway.py deploy-certificate" || return 1
    chmod 600 /etc/vpn/tls/private.key
}

# obtain_certificate DOMAIN — Let's Encrypt (webroot) with retries, then
# ZeroSSL, then a self-signed fallback. Never aborts the install: the
# old code exited the whole Xray module on one ACME failure, which in
# turn killed stunnel / Hysteria2 / sing-box / Juicity (no cert file).
# Returns 0 = real certificate, 1 = self-signed fallback in place.
obtain_certificate() {
    local d="$1" ca attempt rc log names
    local -a domain_args=()
    install_gateway_helper || return 1
    names=$(python3 /etc/autoscriptvpn/tools/gateway.py domains "$d") || return 1
    while IFS= read -r name; do domain_args+=(-d "$name"); done <<<"$names"
    log="$(mktemp)"
    domain_dns_check "$d" || true
    install_acme || { warn "acme.sh unavailable."; }
    if [[ -f ~/.acme.sh/acme.sh ]]; then
        mkdir -p /var/www/html
        # Port 80 must answer: make sure nginx is up and the firewall is open.
        open_firewall_ports
        systemctl start nginx >/dev/null 2>&1 || true
        for ca in letsencrypt zerossl; do
            ~/.acme.sh/acme.sh --set-default-ca --server "$ca" >/dev/null 2>&1 || true
            ~/.acme.sh/acme.sh --register-account -m "admin@$d" --server "$ca" >/dev/null 2>&1 || true
            for attempt in 1 2 3; do
                step "Issuing SSL certificate for $d ($ca, attempt $attempt/3)..."
                ~/.acme.sh/acme.sh --issue "${domain_args[@]}" --webroot /var/www/html --keylength ec-256 >"$log" 2>&1
                rc=$?
                # rc 2 = "not due for renewal yet": the cert already exists — fine.
                if ((rc == 0 || rc == 2)) && [[ -f ~/.acme.sh/${d}_ecc/fullchain.cer ]]; then
                    if install_certificate "$d" >>"$log" 2>&1; then
                        rm -f "$log"
                        ok "SSL certificate issued for $d ($ca)."
                        return 0
                    fi
                fi
                warn "Certificate attempt failed. Last ACME output:"
                tail -n 8 "$log" 2>/dev/null | sed 's/^/    /' >&2
                # Rate-limited / unauthorized won't fix itself in 20s — go to the next CA.
                grep -qiE 'rateLimited|too many|unauthorized|NXDOMAIN|no valid IP' "$log" 2>/dev/null && ((attempt >= 2)) && break
                ((attempt < 3)) && sleep 20
            done
        done
    fi
    rm -f "$log"
    warn "Could not get a trusted certificate for $d."
    warn "Fix the cause (DNS A record -> this server, DNS-only/grey cloud, port 80 open in the cloud firewall), then run: bash /etc/autoscriptvpn/tools/cert-renew.sh"
    if [[ -s /etc/xray/cert.crt && -s /etc/xray/private.key ]] && openssl x509 -in /etc/xray/cert.crt -noout -checkend 86400 >/dev/null 2>&1 &&
        openssl x509 -in /etc/xray/cert.crt -noout -checkhost "$d" >/dev/null 2>&1 &&
        python3 -c 'import ssl; ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER).load_cert_chain("/etc/xray/cert.crt", "/etc/xray/private.key")' >/dev/null 2>&1; then
        warn "Keeping the existing certificate."
        return 1
    fi
    if make_selfsigned_cert "$d"; then
        warn "A SELF-SIGNED certificate was installed so all services still start. Clients must enable 'allow insecure' until a real certificate is issued."
        return 1
    fi
    err "Could not even create a self-signed certificate."
    return 2
}

# ---------- self-healing ----------
# Unit -> installer module. Used by heal_services() at the end of setup.sh.
HEAL_MAP=(
    "nginx:nginx" "xray:xray" "dropbear:ssh" "dropbear-ws:ssh" "stunnel-ws:ssh"
    "ws-dropbear:ssh" "ws-stunnel:ssh"
    "udpgw:ssh" "udp-custom:ssh" "stunnel4:stunnel" "wg-quick@wg0:wg"
    "zivpn:zivpn" "openvpn-server@server:openvpn" "slowdns:slowdns"
    "dns-router:dnsboost" "slowdns2:dnsboost" "slipstream:slipstream" "hysteria-server:hysteria"
    "slowdns-xray:slowdns-xray"
    "hysteria1-server:hysteria1"
    "sing-box:anytls" "juicity-server:juicity" "mita:mieru"
    "strongswan-starter:ikev2" "strongswan:ikev2" "haproxy:haproxy" "autovpn-webui:webui"
)
HEALED_REPORT=()
# heal_services — for every installed service that is not running:
# reset-failed + restart; if it still fails, show the reason and re-run
# its installer module once (modules are idempotent). Never aborts.
heal_services() {
    local pair unit mod rerun=" " i
    step "Self-check: verifying every service..."
    # A broken cert chain is the most common root cause — fix it first.
    if [[ ! -s /etc/xray/cert.crt || ! -s /etc/xray/private.key ]]; then
        local d
        d="$(tr -d '[:space:]' </etc/xray/domain 2>/dev/null)"
        [[ -n "$d" ]] && obtain_certificate "$d" || true
    fi
    open_firewall_ports
    for pair in "${HEAL_MAP[@]}"; do
        unit="${pair%%:*}"
        mod="${pair##*:}"
        # Optional addons are never provisioned by the default setup heal pass.
        if [[ "$mod" == openvpn && ! -f /etc/openvpn/server/server.conf ]]; then continue; fi
        if [[ "$mod" == ikev2 ]] && { [[ ! -f /etc/ipsec.conf || ! -f /etc/ikev2/users.db ]]; }; then continue; fi
        systemctl cat "$unit" >/dev/null 2>&1 || continue
        systemctl is-active --quiet "$unit" 2>/dev/null && continue
        # Do not start disabled alternatives (especially Go/Python WS pairs)
        # or services deliberately stopped by the operator. Failed starts are
        # enabled by enable_service before the installer returns failure.
        systemctl is-enabled "$unit" >/dev/null 2>&1 || continue
        [[ "$unit" == "haproxy" && ! -f /etc/haproxy/haproxy.cfg ]] && continue
        warn "Service '$unit' is not running — trying to recover it..."
        systemctl reset-failed "$unit" >/dev/null 2>&1 || true
        timeout 60 systemctl restart "$unit" >/dev/null 2>&1 || true
        for i in 1 2 3 4 5 6; do
            systemctl is-active --quiet "$unit" 2>/dev/null && break
            sleep 2
        done
        if [[ "$unit" == "mita" ]]; then mita start >/dev/null 2>&1 || true; fi
        if systemctl is-active --quiet "$unit" 2>/dev/null; then
            ok "'$unit' recovered after restart."
            HEALED_REPORT+=("$unit: recovered by restart")
            continue
        fi
        journalctl -u "$unit" -n 6 --no-pager 2>/dev/null | sed 's/^/    /' >&2 || true
        if [[ "$rerun" != *" $mod "* && -f "$SCRIPT_DIR/install/$mod.sh" ]]; then
            rerun+="$mod "
            warn "Re-running the '$mod' installer to repair '$unit'..."
            repair_environment
            if AUTOVPN_RETRY=1 bash "$SCRIPT_DIR/install/$mod.sh" >/dev/null 2>&1 </dev/null ||
                AUTOVPN_RETRY=1 bash "$SCRIPT_DIR/install/$mod.sh" </dev/null; then
                install_state_set "$mod" DONE
            fi
        fi
        systemctl reset-failed "$unit" >/dev/null 2>&1 || true
        timeout 60 systemctl restart "$unit" >/dev/null 2>&1 || true
        sleep 3
        if systemctl is-active --quiet "$unit" 2>/dev/null; then
            ok "'$unit' repaired by re-running '$mod'."
            HEALED_REPORT+=("$unit: repaired by reinstalling module $mod")
        else
            warn "'$unit' is still down — see: journalctl -u $unit -n 50"
            HEALED_REPORT+=("$unit: STILL DOWN (journalctl -u $unit)")
        fi
    done
}

# Shared installer lifecycle helpers also support standalone module runs.
source "$(dirname "${BASH_SOURCE[0]}")/transaction.sh"
source "$(dirname "${BASH_SOURCE[0]}")/deploy.sh"
