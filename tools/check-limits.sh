#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - tools/check-limits.sh
#  Enforces data + connection limits every 10 minutes (cron).
#
#  Honest mechanism (see README):
#   - Data: GB used comes from /etc/vpn/usage/<user>.json
#     (tools/usage-collect.sh, real counters). When used >=
#     limit and the limit is > 0, the account is LOCKED:
#     SSH users get `usermod -L` + all sessions killed;
#     Xray users are removed from the Xray config (their
#     record is kept, marked locked, so raising the limit
#     re-adds them — see tools/limits.sh unlock).
#     A locked account is UNLOCKED automatically by the next
#     run once its limit is raised above usage.
#   - GB / connection limits are enforced for SSH + Xray users
#     ONLY (vmess/vless/trojan/ssws/reality). The .db protocols
#     (hysteria/anytls/juicity/mieru/tuic/ikev2) have no usage
#     collection (no per-user counter source), so no GB limit is
#     enforced for them — documented here, not silently assumed
#     (v2.47).
#   - Connections: for SSH users, `who` counts live sessions.
#     Sessions beyond the limit are killed (newest first).
#     Xray has no persistent session table, so no connection
#     limit is enforced for Xray users (documented in README).
# ==========================================================
set -u
USERS_DIR="/etc/vpn/users"
USAGE_DIR="/etc/vpn/usage"
XRAY_CONFIG="/etc/xray/config.json"
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done

# _gb_used USER -> GB used (float, 2 decimals) from the usage file
_gb_used() {
    local file="$USAGE_DIR/$1.json" bytes=0
    [[ -f "$file" ]] || { echo "0"; return; }
    bytes=$(grep -o '"used_bytes"[[:space:]]*:[[:space:]]*[0-9]*' "$file" | grep -o '[0-9]*$' || echo 0)
    [[ -z "$bytes" ]] && bytes=0
    awk -v b="$bytes" 'BEGIN { printf "%.2f", b / 1073741824 }'
}

# _lock_ssh USER / _unlock_ssh USER
_lock_ssh() {
    usermod -L "$1" 2>/dev/null || true
    pkill -u "$1" 2>/dev/null || true
    touch "$USERS_DIR/$1.locked" 2>/dev/null || true
    echo "Locked SSH user $1 (data limit reached)."
}
_unlock_ssh() {
    usermod -U "$1" 2>/dev/null || true
    rm -f "$USERS_DIR/$1.locked"
    echo "Unlocked SSH user $1 (limit raised above usage)."
}

for rec in "$USERS_DIR"/*.json; do
    [[ -f "$rec" ]] || continue
    user=$(basename "$rec" .json)
    proto=$(user_field "$user" protocol)
    gb_limit=$(user_field "$user" data_limit_gb)
    conn_limit=$(user_field "$user" conn_limit)
    [[ -z "$gb_limit" ]] && gb_limit=0
    [[ -z "$conn_limit" ]] && conn_limit=0

    # ---------- data limit ----------
    if [[ "$gb_limit" != "0" ]] && (( gb_limit > 0 )); then
        used=$(_gb_used "$user")
        over=$(awk -v u="$used" -v l="$gb_limit" 'BEGIN { print (u >= l) ? 1 : 0 }')
        if [[ "$over" == "1" ]]; then
            case "$proto" in
                ssh)
                    [[ -f "$USERS_DIR/$user.locked" ]] || _lock_ssh "$user"
                    ;;
                vmess|vless|trojan|ssws|reality)
                    # Remove from Xray, keep the record (marked locked).
                    if list_users "$proto" | awk -F'|' '{print $1}' | grep -qw "$user"; then
                        xray_backup
                        tmp=$(mktemp --suffix=.json)
                        if jq --arg u "$user" \
                            --argjson tags "$(printf '%s' "$(xray_tags_for "$proto")" | jq -R 'split(" ")')" '
                            (.inbounds[] | select(.tag as $t | $tags | index($t)) | .settings.clients) |=
                            map(select(.email != $u))' "$XRAY_CONFIG" > "$tmp" 2>/dev/null; then
                            xray_apply "$tmp" && touch "$USERS_DIR/$user.locked" \
                                && echo "Locked $proto user $user (data limit reached)."
                        else
                            rm -f "$tmp"
                        fi
                    fi
                    ;;
            esac
        else
            # Under the limit again (limit was raised) — unlock.
            if [[ -f "$USERS_DIR/$user.locked" ]]; then
                case "$proto" in
                    ssh) _unlock_ssh "$user" ;;
                    vmess|vless|trojan|ssws|reality)
                        # Re-add the client with its saved UUID.
                        uuid=$(user_field "$user" uuid)
                        if [[ -n "$uuid" ]]; then
                            field=$(xray_client_field "$proto")
                            xray_backup
                            tmp=$(mktemp --suffix=.json)
                            if jq --arg uuid "$uuid" --arg u "$user" --arg field "$field" --arg proto "$proto" \
                                --argjson tags "$(printf '%s' "$(xray_tags_for "$proto")" | jq -R 'split(" ")')" '
                                (.inbounds[] | select(.tag as $t | $tags | index($t)) | .settings.clients) +=
                                [ if $field == "id" then {"id": $uuid, "email": $u}
                                  elif $proto == "ssws" then {"password": $uuid, "email": $u, "method": (.settings.method // "aes-128-gcm")}
                                  else {"password": $uuid, "email": $u} end ]' \
                                "$XRAY_CONFIG" > "$tmp" 2>/dev/null; then
                                xray_apply "$tmp" && rm -f "$USERS_DIR/$user.locked" \
                                    && echo "Unlocked $proto user $user (limit raised above usage)."
                            else
                                rm -f "$tmp"
                            fi
                        fi
                        ;;
                esac
            fi
        fi
    fi

    # ---------- connection limit (SSH only — Xray has no session table) ----------
    if [[ "$proto" == "ssh" && "$conn_limit" != "0" ]] && (( conn_limit > 0 )); then
        count=$(ssh_session_count "$user")
        if (( count > conn_limit )); then
            # Kill the newest sessions first, keep the oldest ones.
            who 2>/dev/null | awk -v u="$user" '$1 == u {print $2}' | tail -n +"$((conn_limit + 1))" \
                | while read -r tty; do
                    pkill -t "$tty" 2>/dev/null || true
                done
            echo "SSH user $user had $count sessions (limit $conn_limit) — excess sessions ended."
        fi
    fi
done

exit 0
