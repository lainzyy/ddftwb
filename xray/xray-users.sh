#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - xray/xray-users.sh
#  Shared user operations for VMess / VLESS / Trojan /
#  Shadowsocks. Sourced by xray/add-*.sh, del-*.sh,
#  check-*.sh, renew-*.sh and edit-uuid.sh.
#
#  One record per user in /etc/vpn/users/<user>.json (shared
#  with the web UI and Telegram bot). The Xray config is the
#  source of truth for clients; the record holds expiry and
#  limits. Inbound tags are the FIXED set from config/xray.json
#  (vmess-ws-tls, vmess-ws-nontls, vmess-grpc, ...).
# ==========================================================

for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh ../theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

xray_domain() { cat /etc/xray/domain 2>/dev/null | tr -d '[:space:]'; }

# _jq_add PROTO UUID USER — inject the client into every inbound of PROTO
# Shadowsocks clients MUST carry their own "method": Xray does not
# inherit the inbound-level method for clients in the array, so a
# client without one makes `xray -test` fail with "unsupported cipher
# method: " (empty) and the whole add is rejected. The method is read
# from each inbound's own .settings.method (they are all aes-128-gcm),
# with that value as a fallback. VMess/VLESS use "id", Trojan and
# Shadowsocks use "password"; only Shadowsocks needs the method.
_jq_add() {
    local proto="$1" uuid="$2" user="$3" field="$4" tmp
    tmp=$(mktemp --suffix=.json)
    if ! jq --arg uuid "$uuid" --arg user "$user" --arg field "$field" --arg proto "$proto" \
        --argjson tags "$(printf '%s' "$(xray_tags_for "$proto")" | jq -R 'split(" ")')" '
        .inbounds |= map(
            if (.tag as $t | $tags | index($t)) then
                .settings.clients += [
                    if $field == "id" then {"id": $uuid, "email": $user}
                    elif $proto == "ssws" then {"password": $uuid, "email": $user, "method": (.settings.method // "aes-128-gcm")}
                    else {"password": $uuid, "email": $user} end
                ]
            else . end
        )
    ' "$XRAY_CONFIG" >"$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    xray_apply "$tmp"
}

# _jq_remove PROTO USER — remove the client from every inbound of PROTO
_jq_remove() {
    local proto="$1" user="$2" tmp
    tmp=$(mktemp --suffix=.json)
    if ! jq --arg user "$user" \
        --argjson tags "$(printf '%s' "$(xray_tags_for "$proto")" | jq -R 'split(" ")')" '
        (.inbounds[] | select(.tag as $t | $tags | index($t)) | .settings.clients) |=
        map(select(.email != $user))
    ' "$XRAY_CONFIG" >"$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    xray_apply "$tmp"
}

# _jq_set_uuid PROTO USER NEW_UUID — replace the client id/password everywhere
_jq_set_uuid() {
    local proto="$1" user="$2" uuid="$3" field="$4" tmp
    tmp=$(mktemp --suffix=.json)
    if ! jq --arg user "$user" --arg uuid "$uuid" --arg field "$field" \
        --argjson tags "$(printf '%s' "$(xray_tags_for "$proto")" | jq -R 'split(" ")')" '
        (.inbounds[] | select(.tag as $t | $tags | index($t)) | .settings.clients) |=
        map(if .email == $user then .[$field] = $uuid else . end)
    ' "$XRAY_CONFIG" >"$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    xray_apply "$tmp"
}

# _pick_user PROTO — numbered list (to stderr), prints the chosen username
# on stdout ONLY (callers capture it with $(...)).
_pick_user() {
    local proto="$1"
    mapfile -t _users < <(list_users "$proto" | awk -F'|' '{print $1}')
    if [[ ${#_users[@]} -eq 0 ]]; then
        theme_err "No $proto users found." >&2
        return 1
    fi
    local i=1
    for u in "${_users[@]}"; do
        local exp uuid
        exp=$(user_field "$u" expiry)
        uuid=$(user_field "$u" uuid)
        printf '  %s) %s — expires %s — UUID %s\n' "$i" "$u" "${exp:-unlimited}" "${uuid:-?}" >&2
        ((i++))
    done
    echo "" >&2
    read -rp "Number (0 to cancel): " _num
    [[ "$_num" =~ ^[0-9]+$ ]] || {
        theme_err "Invalid number." >&2
        return 1
    }
    [[ "$_num" == "0" ]] && return 1
    [[ "$_num" -ge 1 && "$_num" -le ${#_users[@]} ]] || {
        theme_err "Number out of range." >&2
        return 1
    }
    printf '%s' "${_users[$((_num - 1))]}"
}

# ---------- public operations ----------

xray_add_user() {
    local proto="$1" domain uuid exp days user field _rp
    domain=$(xray_domain)
    [[ -n "$domain" ]] || {
        theme_err "Domain is not set."
        return 1
    }
    read -rp "Username : " user
    valid_username "$user" || {
        theme_err "Invalid username (3-32 letters, digits, _ or -)."
        return 1
    }
    # One username, one protocol (v2.47): refuse a name already used
    # by another protocol's record, not just this protocol's clients.
    if [[ -f "$USERS_DIR/$user.json" ]]; then
        _rp=$(user_field "$user" protocol)
        if [[ -n "$_rp" && "$_rp" != "$proto" ]]; then
            theme_err "User $user already exists as a $_rp user."
            return 1
        fi
    fi
    if list_users "$proto" | awk -F'|' '{print $1}' | grep -Fqx -- "$user"; then
        theme_err "User already exists!"
        return 1
    fi
    read -rp "Expiry (days, 0 = unlimited): " days
    if ! [[ "$days" =~ ^[0-9]{1,4}$ ]] || ((10#$days > 3650)); then
        theme_err "Expiry days must be between 0 and 3650."
        return 1
    fi
    days=$((10#$days))
    if [[ "$days" == "0" ]]; then exp="unlimited"; else exp=$(date -d "$days days" +%Y-%m-%d) || return 1; fi
    uuid=$(new_uuid)
    field=$(xray_client_field "$proto")
    xray_backup
    if ! _jq_add "$proto" "$uuid" "$user" "$field"; then
        theme_err "Failed to add the user to the Xray config."
        return 1
    fi
    if ! user_record "$user" "$proto" "$uuid" "$exp" "0" "0"; then
        _jq_remove "$proto" "$user" || theme_err "Could not remove the unrecorded client; remove it manually."
        theme_err "Failed to write the user record."
        return 1
    fi
    xray_show_links "$proto" "$user" "$uuid" "$domain" "$exp"
}

# xray_trial_user PROTO — create a 1-day trial user (random name).
# v2.52 (M8): the four Xray protocols had no Trial option while
# Reality and all five .db protocols did.
xray_trial_user() {
    local proto="$1" domain uuid exp user field
    domain=$(xray_domain)
    [[ -n "$domain" ]] || {
        theme_err "Domain is not set."
        return 1
    }
    user="trial$(tr -dc 'a-z0-9' </dev/urandom | head -c 6)"
    # v2.48: loop until the generated trial name is absent.
    while [[ -f "$USERS_DIR/$user.json" ]]; do
        user="trial$(tr -dc 'a-z0-9' </dev/urandom | head -c 6)"
    done
    exp=$(date -d "1 days" +%Y-%m-%d)
    uuid=$(new_uuid)
    field=$(xray_client_field "$proto")
    xray_backup
    if ! _jq_add "$proto" "$uuid" "$user" "$field"; then
        theme_err "Failed to add the trial user to the Xray config."
        return 1
    fi
    if ! user_record "$user" "$proto" "$uuid" "$exp" "0" "0"; then
        _jq_remove "$proto" "$user" || theme_err "Could not remove the unrecorded trial; remove it manually."
        theme_err "Failed to write the trial user record."
        return 1
    fi
    xray_show_links "$proto" "$user" "$uuid" "$domain" "$exp (1 day)"
}

xray_del_user() {
    local proto="$1" user
    echo "Pick a user to delete:"
    echo ""
    user=$(_pick_user "$proto") || return 1
    echo ""
    read -rp "Delete $proto user: $user ? Type YES to confirm: " confirm
    [[ "$confirm" == "YES" ]] || {
        echo "Cancelled."
        return 1
    }
    xray_backup
    if ! _jq_remove "$proto" "$user"; then
        theme_err "Failed to remove the user from the Xray config."
        return 1
    fi
    user_delete_record "$user"
    rm -f "/etc/vpn/usage/$user.json"
    echo ""
    echo "Deleted $proto user $user."
    if list_users "$proto" | awk -F'|' '{print $1}' | grep -Fqx -- "$user"; then
        theme_err "Verified: $user is STILL in the config — remove it manually."
        return 1
    fi
    theme_ok "Verified: $user is no longer in the Xray config and has no record in /etc/vpn/users/."
}

xray_renew_user() {
    local proto="$1" user days old_exp base new_exp
    echo "Pick a user to renew:"
    echo ""
    user=$(_pick_user "$proto") || return 1
    echo ""
    echo "Add days: 1) 7   2) 30   3) 90   4) 180   5) Custom"
    read -rp "Choice: " choice
    case "$choice" in
        1) days=7 ;; 2) days=30 ;; 3) days=90 ;; 4) days=180 ;;
        5) read -rp "Custom days: " days ;;
        *)
            theme_err "Invalid choice."
            return 1
            ;;
    esac
    if ! [[ "$days" =~ ^[0-9]{1,4}$ ]] || ((10#$days < 1 || 10#$days > 3650)); then
        theme_err "Days must be between 1 and 3650."
        return 1
    fi
    days=$((10#$days))
    old_exp=$(user_field "$user" expiry)
    if [[ -z "$old_exp" || "$old_exp" == "unlimited" ]]; then
        base=$(date +%F)
    elif date -d "$old_exp" +%s >/dev/null 2>&1 && (($(date -d "$old_exp" +%s) > $(date +%s))); then
        base="$old_exp"
    else
        base=$(date +%F)
    fi
    new_exp=$(date -d "$base + $days days" +%Y-%m-%d) || return 1
    echo ""
    echo "Renew $user: $old_exp -> $new_exp (+$days days)?"
    read -rp "Type YES to confirm: " confirm
    [[ "$confirm" == "YES" ]] || {
        echo "Cancelled."
        return 1
    }
    local uuid gb conn keep_proto
    uuid=$(user_field "$user" uuid)
    gb=$(user_field "$user" data_limit_gb)
    conn=$(user_field "$user" conn_limit)
    # Keep the protocol the record already has (a VLESS user renewed
    # from the Reality menu stays "vless" — the record is metadata,
    # the user keeps every inbound either way).
    keep_proto=$(user_field "$user" protocol)
    [[ -n "$keep_proto" ]] || keep_proto="$proto"
    user_record "$user" "$keep_proto" "$uuid" "$new_exp" "${gb:-0}" "${conn:-0}" || return 1
    theme_ok "Renewed: $user now expires $new_exp."
}

xray_edit_uuid() {
    local proto="$1" user old_uuid new_uuid field
    echo "Pick a user to change the UUID for:"
    echo ""
    user=$(_pick_user "$proto") || return 1
    old_uuid=$(user_field "$user" uuid)
    [[ -n "$old_uuid" ]] || old_uuid=$(jq -r --arg u "$user" \
        --argjson tags "$(printf '%s' "$(xray_tags_for "$proto")" | jq -R 'split(" ")')" '
        [.inbounds[] | select(.tag as $t | $tags | index($t)) | .settings.clients[]?
         | select(.email == $u) | (.id // .password)] | first // empty' \
        "$XRAY_CONFIG" 2>/dev/null)
    echo ""
    echo "Current UUID: $old_uuid"
    read -rp "New UUID (empty = generate one): " new_uuid
    [[ -z "$new_uuid" ]] && new_uuid=$(new_uuid)
    # v2.48: Trojan/SSWS use a plain password, not a UUID — the
    # UUID-format check rejected every password change for them.
    # v2.52 (M7): the password still needs validation — a space
    # breaks the emitted trojan:// link, and a quote, backslash,
    # dollar or backtick corrupts the shared JSON record
    # (user_record writes it via an unescaped heredoc).
    if [[ "$proto" == "trojan" || "$proto" == "ssws" ]]; then
        case "$new_uuid" in
            *[[:space:]]* | *\"* | *\'* | *\\* | *\$* | *\`*)
                theme_err "Invalid password: spaces, quotes, backslash, dollar and backtick are not allowed."
                return 1
                ;;
        esac
    elif ! valid_uuid "$new_uuid"; then
        theme_err "Invalid UUID format. Expected: 8-4-4-4-12 hex digits."
        return 1
    fi
    # UUID hex is case-insensitive; Trojan and Shadowsocks passwords are not.
    if [[ "$proto" != "trojan" && "$proto" != "ssws" ]]; then new_uuid="${new_uuid,,}"; fi
    echo ""
    echo "Change UUID for $user?"
    echo "  Old: $old_uuid"
    echo "  New: $new_uuid"
    read -rp "Type YES to confirm: " confirm
    [[ "$confirm" == "YES" ]] || {
        echo "Cancelled."
        return 1
    }
    field=$(xray_client_field "$proto")
    xray_backup
    if ! _jq_set_uuid "$proto" "$user" "$new_uuid" "$field"; then
        theme_err "Failed to update the UUID in the Xray config."
        return 1
    fi
    local exp gb conn keep_proto
    exp=$(user_field "$user" expiry)
    gb=$(user_field "$user" data_limit_gb)
    conn=$(user_field "$user" conn_limit)
    keep_proto=$(user_field "$user" protocol)
    [[ -n "$keep_proto" ]] || keep_proto="$proto"
    if ! user_record "$user" "$keep_proto" "$new_uuid" "${exp:-unlimited}" "${gb:-0}" "${conn:-0}"; then
        _jq_set_uuid "$proto" "$user" "$old_uuid" "$field" || theme_err "Could not restore the previous credential; check the live config."
        theme_err "Failed to update the user record."
        return 1
    fi
    echo ""
    theme_ok "UUID changed for $user (expiry and limits unchanged)."
    echo "  Old: $old_uuid"
    echo "  New: $new_uuid"
    xray_show_links "$proto" "$user" "$new_uuid" "$(xray_domain)" "${exp:-unlimited}"
}

xray_check_user() {
    local proto="$1" count=0
    echo "Online $proto users (traffic in the last 15 minutes, from the Xray access log):"
    echo ""
    while IFS='|' read -r email ip; do
        [[ -n "$email" ]] || continue
        # only users of this protocol (email must exist in this protocol)
        list_users "$proto" | awk -F'|' '{print $1}' | grep -Fqx -- "$email" || continue
        printf ' %-18s %s\n' "$email" "$ip"
        ((count++))
    done < <(xray_online_users 15)
    [[ "$count" == "0" ]] && echo "No $proto users online right now."
    echo ""
    echo "Online $proto users: $count"
}

# xray_list_users PROTO — list ALL users of this protocol (not just
# the online ones), from the Xray config clients + user records.
xray_list_users() {
    local proto="$1" count=0
    echo "All $proto users (from the Xray config and user records):"
    echo ""
    printf ' %-18s %-12s %s\n' "USERNAME" "EXPIRES" "UUID"
    echo " ------------------------------------------------------------"
    while IFS='|' read -r u exp uuid; do
        [[ -n "$u" ]] || continue
        printf ' %-18s %-12s %s\n' "$u" "${exp:-unlimited}" "${uuid:-?}"
        ((count++))
    done < <(list_users "$proto")
    echo " ------------------------------------------------------------"
    [[ "$count" == "0" ]] && echo "No $proto users found."
    echo ""
    echo "Total $proto users: $count"
}

# ---------- Reality helpers ----------
# Reality settings live in /etc/vpn/reality.conf (600), written by
# install/xray.sh and install/reality.sh. The PUBLIC key is shown to
# clients (it is public by design); the private key is never printed.
reality_conf() { grep -oP "^$1=\"\K[^\"]+" /etc/vpn/reality.conf 2>/dev/null || true; }
reality_pubkey() { reality_conf REALITY_PUBLIC_KEY; }
# reality_link USER UUID DOMAIN -> vless:// plain Reality link.
# The template and account helpers do not set a client flow, so the
# exported link must omit it too. Vision requires matching client and
# server settings; the earlier server-specific failure is not evidence
# that XTLS Vision is incompatible with REALITY in general.
reality_link() {
    local user="$1" uuid="$2" domain="$3" pubkey sid sni
    pubkey=$(reality_pubkey)
    sid=$(reality_conf REALITY_SHORT_ID)
    sni=$(reality_conf REALITY_SNI)
    [[ -n "$pubkey" && -n "$sid" && -n "$sni" ]] || return 1
    printf 'vless://%s@%s:8443?encryption=none&security=reality&sni=%s&fp=chrome&pbk=%s&sid=%s&type=tcp#%s' \
        "$uuid" "$domain" "$sni" "$pubkey" "$sid" "$user"
}

# ---------- links ----------
# Account display, same layout as the old AutoscriptXRAY scripts:
# a 35-wide colour-135 rule, a highlighted title bar, the account
# fields (label padded to 15), then each link on its own line after
# its label, separated by rules, Expired On, and the record path.
# (The link values themselves are this project's own working links.)
xray_show_links() {
    local proto="$1" user="$2" uuid="$3" domain="$4" exp="$5"
    local line title
    line='\033[1;38;5;135m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m'
    case "$proto" in
        vmess) title='        XRAY VMESS ACCOUNT       ' ;;
        vless) title='        XRAY VLESS ACCOUNT       ' ;;
        reality) title='    XRAY VLESS REALITY ACCOUNT    ' ;;
        trojan) title='       XRAY Trojan ACCOUNT       ' ;;
        ssws) title='      Shadowsocks ACCOUNT        ' ;;
    esac
    clear
    echo -e "$line"
    echo -e "\E[48;5;54;1;38;5;231m${title}\E[0m"
    echo -e "$line"
    case "$proto" in
        vmess)
            local j1 j2 j3 j4 mkcp_seed
            mkcp_seed=$(grep "^MKCP_SEED=" /etc/vpn/mkcp.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]')
            j1=$(printf '{"v":"2","ps":"%s","add":"%s","port":"443","id":"%s","aid":"0","net":"ws","type":"none","host":"%s","path":"/vmess","tls":"tls","sni":"%s"}' "$user" "$domain" "$uuid" "$domain" "$domain")
            j2=$(printf '{"v":"2","ps":"%s","add":"%s","port":"80","id":"%s","aid":"0","net":"ws","type":"none","host":"%s","path":"/vmess","tls":"none"}' "$user" "$domain" "$uuid" "$domain")
            j3=$(printf '{"v":"2","ps":"%s","add":"%s","port":"443","id":"%s","aid":"0","net":"grpc","type":"gun","host":"%s","path":"vmess-grpc","tls":"tls","sni":"%s"}' "$user" "$domain" "$uuid" "$domain" "$domain")
            # No mKCP link without a seed: an empty seed makes a broken link.
            if [[ -n "$mkcp_seed" ]]; then
                j4=$(printf '{"v":"2","ps":"%s","add":"%s","port":"16491","id":"%s","aid":"0","scy":"auto","net":"kcp","type":"none","host":"","path":"%s","tls":"tls","sni":"%s","alpn":"h2,http/1.1","fp":"chrome"}' "$user" "$domain" "$uuid" "$mkcp_seed" "$domain")
            fi
            echo -e "Remarks        : $user"
            echo -e "Domain         : $domain"
            echo -e "Wildcard       : (bug.com).$domain"
            echo -e "Port TLS       : 443"
            echo -e "Port none TLS  : 80"
            echo -e "Port gRPC      : 443"
            echo -e "Port mKCP      : 16491 (UDP)"
            echo -e "UUID           : $uuid"
            echo -e "Alter ID       : 0"
            echo -e "Encryption     : auto"
            echo -e "Network        : ws / grpc / kcp"
            echo -e "Path           : /vmess"
            echo -e "ServiceName    : vmess-grpc"
            echo -e "$line"
            echo -e "Link TLS       :"
            echo -e "vmess://$(printf '%s' "$j1" | base64 -w 0)"
            echo -e "$line"
            echo -e "Link none TLS  :"
            echo -e "vmess://$(printf '%s' "$j2" | base64 -w 0)"
            echo -e "$line"
            echo -e "Link gRPC      :"
            echo -e "vmess://$(printf '%s' "$j3" | base64 -w 0)"
            echo -e "$line"
            echo -e "Link mKCP (UDP, v2rayNG / v2rayN / Hiddify) :"
            if [[ -n "$mkcp_seed" ]]; then
                echo -e "vmess://$(printf '%s' "$j4" | base64 -w 0)"
            else
                echo -e "(not available — MKCP_SEED is not set in /etc/vpn/mkcp.conf)"
            fi
            echo -e "$line"
            echo -e "Expired On     : $exp"
            echo -e "$line"
            ;;
        vless)
            local mkcp_seed
            mkcp_seed=$(grep "^MKCP_SEED=" /etc/vpn/mkcp.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]')
            echo -e "Remarks        : $user"
            echo -e "Domain         : $domain"
            echo -e "Wildcard       : (bug.com).$domain"
            echo -e "Port TLS       : 443"
            echo -e "Port none TLS  : 80"
            echo -e "Port gRPC      : 443"
            echo -e "Port mKCP      : 16492 (UDP)"
            echo -e "Port XHTTP-H3  : 16493 (UDP)"
            echo -e "Port Reality   : 8443 (TCP)"
            echo -e "UUID           : $uuid"
            echo -e "Encryption     : none"
            echo -e "Network        : ws / grpc / kcp / xhttp / reality"
            echo -e "Path           : /vless"
            echo -e "ServiceName    : vless-grpc"
            echo -e "$line"
            echo -e "Link TLS       :"
            echo -e "vless://$uuid@$domain:443?encryption=none&security=tls&sni=$domain&type=ws&path=%2Fvless#$user"
            echo -e "$line"
            echo -e "Link none TLS  :"
            echo -e "vless://$uuid@$domain:80?encryption=none&security=none&type=ws&path=%2Fvless#$user"
            echo -e "$line"
            echo -e "Link gRPC      :"
            echo -e "vless://$uuid@$domain:443?encryption=none&security=tls&sni=$domain&type=grpc&serviceName=vless-grpc#$user"
            echo -e "$line"
            echo -e "Link mKCP (UDP, v2rayNG / v2rayN / Hiddify) :"
            if [[ -n "$mkcp_seed" ]]; then
                echo -e "vless://$uuid@$domain:16492?encryption=none&security=tls&sni=$domain&fp=chrome&type=kcp&seed=$mkcp_seed&headerType=none#$user"
            else
                echo -e "(not available — MKCP_SEED is not set in /etc/vpn/mkcp.conf)"
            fi
            echo -e "$line"
            echo -e "Link XHTTP-H3 (QUIC, v2rayNG / v2rayN / Hiddify) :"
            echo -e "vless://$uuid@$domain:16493?encryption=none&security=tls&sni=$domain&fp=chrome&alpn=h3&type=xhttp&mode=stream-one&path=%2Fvless-xhttp#$user"
            echo -e "$line"
            local rlink
            rlink=$(reality_link "$user" "$uuid" "$domain" 2>/dev/null || true)
            if [[ -n "$rlink" ]]; then
                echo -e "Link Reality (TCP 8443, Hiddify / v2rayNG / NekoBox / Streisand) :"
                echo -e "$rlink"
                echo -e "$line"
            fi
            echo -e "Expired On     : $exp"
            echo -e "$line"
            ;;
        reality)
            local rlink2
            rlink2=$(reality_link "$user" "$uuid" "$domain" 2>/dev/null || true)
            echo -e "Remarks        : $user"
            echo -e "Domain         : $domain"
            echo -e "Port           : 8443 (TCP)"
            echo -e "UUID           : $uuid"
            echo -e "Encryption     : none"
            echo -e "Flow           : none (plain Reality, matching the server config)"
            echo -e "Security       : reality"
            echo -e "SNI            : $(reality_conf REALITY_SNI)"
            echo -e "Dest           : $(reality_conf REALITY_DEST)"
            echo -e "Public Key     : $(reality_pubkey)"
            echo -e "Short ID       : $(reality_conf REALITY_SHORT_ID)"
            echo -e "Network        : tcp (REALITY)"
            echo -e "$line"
            echo -e "Link Reality (Hiddify / v2rayNG / NekoBox / Streisand — NOT DarkTunnel) :"
            if [[ -n "$rlink2" ]]; then
                echo -e "$rlink2"
            else
                echo -e "(Reality is not configured — run install/reality.sh)"
            fi
            echo -e "$line"
            echo -e "Expired On     : $exp"
            echo -e "$line"
            ;;
        trojan)
            local link_password
            link_password=$(printf '%s' "$uuid" | jq -sRr '@uri')
            echo -e "Remarks        : $user"
            echo -e "Domain         : $domain"
            echo -e "Wildcard       : (bug.com).$domain"
            echo -e "Port TLS       : 443"
            echo -e "Port gRPC      : 443"
            echo -e "Password       : $uuid"
            echo -e "Network        : ws / grpc"
            echo -e "Path           : /trojan-ws"
            echo -e "ServiceName    : trojan-grpc"
            echo -e "$line"
            echo -e "Link TLS       :"
            echo -e "trojan://$link_password@$domain:443?security=tls&sni=$domain&type=ws&path=%2Ftrojan-ws#$user"
            echo -e "$line"
            echo -e "Link gRPC      :"
            echo -e "trojan://$link_password@$domain:443?security=tls&sni=$domain&type=grpc&serviceName=trojan-grpc#$user"
            echo -e "$line"
            echo -e "Expired On     : $exp"
            echo -e "$line"
            ;;
        ssws)
            echo -e "Remarks        : $user"
            echo -e "Domain         : $domain"
            echo -e "Port TLS       : 443"
            echo -e "Port No TLS    : 80"
            echo -e "Port gRPC      : 443"
            echo -e "Password       : $uuid"
            echo -e "Cipher         : aes-128-gcm"
            echo -e "Network        : ws / grpc"
            echo -e "Path           : /ss-ws"
            echo -e "ServiceName    : ss-grpc"
            echo -e "Expired On     : $exp"
            echo -e "$line"
            echo -e "Link TLS       :"
            echo -e "ss://$(printf 'aes-128-gcm:%s@%s:443' "$uuid" "$domain" | base64 -w 0 | tr '+/' '-_' | tr -d '=')/?plugin=v2ray-plugin%3Btls%3Bhost%3D$domain%3Bpath%3D%2Fss-ws#$user"
            echo -e "$line"
            echo -e "Link None TLS  :"
            echo -e "ss://$(printf 'aes-128-gcm:%s@%s:80' "$uuid" "$domain" | base64 -w 0 | tr '+/' '-_' | tr -d '=')/?plugin=v2ray-plugin%3Bhost%3D$domain%3Bpath%3D%2Fss-ws#$user"
            echo -e "$line"
            echo -e "Link gRPC      : (no client link form for Shadowsocks over gRPC — use the WS TLS link above, or set network grpc + serviceName ss-grpc manually)"
            echo -e "$line"
            ;;
    esac
    echo -e "NOTE: WS TLS SNI can be $domain or a front domain (facebook.com, www.facebook.com)."
    echo -e "If a front-domain SNI fails to connect, use $domain."
    echo ""
    echo "Database User  : /etc/vpn/users/$user.json"
    echo ""
}
