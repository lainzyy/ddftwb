#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - tools/usage.sh
#  Usage / consumption monitoring (CLI): per client, for every
#  protocol — GB limit, GB used, GB remaining.
#  Numbers come ONLY from /etc/vpn/usage/*.json (real measured
#  usage, see tools/usage-collect.sh). Nothing is estimated.
#  Protocols with no per-user counter (anytls, tuic, juicity,
#  zivpn) show "n/a" instead of a false 0.00 GB.
#  Also offers GB-limit mode: set/edit the data limit per user.
#  Usage: usage.sh [set-limit]
# ==========================================================
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

USAGE_DIR="/etc/vpn/usage"

# _gb_used USER -> GB used with 2 decimals
_gb_used() {
    local file="$USAGE_DIR/$1.json" bytes=0
    [[ -f "$file" ]] || {
        echo "0.00"
        return
    }
    bytes=$(grep -o '"used_bytes"[[:space:]]*:[[:space:]]*[0-9]*' "$file" | tail -n 1 | grep -o '[0-9]*$' || echo 0)
    [[ -z "$bytes" ]] && bytes=0
    awk -v b="$bytes" 'BEGIN { printf "%.2f", b / 1073741824 }'
}

# _usage_available USER PROTOCOL -> 1 when per-user usage is actually
# measured for this user, 0 when the protocol has no counter (see
# tools/usage-collect.sh) — those users show "n/a", never 0.00 GB.
# SSH/Xray users always have real counters; for the .db protocols the
# flag in the usage file decides (missing file = not yet measured).
_usage_available() {
    case "$2" in
        ssh | vmess | vless | trojan | ssws | reality)
            echo 1
            return
            ;;
    esac
    local file="$USAGE_DIR/$1.json"
    [[ -f "$file" ]] || {
        echo 0
        return
    }
    grep -q '"usage_available"[[:space:]]*:[[:space:]]*true' "$file" 2>/dev/null && echo 1 || echo 0
}

show_usage() {
    clear
    theme_banner "USAGE MONITORING"
    echo ""
    echo "GB used is measured by real counters (Xray statistics API"
    echo "for V2Ray users, Reality included; iptables accounting for"
    echo "SSH users; Hysteria2 Traffic Stats API; Mieru metrics;"
    echo "IKEv2 CHILD_SA counters) and collected every 5 minutes."
    echo "Protocols with no per-user counter (AnyTLS, TUIC, Juicity,"
    echo "ZiVPN) show n/a instead of a false 0.00 GB. Nothing here"
    echo "is estimated."
    echo ""
    printf ' %-18s %-8s %12s %12s %12s %s\n' "USERNAME" "PROTOCOL" "LIMIT GB" "USED GB" "LEFT GB" "STATUS"
    theme_rule
    local any=0
    for rec in /etc/vpn/users/*.json; do
        [[ -f "$rec" ]] || continue
        local user proto gb used left status avail
        user=$(basename "$rec" .json)
        proto=$(user_field "$user" protocol)
        gb=$(user_field "$user" data_limit_gb)
        [[ -z "$gb" ]] && gb=0
        avail=$(_usage_available "$user" "$proto")
        if [[ "$avail" == "0" ]]; then
            printf ' %-18s %-8s %12s %12s %12s %s\n' "$user" "$proto" "$gb" "n/a" "n/a" "n/a"
            any=1
            continue
        fi
        used=$(_gb_used "$user")
        if [[ "$gb" == "0" ]]; then
            left="Unlimited"
            status="OK"
        else
            left=$(awk -v l="$gb" -v u="$used" 'BEGIN { r = l - u; if (r < 0) r = 0; printf "%.2f", r }')
            if awk -v u="$used" -v l="$gb" 'BEGIN { exit (u >= l) ? 0 : 1 }'; then status="LIMIT REACHED"; else status="OK"; fi
        fi
        printf ' %-18s %-8s %12s %12s %12s %s\n' "$user" "$proto" "$gb" "$used" "$left" "$status"
        any=1
    done
    [[ "$any" == "0" ]] && echo "No users yet."
    theme_rule
    echo ""
}

if [[ "${1:-}" == "set-limit" ]]; then
    show_usage
    echo "Set a data limit (GB-limit mode, 0 = Unlimited):"
    echo ""
    mapfile -t _users < <(for _f in /etc/vpn/users/*.json; do
        [[ -f "$_f" ]] || continue
        basename "$_f" .json
    done)
    if [[ ${#_users[@]} -eq 0 ]]; then
        theme_err "No users found."
        pause
        exec menu
    fi
    i=1
    for u in "${_users[@]}"; do
        printf '  %s) %s\n' "$i" "$u"
        ((i++))
    done
    echo ""
    read -rp "Number (0 to cancel): " num
    [[ "$num" =~ ^[0-9]+$ ]] || {
        theme_err "Invalid number."
        exit 1
    }
    [[ "$num" == "0" ]] && exec menu
    [[ "$num" -ge 1 && "$num" -le ${#_users[@]} ]] || {
        theme_err "Number out of range."
        exit 1
    }
    user="${_users[$((num - 1))]}"
    read -rp "New data limit in GB for $user (0 = Unlimited): " gb
    [[ "$gb" =~ ^[0-9]+$ ]] || {
        theme_err "Invalid limit."
        exit 1
    }
    proto=$(user_field "$user" protocol)
    uuid=$(user_field "$user" uuid)
    exp=$(user_field "$user" expiry)
    conn=$(user_field "$user" conn_limit)
    user_record "$user" "$proto" "$uuid" "${exp:-unlimited}" "$gb" "${conn:-0}"
    echo ""
    theme_ok "Data limit for $user set to $gb GB."
    echo ""
    pause
    exec menu
fi

show_usage
echo "  1) Set a data limit (GB-limit mode)"
echo "  x) Back to main menu"
echo ""
read -rp "Choice: " choice
case "$choice" in
    1) exec bash "$0" set-limit ;;
    x) exec menu ;;
    *) exec menu ;;
esac
