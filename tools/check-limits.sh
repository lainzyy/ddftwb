#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - tools/check-limits.sh
#  Enforces data + connection limits every 10 minutes (cron).
#
#  Honest mechanism (see docs/REFERENCE.md):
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
#     (vmess/vless/trojan/ssws/reality) AND for the .db protocols
#     that have a real per-user counter (hysteria, mieru, ikev2 —
#     see tools/usage-collect.sh). For those, lock = the user's
#     line is MOVED from the protocol's users.db to
#     users.db.locked (credentials preserved) and the config is
#     rebuilt; unlock moves the line back. The user record is kept,
#     marked locked, so raising the limit re-adds the user (same
#     pattern as Xray). IKEv2 lock also drops the user's live
#     IKE_SAs, since removing the secret alone only stops the next
#     authentication (an established SA lives until its 24h
#     lifetime ends).
#     AnyTLS / TUIC / Juicity / ZiVPN have no per-user counter, so
#     no GB limit can be enforced for them — documented here, not
#     silently assumed (v2.47, v2.49).
#   - Connections: for SSH users, `who` counts live sessions.
#     Sessions beyond the limit are killed (newest first).
#     Xray has no persistent session table, so no connection
#     limit is enforced for Xray users (documented in docs/REFERENCE.md).
# ==========================================================
set -u
USERS_DIR="/etc/vpn/users"
USAGE_DIR="/etc/vpn/usage"
XRAY_CONFIG="/etc/xray/config.json"
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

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

