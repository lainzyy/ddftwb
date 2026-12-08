#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - THEME
#  Shared palette + UI helpers (256-colour terminals)
#  Installed to /etc/autoscriptvpn/theme.sh by setup.sh
# ==========================================================

THEME_OWNER="Eng. Abdelrahman Rabie"
THEME_NAME="AutoVPN-Pro"
# Real installed version for the banner (was a static "V2.0" even as the
# script moved on to 2.49/2.50). Read from the installed VERSION file,
# fall back to the repo checkout, then to "unknown". Normalized to the
# "vX.Y" display form (the VERSION file holds e.g. "2.50").
_read_version() {
    local _v="" _f
    for _f in /etc/autoscriptvpn/VERSION /root/AutoVPN-Pro/VERSION ./VERSION; do
        if [[ -f "$_f" ]]; then
            _v=$(tr -d ' \t\r\n' <"$_f" 2>/dev/null)
            [[ -n "$_v" ]] && break
        fi
    done
    [[ -z "$_v" ]] && _v="unknown"
    case "$_v" in
        [0-9]*) _v="v$_v" ;;
    esac
    printf '%s' "$_v"
}
THEME_EDITION="$(_read_version)"
TW=46 # inner width of boxes

# ---------- palette ----------
NC='\033[0m'
# Exported: every palette entry is a public token consumed by the menus,
# account scripts and tools that source this file at runtime.
export BOLD='\033[1m'
export VIOLET='\033[1;38;5;99m'
export PURPLE='\033[1;38;5;135m'
export ORCHID='\033[1;38;5;171m'
MAGENTA='\033[1;38;5;201m'
PINK='\033[1;38;5;213m'
GOLD='\033[1;38;5;220m'
AQUA='\033[1;38;5;51m'
NEON='\033[1;38;5;48m'
ROSE='\033[1;38;5;203m'
# v2.48: GREEN/RED aliases — submenus (m-hysteria, m-anytls, ...) use
# ${GREEN}ONLINE${NC} / ${RED}OFFLINE${NC}; without these the status
# rendered uncoloured (empty variables).
export GREEN="$NEON"
export RED="$ROSE"
SNOW='\033[1;38;5;231m'
GREY='\033[0;38;5;245m'
BG_TITLE='\033[48;5;54;1;38;5;231m'

# ---------- gradient (violet -> magenta -> pink) ----------
GRAD=(57 93 129 165 201 207)

# character length that works in any locale (UTF-8 or C/POSIX)
_ulen() { printf '%s' "$1" | LC_ALL=C tr -d '\200-\277' | LC_ALL=C wc -c | tr -d ' '; }

_gc() { printf '\033[1;38;5;%sm' "$1"; }

