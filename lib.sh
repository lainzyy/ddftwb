#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - lib.sh
#  Shared runtime library for the menu, sub-menus and tools.
#  Installed to /etc/autoscriptvpn/lib.sh by setup.sh.
#  Sourced by menu.sh, xray/*.sh, ssh/*.sh, wg/*.sh, udp/*.sh
#  and tools/*.sh — never run directly.
# ==========================================================

VPN_DIR="/etc/vpn"
USERS_DIR="/etc/vpn/users"
XRAY_CONFIG="/etc/xray/config.json"
XRAY_LOG="/var/log/xray/access.log"
COPYRIGHT_LINE="Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved."

mkdir -p "$USERS_DIR" 2>/dev/null || true

# ---------- validation ----------
valid_username() { [[ "$1" =~ ^[a-zA-Z0-9_-]{3,32}$ ]]; }
# valid_password — .db protocols store "username password expiry" as
# space-separated lines, so a password with a space or | & / breaks
# the record (and renew's sed). v2.48: letters/digits only.
valid_password() { [[ "$1" =~ ^[A-Za-z0-9]{1,64}$ ]]; }
valid_uuid() { [[ "${1,,}" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; }
new_uuid() { cat /proc/sys/kernel/random/uuid; }

# ---------- user records (shared by CLI, web UI and Telegram bot) ----------
# user_record USERNAME PROTOCOL UUID EXPIRY DATA_GB CONN_LIMIT
# v2.52: the old heredoc wrote the values raw — a quote in any field
# corrupted the record (and a "/" in the username escaped the file
# path). Validate the username/UUID and build the JSON with jq (or
# python3 as a fallback) so values are always escaped; numeric
# fields must be numbers (anything else becomes 0).
user_record() {
    local user="$1" proto="$2" uuid="$3" exp="$4" gb="$5" conn="$6"
    valid_username "$user" || { echo "ERROR: Invalid username '$user' — use 3-32 letters, digits, _ or -." >&2; return 1; }
    if [[ -n "$uuid" ]]; then
        valid_uuid "$uuid" || { echo "ERROR: Invalid UUID '$uuid'." >&2; return 1; }
    fi
    [[ "$gb" =~ ^[0-9]+(\.[0-9]+)?$ ]] || gb=0
    [[ "$conn" =~ ^[0-9]+$ ]] || conn=0
    mkdir -p "$USERS_DIR"
    # One username, one protocol (v2.47): the same name in two
    # protocols used to silently overwrite the other record.
    if [[ -f "$USERS_DIR/$user.json" ]]; then
        local _old_proto
        _old_proto=$(user_field "$user" protocol)
        if [[ -n "$_old_proto" && "$_old_proto" != "$proto" ]]; then
            echo "ERROR: User $user already exists as a $_old_proto user — refusing to overwrite it with a $proto record." >&2
            return 1
        fi
    fi
    local _created
    _created="$(date +%F)"
    # v3 (AVP-005): never write the live record directly. The old
    # code redirected jq/python output straight into the record, so
    # a failed generation (disk full, killed process) left a
    # TRUNCATED record — the user lost both auth and metadata.
    # Stage to a hidden temp file in the SAME directory (so the final
    # rename is atomic), validate it, then rename it into place.
    # The temp name starts with "." so `*.json` globs (list_users)
    # never see a half-written record as a user. A stale temp from a
    # killed process is harmless: hidden, and never read as a record.
    local _tmp
    _tmp=$(mktemp "$USERS_DIR/.${user}.XXXXXX.json") || { echo "ERROR: Cannot create a temp record for $user." >&2; return 1; }
    if command -v jq >/dev/null 2>&1; then
        jq -n --arg u "$user" --arg p "$proto" --arg id "$uuid" --arg e "$exp" \
              --argjson gb "$gb" --argjson conn "$conn" --arg c "$_created" \
              '{username: $u, protocol: $p, uuid: $id, expiry: $e,
                data_limit_gb: $gb, conn_limit: $conn, created: $c}' \
            > "$_tmp" || { rm -f "$_tmp"; return 1; }
        # Validate the staged record with the same tool that wrote
        # it before it goes live.
        jq empty "$_tmp" >/dev/null 2>&1 || { rm -f "$_tmp"; echo "ERROR: Generated record for $user failed validation — live record untouched." >&2; return 1; }
    elif command -v python3 >/dev/null 2>&1; then
        python3 - "$user" "$proto" "$uuid" "$exp" "$gb" "$conn" "$_created" "$_tmp" <<'PYEOF' || { rm -f "$_tmp"; return 1; }
import json, sys
user, proto, uuid, exp, gb, conn, created, path = sys.argv[1:9]
rec = {"username": user, "protocol": proto, "uuid": uuid, "expiry": exp,
       "data_limit_gb": float(gb), "conn_limit": int(conn), "created": created}
with open(path, "w") as f:
    json.dump(rec, f, indent=2)
    f.write("\n")
PYEOF
        python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$_tmp" 2>/dev/null \
            || { rm -f "$_tmp"; echo "ERROR: Generated record for $user failed validation — live record untouched." >&2; return 1; }
    else
        rm -f "$_tmp"
        echo "ERROR: Neither jq nor python3 is available — cannot write the user record safely." >&2
        return 1
    fi
    chmod 600 "$_tmp" 2>/dev/null || { rm -f "$_tmp"; return 1; }
    mv -f "$_tmp" "$USERS_DIR/$user.json" || { rm -f "$_tmp"; return 1; }
}

user_field() {  # user_field USERNAME FIELD -> value (or empty)
    [[ -f "$USERS_DIR/$1.json" ]] || return 1
    if command -v jq >/dev/null 2>&1; then
        jq -r --arg f "$2" '.[$f] // empty' "$USERS_DIR/$1.json" 2>/dev/null
    else
        # v2.48: also read UNQUOTED numeric fields (data_limit_gb,
        # conn_limit are written as bare numbers) — the old fallback
        # only matched quoted strings and returned empty for them.
        # v3: the old `grep | head | sed || grep | head | sed`
        # could never reach the second branch — a pipeline's exit
        # status is its LAST command's, and sed exits 0 even on
        # empty input, so the || fallback was dead code and string
        # fields silently returned empty when jq was absent. Test
        # with grep -q first, then run only the matching branch.
        local _f="$USERS_DIR/$1.json" _v=""
        if grep -q "\"$2\"[[:space:]]*:[[:space:]]*-\\?[0-9][0-9.]*" "$_f" 2>/dev/null; then
            _v=$(grep -o "\"$2\"[[:space:]]*:[[:space:]]*-\\?[0-9][0-9.]*" "$_f" | head -n1 | sed 's/^"[^"]*":[[:space:]]*//')
        elif grep -q "\"$2\"[[:space:]]*:[[:space:]]*\"" "$_f" 2>/dev/null; then
            _v=$(grep -o "\"$2\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" "$_f" | head -n1 | sed 's/^"[^"]*":[[:space:]]*"//; s/"$//')
        fi
        [[ -n "$_v" ]] && printf '%s\n' "$_v"
    fi
}

user_delete_record() { rm -f "$USERS_DIR/$1.json"; }

# _db_user_live PROTO USER [UUID] -> 0 when the user is present in
# the LIVE service config (not just the .db), 1 when absent.
# v2.52 (M2): the .db protocol add/del/renew scripts use this so a
# user is only reported added/deleted when the running service
# agrees. Mieru has no on-disk live config; its check reads the
# daemon via `mita describe config` and returns 2 when the daemon
# cannot be read (callers treat 2 as "cannot verify", not "absent").
_db_user_live() {
    local proto="$1" user="$2" uuid="${3:-}"
    case "$proto" in
        anytls)
            [[ -f /etc/sing-box/config.json ]] || return 1
            jq -e --arg u "$user" '[.inbounds[] | select(.tag == "anytls-in") | .users[]? | select(.name == $u)] | length > 0' /etc/sing-box/config.json >/dev/null 2>&1
            ;;
        tuic)
            [[ -f /etc/sing-box/config.json ]] || return 1
            jq -e --arg u "$user" '[.inbounds[] | select(.tag == "tuic-in") | .users[]? | select(.name == $u)] | length > 0' /etc/sing-box/config.json >/dev/null 2>&1
            ;;
        hysteria)
            [[ -f /etc/hysteria/config.yaml ]] || return 1
            # Only the userpass: block counts (a user named "url"
            # would otherwise match the masquerade proxy line).
            awk '/^  userpass:/{f=1;next} /^[^ ]/{f=0} f' /etc/hysteria/config.yaml \
                | grep -qE "^    (\"$user\"|$user):" 2>/dev/null
            ;;
        juicity)
            [[ -f /etc/juicity/server.json ]] || return 1
            [[ -n "$uuid" ]] || return 1
            jq -e --arg k "$uuid" '.users | has($k)' /etc/juicity/server.json >/dev/null 2>&1
            ;;
        mieru)
            command -v mita >/dev/null 2>&1 || return 2
            local _cfg
            _cfg=$(mita describe config 2>/dev/null) || return 2
            printf '%s' "$_cfg" | grep -q "\"name\": \"$user\"" 2>/dev/null
            ;;
        *) return 1 ;;
    esac
}