# ---------- .db protocol lock/unlock (v2.49) ----------
# GB limits are enforced for the .db protocols that have a real
# per-user counter (hysteria, mieru, ikev2). Lock = the user's line
# is MOVED from the protocol's users.db to users.db.locked (same
# format, mode 600) and the config is rebuilt — the credentials are
# preserved, so raising the limit moves the line back (unlock).
# The line is moved, not deleted: the password lives ONLY in the
# .db line (the user record holds no password), so deleting it
# would make unlock impossible. The user record is kept, marked
# locked with $USERS_DIR/<user>.locked, exactly like SSH/Xray.
# AnyTLS/TUIC/Juicity/ZiVPN/Hysteria1 have no per-user counter, so no GB
# limit can be enforced for them (see usage-collect.sh header).
_db_file() {
    case "$1" in
        hysteria) echo /etc/hysteria/users.db ;;
        mieru) echo /etc/mieru/users.db ;;
        ikev2) echo /etc/ikev2/users.db ;;
        *) echo "" ;;
    esac
}
# _lock_db PROTO USER -> 0 when the line was moved to users.db.locked.
# Returns 1 when the user is not in the database (already locked, or
# never added) — the caller treats that as "already locked out".
# The append + delete run under an flock on <db>.flock, so two
# concurrent runs cannot both append the line (duplicate) or delete
# a line the other just appended.
_lock_db() {
    local proto="$1" user="$2" db locked line
    db=$(_db_file "$proto")
    [[ -n "$db" && -f "$db" ]] || return 1
    locked="${db}.locked"
    line=$(grep "^${user}[[:space:]]" "$db" 2>/dev/null | head -n1)
    [[ -n "$line" ]] || return 1
    touch "$locked" 2>/dev/null || return 1
    chmod 600 "$locked" 2>/dev/null || true
    (
        flock -x 9 || exit 1
        # Re-check inside the lock: another run may have moved it
        # already, and the line above was read before locking.
        grep -q "^${user}[[:space:]]" "$db" 2>/dev/null || exit 1
        grep -q "^${user}[[:space:]]" "$locked" 2>/dev/null || printf '%s\n' "$line" >>"$locked"
        sed -i "/^${user}[[:space:]]/d" "$db"
    ) 9>"${db}.flock"
}
# _unlock_db PROTO USER -> 0 when the line was moved back to users.db.
# Same flock discipline as _lock_db (append + delete must be atomic).
_unlock_db() {
    local proto="$1" user="$2" db locked line
    db=$(_db_file "$proto")
    [[ -n "$db" ]] || return 1
    locked="${db}.locked"
    [[ -f "$locked" ]] || return 1
    line=$(grep "^${user}[[:space:]]" "$locked" 2>/dev/null | head -n1)
    [[ -n "$line" ]] || return 1
    (
        flock -x 9 || exit 1
        grep -q "^${user}[[:space:]]" "$locked" 2>/dev/null || exit 1
        # Re-created while locked: do not duplicate the line.
        if grep -q "^${user}[[:space:]]" "$db" 2>/dev/null; then
            sed -i "/^${user}[[:space:]]/d" "$locked"
            exit 0
        fi
        printf '%s\n' "$line" >>"$db"
        sed -i "/^${user}[[:space:]]/d" "$locked"
    ) 9>"${db}.flock"
}
# _db_rebuild PROTO — rebuild one .db protocol's config (one rebuild
# per protocol per run, not one per user — same batching as Xray).
_db_rebuild() {
    local script=""
    case "$1" in
        hysteria) script="hysteria/rebuild-config.sh" ;;
        mieru) script="mieru/rebuild-config.sh" ;;
        ikev2) script="ikev2/rebuild-config.sh" ;;
        *) return 0 ;;
    esac
    bash "/etc/autoscriptvpn/$script" 2>/dev/null ||
        bash "/root/AutoVPN-Pro/$script" 2>/dev/null || true
}
# _ikev2_terminate USER — drop the user's live IKE_SAs so a lock
# bites immediately. Removing the secret alone only stops the next
# authentication; an established SA lives until its 24h lifetime
# ends. No-op when charon is down or the user has no SA.
# Parsing is done with one awk pass (connection name, SA id and
# remote identity per ESTABLISHED line); a line that does not match
# the expected shape is skipped, never acted on.
_ikev2_terminate() {
    local user="$1"
    command -v ipsec >/dev/null 2>&1 || return 0
    ipsec statusall 2>/dev/null | awk '/ESTABLISHED / {
        line = $0
        # Connection name: text before the first "[".
        n = index(line, "[")
        if (n == 0) next
        conn = substr(line, 1, n - 1)
        sub(/^[[:space:]]+/, "", conn)
        sub(/[[:space:]]+$/, "", conn)
        # SA id: digits between the first "[" and "]".
        rest = substr(line, n + 1)
        id = rest
        sub(/\].*/, "", id)
        # Remote identity: text inside the LAST "[...]" group.
        ident = line
        sub(/.*\[/, "", ident)
        sub(/\].*/, "", ident)
        if (conn == "" || id !~ /^[0-9]+$/ || ident == "") next
        print conn "\t" id "\t" ident
    }' | while IFS=$'\t' read -r _conn _id _ident; do
        [[ "$_ident" == "$user" && -n "$_id" && -n "$_conn" ]] || continue
        ipsec down "${_conn}[${_id}]" 2>/dev/null || true
    done
}

# Batch collectors (v2.48/v2.49): MUST be initialised here. The loop
# below appends with "${_XRAY_LOCK} ..." and, under `set -u`, an
# unset variable aborts the whole script the first time a limit is
# hit — the pre-v2.49 code had exactly this latent bug for the Xray
# batches (it only ever fired when an Xray user went over limit).
_XRAY_LOCK=""
_XRAY_UNLOCK=""
_DB_LOCK=""
_DB_UNLOCK=""