# grad_line LEFT FILL RIGHT
grad_line() {
    local i idx out=""
    out+="$(_gc "${GRAD[0]}")$1"
    for ((i = 0; i < TW; i++)); do
        idx=$((i * ${#GRAD[@]} / TW))
        out+="$(_gc "${GRAD[$idx]}")$2"
    done
    out+="$(_gc "${GRAD[${#GRAD[@]} - 1]}")$3${NC}"
    printf '%b\n' "$out"
}

# center_row "text" [colour]   -> ║   text   ║
center_row() {
    local text="$1" color="${2:-$SNOW}"
    local len
    len=$(_ulen "$text")
    local pad=$((TW - len))
    ((pad < 0)) && pad=0
    local l=$((pad / 2))
    local r=$((pad - l))
    printf '%b║%*s%b%s%b%*s%b║%b\n' \
        "$(_gc "${GRAD[0]}")" "$l" "" "$color" "$text" "$NC" "$r" "" \
        "$(_gc "${GRAD[${#GRAD[@]} - 1]}")" "$NC"
}

# theme_banner ["subtitle"]  -> product name + optional subtitle (sub-menus)
theme_banner() {
    grad_line "╔" "═" "╗"
    center_row "✦  ${THEME_NAME}  ✦" "$GOLD"
    [[ -n "$1" ]] && center_row "$1" "$AQUA"
    grad_line "╚" "═" "╝"
}

# theme_banner_main -> product name + developer + Telegram + edition (main menu)
theme_banner_main() {
    grad_line "╔" "═" "╗"
    center_row "✦  ${THEME_NAME}  ✦" "$GOLD"
    center_row "Developer: ${THEME_OWNER}" "$AQUA"
    center_row "Telegram: @PacketBreaker" "$AQUA"
    center_row "Edition ${THEME_EDITION}" "$PINK"
    grad_line "╚" "═" "╝"
}

# theme_section "TITLE"   -> ┏━━━━━ TITLE ━━━━━┓  (gradient)
theme_section() {
    local title=" $1 "
    local len
    len=$(_ulen "$title")
    local rest=$((TW - len))
    ((rest < 2)) && rest=2
    local l=$((rest / 2))
    local r=$((rest - l))
    local i out=""
    out+="$(_gc "${GRAD[0]}")┏"
    for ((i = 0; i < l; i++)); do
        out+="$(_gc "${GRAD[$((i * ${#GRAD[@]} / (l + 1)))]}")━"
    done
    out+="${GOLD}${title}"
    for ((i = 0; i < r; i++)); do
        out+="$(_gc "${GRAD[$((${#GRAD[@]} - 1 - i * ${#GRAD[@]} / (r + 1)))]}")━"
    done
    out+="$(_gc "${GRAD[${#GRAD[@]} - 1]}")┓${NC}"
    printf '%b\n' "$out"
}

# theme_end  -> ┗━━━━━━━━━━┛
theme_end() { grad_line "┗" "━" "┛"; }

# theme_rule -> plain gradient divider
theme_rule() { grad_line "━" "━" "━"; }

# theme_title "TEXT"  -> coloured title bar
theme_title() {
    local len
    len=$(_ulen "$1")
    local l=$(((TW + 2 - len) / 2))
    local r=$((TW + 2 - len - l))
    printf '%b%*s%s%*s%b\n' "$BG_TITLE" "$l" "" "$1" "$r" "" "$NC"
}

# theme_item KEY "Label"   ->   ❮1❯  Label
theme_item() {
    printf '  %b❮%b%s%b❯%b  %b%s%b\n' \
        "$MAGENTA" "$GOLD" "$1" "$MAGENTA" "$NC" "$SNOW" "$2" "$NC"
}

# theme_kv "Label" "Value"
theme_kv() {
    printf ' %b%-12s%b: %b%s%b\n' "$AQUA" "$1" "$NC" "$SNOW" "$2" "$NC"
}

# _center_on WIDTH TEXT COLOUR -> TEXT centered in WIDTH columns.
_center_on() {
    local w="$1" text="$2" color="${3:-$SNOW}"
    local len
    len=$(_ulen "$text")
    local pad=$((w - len))
    ((pad < 0)) && pad=0
    local l=$((pad / 2))
    printf '%b%*s%s%b\n' "$color" "$l" "" "$text" "$NC"
}

# theme_footer -> credit lines, centered on the terminal.
# The copyright line is 57 chars, wider than the 48-wide menu
# box, so centering it on the box would overflow it on one side
# (that is how the old footer looked broken). Centering on the
# terminal keeps both lines exactly as written and properly
# aligned under the menu. No border here: the menu already
# prints its bottom border (theme_end) just above.
theme_footer() {
    local w
    w=$(tput cols 2>/dev/null || echo 80)
    [[ "$w" =~ ^[0-9]+$ ]] || w=80
    ((w < 60)) && w=60
    _center_on "$w" "2026//ddftwb" "$GREY"
    _center_on "$w" "Telegram: @PacketBreaker" "$GREY"
}

# status helpers
theme_ok() { printf '%b[ OK ]%b %s\n' "$NEON" "$NC" "$1"; }
theme_warn() { printf '%b[ ! ]%b %s\n' "$GOLD" "$NC" "$1"; }
theme_err() { printf '%b[ X ]%b %s\n' "$ROSE" "$NC" "$1"; }
theme_info() { printf '%b[ i ]%b %s\n' "$AQUA" "$NC" "$1"; }

# ==========================================================
#  Network info helpers (cached, multi-provider fallback)
#  Free IP-info APIs, no key required. Each provider is tried
#  in order with a short timeout; the first usable answer wins.
#  The result is cached per IP for 7 days, so the menu never
#  calls an API on every redraw and never hangs on a dead API.
#  If every provider fails or is rate-limited, the caller gets
#  "(unknown)" and the menu keeps working.
#
#  Providers and their real response fields (verified):
#   1. ipwho.is    GET https://ipwho.is/{ip}
#      JSON: {"connection":{"isp":"<name>","org":"...","asn":...}}
#      (free tier 10,000 requests/month, no key, HTTPS)
#   2. ipinfo.io   GET https://ipinfo.io/{ip}/json
#      JSON: {"org":"AS12345 <name>", ...}  (the "AS<number> " prefix
#      is stripped; free tier 50,000 requests/month, no key)
#   3. freeipapi.com  GET https://freeipapi.com/api/json/{ip}
#      JSON: {"asnOrganization":"<name>", ...}  (no "isp" field in
#      this API, so the ASN organisation name is used)
#   4. ipapi.co    GET https://ipapi.co/{ip}/org/
#      Plain text: the organisation name, one line.
# ==========================================================
CACHE_DIR="/etc/autoscriptvpn/cache"

_cache_read() { # _cache_read FILE MAX_AGE_SECONDS
    [[ -s "$1" ]] || return 1
    local age=$(($(date +%s) - $(stat -c %Y "$1" 2>/dev/null || echo 0)))
    ((age <= $2)) || return 1
    cat "$1"
}

_cache_write() { # _cache_write FILE VALUE
    mkdir -p "$CACHE_DIR" 2>/dev/null && printf '%s' "$2" >"$1" 2>/dev/null
}

_valid_line() { # reject JSON / error pages / empty / too long
    [[ -n "$1" && ${#1} -le 80 && "$1" != *"{"* && "$1" != *"<"* &&
        "$1" != *"rate limit"* && "$1" != *"Rate limit"* &&
        "$1" != *"error"* && "$1" != *"fail"* ]]
}

# _json_field BODY FIELD -> value of "FIELD":"value" (first match)
_json_field() {
    printf '%s' "$1" | grep -o "\"$2\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" |
        head -n1 | sed 's/^"[^"]*":[[:space:]]*"//; s/"$//'
}

get_public_ip() {
    local ip url
    ip=$(_cache_read "$CACHE_DIR/ip" 600) && {
        printf '%s' "$ip"
        return
    }
    for url in https://ipv4.icanhazip.com https://api.ipify.org https://ifconfig.me/ip https://checkip.amazonaws.com; do
        ip=$(curl -s --max-time 4 "$url" 2>/dev/null | tr -d '[:space:]')
        if [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
            _cache_write "$CACHE_DIR/ip" "$ip"
            printf '%s' "$ip"
            return
        fi
    done
    printf '%s' "N/A"
}

# get_isp IP  -> hosting company / ISP name (cached per IP for 7 days)
get_isp() {
    local ip="$1" cached isp body
    [[ -z "$ip" || "$ip" == "N/A" ]] && {
        printf '%s' "(unknown)"
        return
    }
    if cached=$(_cache_read "$CACHE_DIR/isp" 604800) && [[ "${cached%%|*}" == "$ip" ]]; then
        printf '%s' "${cached#*|}"
        return
    fi

    # v2.48: ip-api.com dropped — its free tier is plain HTTP only,
    # so keeping it as a fallback leaked the queried IP over HTTP.
    # The remaining providers below are all HTTPS.

    # 1. ipwho.is — JSON {"connection":{"isp":"..."}}
    body=$(curl -s --max-time 4 "https://ipwho.is/${ip}" 2>/dev/null)
    isp=$(_json_field "$body" "isp")
    if _valid_line "$isp"; then
        _cache_write "$CACHE_DIR/isp" "${ip}|${isp}"
        printf '%s' "$isp"
        return
    fi

    # 2. ipinfo.io — JSON {"org":"AS12345 Name"}
    body=$(curl -s --max-time 4 "https://ipinfo.io/${ip}/json" 2>/dev/null)
    isp=$(_json_field "$body" "org")
    isp=$(printf '%s' "$isp" | sed -E 's/^AS[0-9]+[[:space:]]+//')
    if _valid_line "$isp"; then
        _cache_write "$CACHE_DIR/isp" "${ip}|${isp}"
        printf '%s' "$isp"
        return
    fi

    # 3. freeipapi.com — JSON {"asnOrganization":"..."}
    body=$(curl -s --max-time 4 "https://freeipapi.com/api/json/${ip}" 2>/dev/null)
    isp=$(_json_field "$body" "asnOrganization")
    if _valid_line "$isp"; then
        _cache_write "$CACHE_DIR/isp" "${ip}|${isp}"
        printf '%s' "$isp"
        return
    fi

    # 4. ipapi.co — plain text organisation name
    isp=$(curl -s --max-time 4 "https://ipapi.co/${ip}/org/" 2>/dev/null | tr -d '\r\n')
    if _valid_line "$isp"; then
        _cache_write "$CACHE_DIR/isp" "${ip}|${isp}"
        printf '%s' "$isp"
        return
    fi

    # Reverse DNS as a last offline fallback
    isp=$(getent hosts "$ip" 2>/dev/null | awk '{print $2}' | awk -F. 'NF>=2{print $(NF-1)"."$NF}')
    if _valid_line "$isp"; then
        printf '%s' "$isp"
        return
    fi
    printf '%s' "(unknown)"
}