# list_users PROTOCOL -> "username|expiry|uuid" lines, one per user.
# Reads the Xray config (source of truth for clients) and merges the
# record files so expiry/limits are shown. One line per real user —
# a user with several protocol inbounds is listed ONCE.
list_users() {
    local proto="$1" tag_prefix=""
    case "$proto" in
        vmess) tag_prefix="vmess" ;;
        vless) tag_prefix="vless" ;;
        reality) tag_prefix="vless-reality" ;;
        trojan) tag_prefix="trojan" ;;
        ssws) tag_prefix="ssws" ;;
        ssh) tag_prefix="ssh" ;;
        *) tag_prefix="$proto" ;;
    esac
    if [[ "$proto" == "ssh" ]]; then
        for f in "$USERS_DIR"/*.json; do
            [[ -f "$f" ]] || continue
            local u p e
            u=$(basename "$f" .json)
            p=$(user_field "$u" protocol)
            [[ "$p" == "ssh" ]] || continue
            e=$(user_field "$u" expiry)
            printf '%s|%s|\n' "$u" "${e:-unlimited}"
        done
        # v2.53: restore the system-account fallback, but narrowly.
        # v2.52 removed it entirely, so a real SSH login account with
        # no ssh-protocol JSON record (e.g. `abdelrahman` on Oracle)
        # vanished from the menu, the TOTAL count and the panel. The
        # old fallback was too broad: it counted the cloud default
        # user (`ubuntu`) as a VPN user. Now: only UID >= 1000
        # accounts with a login shell AND a set (non-locked) password
        # in /etc/shadow, excluding known non-VPN accounts, and
        # skipping users already listed above from an ssh record.
        # (A user whose record is another protocol, e.g. tuic, is
        # still listed here if they can log in via SSH.)
        local _u _x _uid _gid _gecos _home _shell _sp
        while IFS=: read -r _u _x _uid _gid _gecos _home _shell; do
            case "$_u" in
                root|ubuntu|opc|mita|nobody) continue ;;
            esac
            [[ "$_uid" -ge 1000 ]] 2>/dev/null || continue
            case "$_shell" in
                */bash|*/sh|*/zsh) ;;
                *) continue ;;
            esac
            _sp=$(awk -F: -v u="$_u" '$1 == u { print $2 }' /etc/shadow 2>/dev/null)
            case "$_sp" in
                ""|"!"|"*"|"!!") continue ;;
            esac
            [[ "$(user_field "$_u" protocol)" == "ssh" ]] && continue
            printf '%s|%s|\n' "$_u" "unlimited"
        done < /etc/passwd
        return 0
    fi
    if [[ "$proto" == "wireguard" ]]; then
        # Parse only real peer blocks: a peer's comment is the line
        # directly before its [Peer] header. The file header holds
        # "# Copyright ..." and "# NOTE: ..." lines, which the old
        # `grep ^# ` listed as phantom users (v2.47).
        awk '/^# /{ name=$2 } /^\[Peer\]/{ if (name != "") print name; name="" }' /etc/wireguard/wg0.conf 2>/dev/null | while read -r u; do
            local e
            e=$(user_field "$u" expiry)
            printf '%s|%s|\n' "$u" "${e:-unlimited}"
        done
        return 0
    fi
    if [[ "$proto" == "zivpn" ]]; then
        # v3: NF>=2 guard + skip comments — blank lines printed
        # as "||" and comment lines as "#|...|" empty user rows.
        awk 'NF>=2 && $1 !~ /^#/ {print $1"|"$2"|"}' /etc/zivpn/users.db 2>/dev/null
        return 0
    fi
    if [[ "$proto" == "openvpn" ]]; then
        # Records are the source of truth; the PKI holds the certs.
        # list-openvpn.sh cross-checks the two (orphaned certs and
        # records without a cert are shown there).
        for f in "$USERS_DIR"/*.json; do
            [[ -f "$f" ]] || continue
            local u p e
            u=$(basename "$f" .json)
            p=$(user_field "$u" protocol)
            [[ "$p" == "openvpn" ]] || continue
            e=$(user_field "$u" expiry)
            printf '%s|%s|\n' "$u" "${e:-unlimited}"
        done
        return 0
    fi
    # v2.48: the six .db protocols used to fall through to the Xray
    # branch and return nothing (their users are not in the Xray
    # config). Read their own databases, mirroring zivpn above.
    # Field layout: hysteria/anytls/mieru/tuic/ikev2 "user pass exp"
    # (tuic "user uuid pass exp"); juicity "user uuid pass exp".
    case "$proto" in
        hysteria) awk '{print $1"|"$3"|"}' /etc/hysteria/users.db 2>/dev/null; return 0 ;;
        anytls)   awk '{print $1"|"$3"|"}' /etc/sing-box/users.db 2>/dev/null; return 0 ;;
        juicity)  awk '{print $1"|"$4"|"}' /etc/juicity/users.db 2>/dev/null; return 0 ;;
        mieru)    awk '{print $1"|"$3"|"}' /etc/mieru/users.db 2>/dev/null; return 0 ;;
        tuic)     awk '{print $1"|"$4"|"}' /etc/sing-box/tuic-users.db 2>/dev/null; return 0 ;;
        ikev2)    awk '{print $1"|"$3"|"}' /etc/ikev2/users.db 2>/dev/null; return 0 ;;
    esac
    [[ -f "$XRAY_CONFIG" ]] || return 0
    jq -r --arg p "$tag_prefix" '
        [.inbounds[] | select(.tag | startswith($p)) | .settings.clients[]?]
        | unique_by(.email)
        | .[] | "\(.email)"' "$XRAY_CONFIG" 2>/dev/null | while read -r u; do
        [[ -n "$u" ]] || continue
        # v2.48: the vless-reality inbound carries every VLESS user,
        # so without this the Reality menu counted all of them. A
        # Reality user is one whose record protocol is "reality".
        if [[ "$proto" == "reality" ]]; then
            [[ "$(user_field "$u" protocol)" == "reality" ]] || continue
        fi
        local e uuid
        e=$(user_field "$u" expiry); uuid=$(user_field "$u" uuid)
        printf '%s|%s|%s\n' "$u" "${e:-unlimited}" "${uuid:-}"
    done
}

# ---------- shared locks (v3, AVP-004) ----------
# Canonical lock dir: root-owned 0700 under /run (tmpfs — a stale
# lock can never survive a reboot). Lock files are 0600 and are
# NEVER deleted while held: flock releases when the holder's fd
# closes, even on SIGKILL, so deleting the file would only invite
# two holders. The fd is allocated dynamically (exec {var}>>) so
# it can never collide with the fixed fd 9 that usage-collect.sh
# and check-limits.sh already use for their own locks. A depth
# counter makes nested lock/unlock pairs safe (a nested acquire
# is a no-op, a nested release only decrements).
AUTOVPN_RUN_DIR="/run/autovpn"
AUTOVPN_XRAY_LOCK="$AUTOVPN_RUN_DIR/xray.lock"
_XRAY_LOCK_FD=""
_XRAY_LOCK_DEPTH=0

# xray_lock — take the exclusive Xray config lock (blocking, max
# 120s). Every read-modify-write of /etc/xray/config.json must hold
# it, or two concurrent writers read the same old config and the
# second apply silently restores the first writer's removed
# credential (a revoked user comes back). Returns 1 on failure.
xray_lock() {
    if (( _XRAY_LOCK_DEPTH > 0 )); then
        _XRAY_LOCK_DEPTH=$(( _XRAY_LOCK_DEPTH + 1 ))
        return 0
    fi
    mkdir -p "$AUTOVPN_RUN_DIR" 2>/dev/null || return 1
    chmod 700 "$AUTOVPN_RUN_DIR" 2>/dev/null || true
    local _fd
    exec {_fd}>>"$AUTOVPN_XRAY_LOCK" 2>/dev/null || return 1
    chmod 600 "$AUTOVPN_XRAY_LOCK" 2>/dev/null || true
    if ! flock -w 120 "$_fd" 2>/dev/null; then
        exec {_fd}>&- 2>/dev/null || true
        echo "ERROR: Could not acquire the Xray config lock ($AUTOVPN_XRAY_LOCK) within 120s — another Xray edit may be stuck. Aborting (config untouched)." >&2
        return 1
    fi
    _XRAY_LOCK_FD="$_fd"
    _XRAY_LOCK_DEPTH=1
    return 0
}

# xray_unlock — release the Xray config lock.
xray_unlock() {
    (( _XRAY_LOCK_DEPTH > 0 )) || return 0
    _XRAY_LOCK_DEPTH=$(( _XRAY_LOCK_DEPTH - 1 ))
    (( _XRAY_LOCK_DEPTH > 0 )) && return 0
    flock -u "$_XRAY_LOCK_FD" 2>/dev/null || true
    exec {_XRAY_LOCK_FD}>&- 2>/dev/null || true
    _XRAY_LOCK_FD=""
    return 0
}

# xray_edit_locked JQ_PROGRAM [JQ_ARGS...] — run one jq program
# against the live Xray config under the Xray lock and apply the
# result atomically (via xray_apply). The program reads
# $XRAY_CONFIG and writes the new config to stdout; JQ_ARGS are
# jq options (--arg/--argjson) passed BEFORE the program, exactly
# as jq expects. Returns 0 on success, 1 on failure with the live
# config untouched. All CLI Xray writers must go through this —
# the panel/bot still write the config directly, so a CLI-vs-panel
# race remains until app.py takes the same lock (follow-up).
xray_edit_locked() {
    local _prog="$1"; shift
    local _tmp _rc
    xray_lock || return 1
    _tmp=$(mktemp --suffix=.json) || { xray_unlock; return 1; }
    if jq "$@" "$_prog" "$XRAY_CONFIG" > "$_tmp" 2>/dev/null; then
        xray_apply "$_tmp"
        _rc=$?
    else
        rm -f "$_tmp"
        _rc=1
    fi
    xray_unlock
    return "$_rc"
}

# ---------- Xray config helpers ----------
# xray_backup — copy config to .bak (called before every edit).
# v3 (AVP-003): the old `|| true` swallowed a failed backup, so an
# edit could commit with NO way back. A failed backup is now a
# hard error (callers that ignore the status still fail loudly at
# xray_apply, which takes its own checked backup before replacing).
xray_backup() {
    [[ -f "$XRAY_CONFIG" ]] || return 1
    cp -f "$XRAY_CONFIG" "$XRAY_CONFIG.bak" 2>/dev/null || return 1
    chmod 600 "$XRAY_CONFIG.bak" 2>/dev/null || return 1
    return 0
}

# xray_validate FILE -> 0 when the JSON is valid and xray accepts it.
# NOTE: `xray -test` decides the config format from the file EXTENSION,
# so a temp file without .json always fails ("Failed to get format") —
# that silently broke every user add/remove/UUID change. Copy to a
# .json name first when the file has no .json suffix.
xray_validate() {
    jq empty "$1" >/dev/null 2>&1 || return 1
    if [[ "$1" == *.json ]]; then
        xray -test -config "$1" >/dev/null 2>&1 || return 1
    else
        local tmpjson
        tmpjson=$(mktemp --suffix=.json)
        cp -f "$1" "$tmpjson"
        xray -test -config "$tmpjson" >/dev/null 2>&1 || { rm -f "$tmpjson"; return 1; }
        rm -f "$tmpjson"
    fi
    return 0
}

# xray_apply TMPFILE — validate, replace, restart; restores backup on failure.
# v3 (AVP-003): the old code moved the caller's temp file straight
# onto the live config. Two problems: (1) the caller's mktemp is
# usually on /tmp — a DIFFERENT filesystem — where mv is copy +
# unlink, not atomic, and can fail midway leaving a half-written
# config; (2) mv/cp/chmod failures were never checked, so a failed
# commit could still print success, and a failed rollback left the
# broken config in place. Now: the candidate is staged into the
# SAME directory as the live config (hidden .staging name, .json
# suffix so xray_validate tests it directly), re-validated as the
# exact bytes that will go live, a CHECKED backup is taken first,
# the publish is a single atomic rename, and every I/O step is
# checked — any failure aborts before the live config changes, and
# a failed restart restores the backup and verifies the restore.
xray_apply() {
    local tmp="$1" stage
    if ! xray_validate "$tmp"; then
        echo "ERROR: New Xray config is invalid — keeping the old one." >&2
        rm -f "$tmp"
        return 1
    fi
    # Stage beside the live config so the publish is one atomic
    # rename on the same filesystem (never a cross-device copy).
    # Hidden name (leading dot): a stale stage from a killed process
    # is never listed as a config and never swept into a backup.
    stage="$(dirname "$XRAY_CONFIG")/.config.staging.$$.json"
    if ! cp -f "$tmp" "$stage" 2>/dev/null; then
        echo "ERROR: Could not stage the new Xray config — keeping the old one." >&2
        rm -f "$tmp" "$stage"
        return 1
    fi
    rm -f "$tmp"
    if ! chmod 600 "$stage" 2>/dev/null; then
        echo "ERROR: Could not set permissions on the staged Xray config — keeping the old one." >&2
        rm -f "$stage"
        return 1
    fi
    # Re-validate the exact staged bytes (a copy can corrupt).
    if ! xray_validate "$stage"; then
        echo "ERROR: Staged Xray config failed validation — keeping the old one." >&2
        rm -f "$stage"
        return 1
    fi
    # Checked rollback copy FIRST: never commit without a way back.
    if [[ -f "$XRAY_CONFIG" ]]; then
        if ! cp -f "$XRAY_CONFIG" "$XRAY_CONFIG.bak" 2>/dev/null; then
            echo "ERROR: Could not back up the current Xray config — refusing to replace it." >&2
            rm -f "$stage"
            return 1
        fi
        chmod 600 "$XRAY_CONFIG.bak" 2>/dev/null || { rm -f "$stage"; return 1; }
    fi
    # Atomic publish (same directory, one rename).
    if ! mv -f "$stage" "$XRAY_CONFIG" 2>/dev/null; then
        echo "ERROR: Could not publish the new Xray config — keeping the old one." >&2
        rm -f "$stage"
        return 1
    fi
    systemctl restart xray 2>/dev/null || true
    if ! systemctl is-active --quiet xray 2>/dev/null; then
        echo "ERROR: Xray failed to start with the new config — restoring backup." >&2
        if [[ -f "$XRAY_CONFIG.bak" ]] && cp -f "$XRAY_CONFIG.bak" "$XRAY_CONFIG" 2>/dev/null; then
            chmod 600 "$XRAY_CONFIG" 2>/dev/null || true
            systemctl restart xray 2>/dev/null || true
            if systemctl is-active --quiet xray 2>/dev/null; then
                echo "Restored the previous Xray config; Xray is running again." >&2
                return 1
            fi
        fi
        echo "ERROR: Xray rollback FAILED — the config at $XRAY_CONFIG may be broken. Restore $XRAY_CONFIG.bak manually and run: systemctl restart xray" >&2
        return 1
    fi
    return 0
}

# xray_tags_for PROTOCOL -> space-separated inbound tags
# Every VLESS user is automatically available over Reality too: the
# "vless-reality" inbound is part of the vless set, so one _jq_add
# puts the same UUID on WS, gRPC, mKCP, XHTTP-H3 and Reality. A
# "reality" user is a VLESS user whose record says so — same tags.
xray_tags_for() {
    case "$1" in
        vmess)  echo "vmess-ws-tls vmess-ws-nontls vmess-grpc vmess-mkcp" ;;
        vless)  echo "vless-ws-tls vless-ws-nontls vless-grpc vless-mkcp vless-xhttp-h3 vless-reality" ;;
        reality) xray_tags_for vless ;;
        trojan) echo "trojan-ws-tls trojan-grpc" ;;
        ssws)   echo "ssws-ws-tls ssws-ws-nontls ssws-grpc" ;;
        *)      echo "" ;;
    esac
}

# xray_client_field PROTOCOL -> client identity field ("id" or "password")
xray_client_field() {
    case "$1" in vmess|vless|reality) echo "id" ;; *) echo "password" ;; esac
}

# ---------- pause ----------
pause() { read -n 1 -s -r -p "Press any key to continue..." ; echo ""; }

# ==========================================================
#  ONLINE USERS — REAL counting, no invented numbers.
#  How each protocol is counted (also documented in README):
#   SSH:       `who` — real logged-in sshd sessions. A user is online
#              while at least one sshd session exists for them.
#   Xray:      /var/log/xray/access.log, last 15 minutes. Xray writes
#              one "accepted ... [email >> outbound]" line per
#              connection; distinct emails in the window are online.
#              This counts users with traffic in the last 15 minutes
#              (Xray keeps no persistent session table).
#   WireGuard: `wg show wg0 latest-handshakes` — a peer is online
#              when its last handshake was within the last 180 seconds.
#   OpenVPN:   /etc/openvpn/server/openvpn-status.log CLIENT_LIST rows.
#   ZiVPN / UDP Custom / BadVPN / SlowDNS: no per-user session table
#              exists, so these report nothing (never a fake number).
# ==========================================================

# ssh_online_users -> distinct usernames with an active sshd session
ssh_online_users() {
    who 2>/dev/null | awk '{print $1}' | sort -u
}

# ssh_session_count USER -> number of active sessions for that user
ssh_session_count() {
    who 2>/dev/null | awk -v u="$1" '$1 == u' | wc -l
}

# xray_online_users [WINDOW_MINUTES] -> "email|last_ip" lines, distinct emails
# Xray log timestamps sort lexicographically ("2026/11/30 07:00:00"),
# so the 15-minute window is a plain string comparison — no awk
# time functions, works with mawk and gawk alike.
xray_online_users() {
    local window="${1:-15}" cutoff
    [[ -f "$XRAY_LOG" ]] || return 0
    cutoff=$(date -d "$window minutes ago" "+%Y/%m/%d %H:%M:%S" 2>/dev/null) || return 0
    awk -v cutoff="$cutoff" '
        /accepted/ {
            if (($1" "$2) < cutoff) next;
            i = index($0, "["); j = index($0, " >>");
            if (i > 0 && j > i) {
                em = substr($0, i + 1, j - i - 1);
                ip = $3; sub(/:[0-9]+$/, "", ip);
                seen[em] = ip;
            }
        }
        END { for (e in seen) print e"|"seen[e]; }
    ' "$XRAY_LOG" 2>/dev/null | sort
}

# wg_online_users -> usernames with a handshake in the last 180 seconds
wg_online_users() {
    local now peer key ts user
    [[ -f /etc/wireguard/wg0.conf ]] || return 0
    command -v wg >/dev/null 2>&1 || return 0
    now=$(date +%s)
    wg show wg0 latest-handshakes 2>/dev/null | while read -r key ts; do
        [[ "$ts" == "0" ]] && continue
        if (( now - ts <= 180 )); then
            user=$(awk -v k="$key" '
                /^# / { name=$2 }
                $1 == "PublicKey" && $3 == k { print name; exit }
            ' /etc/wireguard/wg0.conf)
            [[ -n "$user" ]] && printf '%s\n' "$user"
        fi
    done | sort -u
}

# openvpn_online_users -> usernames in the OpenVPN status file
openvpn_online_users() {
    local f="/etc/openvpn/server/openvpn-status.log"
    [[ -f "$f" ]] || return 0
    awk -F, '$1 == "CLIENT_LIST" { print $2 }' "$f" 2>/dev/null | sort -u
}

# online_count PROTOCOL -> number of real online users for that protocol
online_count() {
    case "$1" in
        ssh)     ssh_online_users | wc -l ;;
        xray)    xray_online_users | wc -l ;;
        wireguard) wg_online_users | wc -l ;;
        openvpn) openvpn_online_users | wc -l ;;
        *)       echo 0 ;;
    esac
}

# total_online -> sum of distinct online users across protocols
total_online() {
    local t=0
    t=$(( t + $(online_count ssh) ))
    t=$(( t + $(online_count xray) ))
    t=$(( t + $(online_count wireguard) ))
    t=$(( t + $(online_count openvpn) ))
    printf '%s' "$t"
}