for rec in "$USERS_DIR"/*.json; do
    [[ -f "$rec" ]] || continue
    user=$(basename "$rec" .json)
    proto=$(user_field "$user" protocol)
    gb_limit=$(user_field "$user" data_limit_gb)
    conn_limit=$(user_field "$user" conn_limit)
    [[ -z "$gb_limit" ]] && gb_limit=0
    # A corrupt (non-numeric) limit must never silently skip
    # enforcement: warn and treat it as unlimited for this run so
    # the account is neither locked nor unlocked on bad data.
    if [[ ! "$gb_limit" =~ ^[0-9]+$ ]]; then
        echo "WARNING: user $user has a non-numeric data limit ('$gb_limit') — data-limit enforcement skipped for this user." >&2
        gb_limit=0
    fi
    [[ -z "$conn_limit" ]] && conn_limit=0

    # ---------- data limit ----------
    if [[ "$gb_limit" != "0" ]] && ((gb_limit > 0)); then
        used=$(_gb_used "$user")
        over=$(awk -v u="$used" -v l="$gb_limit" 'BEGIN { print (u >= l) ? 1 : 0 }')
        if [[ "$over" == "1" ]]; then
            case "$proto" in
                ssh)
                    [[ -f "$USERS_DIR/$user.locked" ]] || _lock_ssh "$user"
                    ;;
                vmess | vless | trojan | ssws | reality)
                    # v2.48: batch — collect, remove once after the
                    # loop (one validate + one Xray restart, not one
                    # per locked user). Record kept, marked locked.
                    if list_users "$proto" | awk -F'|' '{print $1}' | grep -Fqx -- "$user"; then
                        _XRAY_LOCK="${_XRAY_LOCK} $user|$proto"
                    fi
                    ;;
                hysteria | mieru | ikev2)
                    # v2.49: batch — move the .db line to
                    # users.db.locked + rebuild once after the loop.
                    # Only when the user is actually in the database:
                    # a user with no .db line is already locked out
                    # (cannot connect), so there is nothing to do.
                    _dbf=$(_db_file "$proto")
                    if [[ -n "$_dbf" ]] && grep -q "^${user}[[:space:]]" "$_dbf" 2>/dev/null; then
                        _DB_LOCK="${_DB_LOCK} $user|$proto"
                    fi
                    ;;
            esac
        else
            # Under the limit again (limit was raised) — unlock.
            if [[ -f "$USERS_DIR/$user.locked" ]]; then
                case "$proto" in
                    ssh) _unlock_ssh "$user" ;;
                    vmess | vless | trojan | ssws | reality)
                        # v2.48: batch — collect, re-add once after
                        # the loop (one validate + one Xray restart).
                        uuid=$(user_field "$user" uuid)
                        if [[ -n "$uuid" ]]; then
                            _XRAY_UNLOCK="${_XRAY_UNLOCK} $user|$proto|$uuid"
                        fi
                        ;;
                    hysteria | mieru | ikev2)
                        # v2.49: batch — move the .db line back from
                        # users.db.locked + rebuild once after the loop.
                        _DB_UNLOCK="${_DB_UNLOCK} $user|$proto"
                        ;;
                esac
            fi
        fi
    fi

    # ---------- connection limit (SSH only — Xray has no session table) ----------
    if [[ "$proto" == "ssh" && "$conn_limit" != "0" ]] && ((conn_limit > 0)); then
        count=$(ssh_session_count "$user")
        if ((count > conn_limit)); then
            # Kill the newest sessions first, keep the oldest ones.
            who 2>/dev/null | awk -v u="$user" '$1 == u {print $2}' | tail -n +"$((conn_limit + 1))" |
                while read -r tty; do
                    pkill -t "$tty" 2>/dev/null || true
                done
            echo "SSH user $user had $count sessions (limit $conn_limit) — excess sessions ended."
        fi
    fi
done

# ---------- batch apply (v2.48): one Xray edit + one restart ----------
if [[ -n "${_XRAY_LOCK:-}" || -n "${_XRAY_UNLOCK:-}" ]]; then
    xray_backup
    tmp=$(mktemp --suffix=.json)
    _jq_prog="."
    for _e in $_XRAY_LOCK; do
        _u="${_e%%|*}"
        _p="${_e##*|}"
        _tags=$(printf '%s' "$(xray_tags_for "$_p")" | jq -R 'split(" ")')
        _jq_prog="$_jq_prog | (.inbounds[] | select(.tag as \$t | $_tags | index(\$t)) | .settings.clients) |= map(select(.email != \"$_u\"))"
    done
    for _e in $_XRAY_UNLOCK; do
        _u="${_e%%|*}"
        _rest="${_e#*|}"
        _p="${_rest%%|*}"
        _uuid="${_rest##*|}"
        _field=$(xray_client_field "$_p")
        _tags=$(printf '%s' "$(xray_tags_for "$_p")" | jq -R 'split(" ")')
        _jq_prog="$_jq_prog | (.inbounds[] | select(.tag as \$t | $_tags | index(\$t)) | .settings.clients) += [ if \"$_field\" == \"id\" then {\"id\": \"$_uuid\", \"email\": \"$_u\"} elif \"$_p\" == \"ssws\" then {\"password\": \"$_uuid\", \"email\": \"$_u\", \"method\": (.settings.method // \"aes-128-gcm\")} else {\"password\": \"$_uuid\", \"email\": \"$_u\"} end ]"
    done
    if jq "$_jq_prog" "$XRAY_CONFIG" >"$tmp" 2>/dev/null && xray_apply "$tmp"; then
        for _e in $_XRAY_LOCK; do
            _u="${_e%%|*}"
            _p="${_e##*|}"
            touch "$USERS_DIR/$_u.locked" 2>/dev/null || true
            echo "Locked $_p user $_u (data limit reached)."
        done
        for _e in $_XRAY_UNLOCK; do
            _u="${_e%%|*}"
            _p="${_e#*|}"
            _p="${_p%%|*}"
            rm -f "$USERS_DIR/$_u.locked"
            echo "Unlocked $_p user $_u (limit raised above usage)."
        done
    else
        rm -f "$tmp"
        echo "WARNING: batched Xray lock/unlock apply failed — limits were NOT enforced this run." >&2
    fi
fi

# ---------- batch apply (v2.49): one .db rebuild per protocol ----------
if [[ -n "${_DB_LOCK:-}" || -n "${_DB_UNLOCK:-}" ]]; then
    for _e in ${_DB_LOCK:-}; do
        _u="${_e%%|*}"
        _p="${_e##*|}"
        if _lock_db "$_p" "$_u"; then
            case "$_p" in
                hysteria) _REBUILD_HYSTERIA=1 ;;
                mieru) _REBUILD_MIERU=1 ;;
                ikev2) _REBUILD_IKEV2=1 ;;
            esac
            touch "$USERS_DIR/$_u.locked" 2>/dev/null || true
            echo "Locked $_p user $_u (data limit reached)."
        else
            echo "WARNING: could not lock $_p user $_u (not in the protocol database) — limit NOT enforced for this user." >&2
        fi
    done
    for _e in ${_DB_UNLOCK:-}; do
        _u="${_e%%|*}"
        _p="${_e##*|}"
        if _unlock_db "$_p" "$_u"; then
            case "$_p" in
                hysteria) _REBUILD_HYSTERIA=1 ;;
                mieru) _REBUILD_MIERU=1 ;;
                ikev2) _REBUILD_IKEV2=1 ;;
            esac
            rm -f "$USERS_DIR/$_u.locked"
            echo "Unlocked $_p user $_u (limit raised above usage)."
        else
            # No locked line (deleted while locked, or never locked) —
            # clear the stale marker so the next run stops retrying.
            rm -f "$USERS_DIR/$_u.locked"
            echo "WARNING: no locked $_p line found for $_u — marker cleared, user was not re-added." >&2
        fi
    done
    [[ -n "${_REBUILD_HYSTERIA:-}" ]] && _db_rebuild hysteria
    [[ -n "${_REBUILD_MIERU:-}" ]] && _db_rebuild mieru
    if [[ -n "${_REBUILD_IKEV2:-}" ]]; then
        _db_rebuild ikev2
        # Terminate live SAs AFTER the secrets reload, so a locked
        # user cannot re-authenticate on the same SA.
        for _e in ${_DB_LOCK:-}; do
            _u="${_e%%|*}"
            _p="${_e##*|}"
            [[ "$_p" == "ikev2" ]] && _ikev2_terminate "$_u"
        done
    fi
fi

exit 0
