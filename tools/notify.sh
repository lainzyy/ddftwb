#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - tools/notify.sh
#  Sends Telegram alerts to the admin when a user is about to
#  hit a limit or expire. Run by cron (see install/limits.sh).
#
#  Alerts (one per user per condition per day, so the admin is
#  not spammed — the last-sent date is kept in
#  /etc/vpn/notify-state/):
#   - GB used >= 80% of the data limit  -> "approaching limit"
#   - GB used >= 100% of the data limit -> "limit reached"
#   - Expiry in 3 days or less          -> "expiring soon"
#   - Expiry today or already past      -> "expired"
#  Users with no limit (0 = Unlimited) or no expiry
#  ("unlimited") are skipped for that check.
#
#  Needs the Telegram bot configured in /etc/vpn/telegram.conf
#  (BOT_TOKEN + CHAT_ID). If it is not configured, this script
#  exits silently — the bot must be set up first (see
#  Tools > Telegram Settings in the menu).
# ==========================================================
set -u
USERS_DIR="/etc/vpn/users"
USAGE_DIR="/etc/vpn/usage"
STATE_DIR="/etc/vpn/notify-state"
TG_CONF="/etc/vpn/telegram.conf"
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

# Telegram not configured yet -> nothing to send to.
[[ -f "$TG_CONF" ]] || exit 0
BOT_TOKEN=$(sed -n 's/^BOT_TOKEN=//p' "$TG_CONF")
CHAT_ID=$(sed -n 's/^CHAT_ID=//p' "$TG_CONF")
[[ "$BOT_TOKEN" =~ ^[0-9]+:[A-Za-z0-9_-]+$ && "$CHAT_ID" =~ ^-?[0-9]+$ ]] || exit 0

mkdir -p "$STATE_DIR"

# _gb_used USER -> GB used (float, 2 decimals) from the usage file
_gb_used() {
    local file="$USAGE_DIR/$1.json" bytes=0
    [[ -f "$file" ]] || {
        echo "0"
        return
    }
    bytes=$(grep -o '"used_bytes"[[:space:]]*:[[:space:]]*[0-9]*' "$file" | grep -o '[0-9]*$' || echo 0)
    [[ -z "$bytes" ]] && bytes=0
    awk -v b="$bytes" 'BEGIN { printf "%.2f", b / 1073741824 }'
}

# _send TEXT — post one message to the admin chat.
# The text uses \n escapes; printf '%b' turns them into real
# newlines before curl URL-encodes the whole message.
_send() {
    local msg
    msg=$(printf '%b' "$1")
    curl -s -m 15 "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" \
        -d "chat_id=${CHAT_ID}" -d "parse_mode=HTML" \
        --data-urlencode "text=$msg" >/dev/null 2>&1 || true
}

# _once USER CONDITION — true only if this alert was NOT already
# sent today (marks it sent). Guards against cron spam.
_once() {
    local f="$STATE_DIR/$1.$2" today
    today=$(date +%F)
    if [[ -f "$f" ]] && [[ "$(cat "$f" 2>/dev/null)" == "$today" ]]; then
        return 1
    fi
    echo "$today" >"$f" 2>/dev/null || true
    return 0
}

TODAY_EPOCH=$(date +%s)
# The glob covers *.locked too, so the *.locked check below actually
# runs: locked users are skipped (they already got a "limit reached"
# alert when they were locked). A bare *.json glob never yields a
# name ending in .locked, so the check used to be dead code.
for rec in "$USERS_DIR"/*.json "$USERS_DIR"/*.locked; do
    [[ -f "$rec" ]] || continue
    user=$(basename "$rec" .json)
    [[ "$user" == *.locked ]] && continue
    proto=$(user_field "$user" protocol)
    gb_limit=$(user_field "$user" data_limit_gb)
    expiry=$(user_field "$user" expiry)
    [[ -z "$gb_limit" ]] && gb_limit=0
    [[ -z "$expiry" ]] && expiry="unlimited"

    # --- Data limit alerts ---
    if [[ "$gb_limit" != "0" ]] && [[ "$gb_limit" =~ ^[0-9]+$ ]]; then
        used=$(_gb_used "$user")
        pct=$(awk -v u="$used" -v l="$gb_limit" 'BEGIN { printf "%d", (l > 0) ? (u / l * 100) : 0 }')
        if ((pct >= 100)); then
            if _once "$user" "limit-reached"; then
                _send "⚠️ <b>Data limit reached</b>\nUser: <code>$user</code> ($proto)\nUsed: <b>$used GB</b> / $gb_limit GB ($pct%)\nThe account is now locked until the limit is raised."
            fi
        elif ((pct >= 80)); then
            if _once "$user" "limit-80"; then
                _send "⚠️ <b>Data limit almost reached</b>\nUser: <code>$user</code> ($proto)\nUsed: <b>$used GB</b> / $gb_limit GB ($pct%)\nRaise the limit or the account will lock at 100%."
            fi
        fi
    fi

    # --- Expiry alerts ---
    if [[ "$expiry" != "unlimited" ]] && date -d "$expiry" +%s >/dev/null 2>&1; then
        exp_epoch=$(date -d "$expiry" +%s)
        days_left=$(((exp_epoch - TODAY_EPOCH) / 86400))
        if ((days_left < 0)); then
            if _once "$user" "expired"; then
                _send "⏰ <b>Account expired</b>\nUser: <code>$user</code> ($proto)\nExpired on: $expiry\nThe account will be removed by the daily cleanup."
            fi
        elif ((days_left <= 3)); then
            if _once "$user" "expiring"; then
                if ((days_left == 0)); then
                    _send "⏰ <b>Account expires today</b>\nUser: <code>$user</code> ($proto)\nExpiry: $expiry\nRenew it from the menu to keep it working."
                else
                    _send "⏰ <b>Account expiring soon</b>\nUser: <code>$user</code> ($proto)\nExpiry: $expiry ($days_left days left)\nRenew it from the menu to keep it working."
                fi
            fi
        fi
    fi
done
