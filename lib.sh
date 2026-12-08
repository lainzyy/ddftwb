#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - lib.sh
#  Shared runtime library for the menu, sub-menus and tools.
#  Installed to /etc/autoscriptvpn/lib.sh by setup.sh.
#  Sourced by menu.sh, xray/*.sh, ssh/*.sh, wg/*.sh, udp/*.sh
#  and tools/*.sh — never run directly.
# ==========================================================

# shellcheck disable=SC2034  # VPN_DIR/COPYRIGHT_LINE are read by the
# menu and tool scripts that source this file at runtime.
VPN_DIR="/etc/vpn"
USERS_DIR="/etc/vpn/users"
XRAY_CONFIG="/etc/xray/config.json"
XRAY_LOG="/var/log/xray/access.log"
# shellcheck disable=SC2034
COPYRIGHT_LINE="2026//ddftwb"

mkdir -p "$USERS_DIR" 2>/dev/null || true

# ---------- validation ----------
valid_username() { [[ "$1" =~ ^[a-zA-Z0-9_-]{3,32}$ ]]; }
# valid_password — .db protocols store "username password expiry" as
# space-separated lines, so a password with a space or | & / breaks
# the record (and renew's sed). v2.48: letters/digits only.
valid_password() { [[ "$1" =~ ^[A-Za-z0-9]{1,64}$ ]]; }
valid_uuid() { [[ "${1,,}" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; }
new_uuid() { cat /proc/sys/kernel/random/uuid; }

# Both the restart command and every requested unit must succeed. A unit
# may remain active with its previous configuration after a failed restart.
menu_restart_services() {
    local unit failed=0
    systemctl restart "$@" 2>/dev/null || failed=1
    for unit in "$@"; do
        systemctl is-active --quiet "$unit" 2>/dev/null || failed=1
    done
    if ((failed)); then
        theme_err "Service restart failed: $*. Check systemctl status and the journal."
        return 1
    fi
    theme_ok "Services restarted."
}

# Optional VPN addons are installed explicitly from their CLI submenus.
addon_installed() {
    case "${1:-}" in
        openvpn) [[ -f /etc/openvpn/server/server.conf ]] ;;
        ikev2) [[ -f /etc/ipsec.conf && -f /etc/ikev2/users.db ]] ;;
        *) return 1 ;;
    esac
}

addon_status() {
    local unit
    case "${1:-}" in
        openvpn) unit=openvpn-server@server ;;
        ikev2) unit=strongswan-starter ;;
        *) return 1 ;;
    esac
    if systemctl is-active --quiet "$unit" 2>/dev/null; then
        printf 'ONLINE'
    elif addon_installed "$1"; then
        printf 'OFFLINE'
    else
        printf 'NOT INSTALLED'
    fi
}

addon_install() {
    local proto="${1:-}" base
    case "$proto" in openvpn | ikev2) ;; *) return 1 ;; esac
    base="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || return 1
    [[ -f "$base/install/$proto.sh" ]] || {
        echo "ERROR: Addon installer is missing. Update the scripts and retry." >&2
        return 1
    }
    bash "$base/install/$proto.sh"
}

# ---------- user records (shared by CLI, web UI and Telegram bot) ----------
# user_record USERNAME PROTOCOL UUID EXPIRY DATA_GB CONN_LIMIT
# v2.52: the old heredoc wrote the values raw — a quote in any field
# corrupted the record (and a "/" in the username escaped the file
# path). Validate the username/UUID and build the JSON with jq (or
# python3 as a fallback) so values are always escaped; numeric
# fields must be numbers (anything else becomes 0).
user_record() {
    local user="$1" proto="$2" uuid="$3" exp="$4" gb="$5" conn="$6"
    valid_username "$user" || {
        echo "ERROR: Invalid username '$user' — use 3-32 letters, digits, _ or -." >&2
        return 1
    }
    if [[ -n "$uuid" && "$proto" != "trojan" && "$proto" != "ssws" ]]; then
        valid_uuid "$uuid" || {
            echo "ERROR: Invalid UUID '$uuid'." >&2
            return 1
        }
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
    local _created _record_tmp
    _created=$(user_field "$user" created)
    [[ -n "$_created" ]] || _created="$(date +%F)"
    _record_tmp=$(mktemp "$USERS_DIR/.record.XXXXXX") || return 1
    if command -v jq >/dev/null 2>&1; then
        jq -n --arg u "$user" --arg p "$proto" --arg id "$uuid" --arg e "$exp" \
            --argjson gb "$gb" --argjson conn "$conn" --arg c "$_created" \
            '{username: $u, protocol: $p, uuid: $id, expiry: $e,
                data_limit_gb: $gb, conn_limit: $conn, created: $c}' \
            >"$_record_tmp" || {
            rm -f "$_record_tmp"
            return 1
        }
    elif command -v python3 >/dev/null 2>&1; then
        python3 - "$user" "$proto" "$uuid" "$exp" "$gb" "$conn" "$_created" "$_record_tmp" <<'PYEOF' || {
import json, sys
user, proto, uuid, exp, gb, conn, created, path = sys.argv[1:9]
rec = {"username": user, "protocol": proto, "uuid": uuid, "expiry": exp,
       "data_limit_gb": float(gb), "conn_limit": int(conn), "created": created}
with open(path, "w") as f:
    json.dump(rec, f, indent=2)
    f.write("\n")
PYEOF
            rm -f "$_record_tmp"
            return 1
        }
    else
        echo "ERROR: Neither jq nor python3 is available — cannot write the user record safely." >&2
        rm -f "$_record_tmp"
        return 1
    fi
    if ! chmod 600 "$_record_tmp" || ! mv -f -- "$_record_tmp" "$USERS_DIR/$user.json"; then
        rm -f "$_record_tmp"
        return 1
    fi
}

user_field() { # user_field USERNAME FIELD -> value (or empty)
    [[ -f "$USERS_DIR/$1.json" ]] || return 1
    if command -v jq >/dev/null 2>&1; then
        jq -r --arg f "$2" '.[$f] // empty' "$USERS_DIR/$1.json" 2>/dev/null
    else
        # v2.48: also read UNQUOTED numeric fields (data_limit_gb,
        # conn_limit are written as bare numbers) — the old fallback
        # only matched quoted strings and returned empty for them.
        grep -o "\"$2\"[[:space:]]*:[[:space:]]*-\\?[0-9][0-9.]*" "$USERS_DIR/$1.json" |
            head -n1 | sed 's/^"[^"]*":[[:space:]]*//' ||
            grep -o "\"$2\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" "$USERS_DIR/$1.json" |
            head -n1 | sed 's/^"[^"]*":[[:space:]]*"//; s/"$//'
    fi
}

user_delete_record() { rm -f "$USERS_DIR/$1.json"; }

# Stage peer removal before restart; retain client bundles and metadata on failure.
wg_remove_peers() (
    local config=/etc/wireguard/wg0.conf stage user promoted=0 active=0 recovery_failed=0
    (($# > 0)) || exit 1
    [[ -f "$config" && ! -L "$config" ]] || exit 1
    for user in "$@"; do
        valid_username "$user" || [[ "$user" =~ ^[A-Za-z0-9+/]{43}=$ ]] || exit 1
    done
    umask 077
    exec 8>/etc/wireguard/.peers.lock || exit 1
    flock -w 30 8 || exit 1
    stage=$(mktemp -d /etc/wireguard/.delete.XXXXXX) || exit 1
    systemctl is-active --quiet wg-quick@wg0 && active=1
    # shellcheck disable=SC2329  # invoked indirectly by the trap below.
    _wg_remove_finish() {
        local rc="$?"
        trap - EXIT HUP INT TERM
        if ((rc != 0 && promoted)); then
            cp -p "$stage/previous" "$stage/restore" && mv -f "$stage/restore" "$config" || recovery_failed=1
            if ((active)); then
                systemctl restart wg-quick@wg0 && systemctl is-active --quiet wg-quick@wg0 || recovery_failed=1
            else
                systemctl stop wg-quick@wg0 || recovery_failed=1
            fi
            echo "ERROR: WireGuard removal failed; account metadata was retained." >&2
        fi
        if ((recovery_failed)); then
            echo "ERROR: WireGuard recovery incomplete; private backup: $stage" >&2
        else
            rm -rf -- "$stage"
        fi
        return "$rc"
    }
    trap _wg_remove_finish EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    cp -p "$config" "$stage/previous" && cp -p "$config" "$stage/candidate" || exit 1
    python3 - "$stage/candidate" "$@" <<'PY' || exit 1
# 2026//ddftwb
from pathlib import Path
import re, sys
path = Path(sys.argv[1])
targets = set(sys.argv[2:])
lines = path.read_text().splitlines(keepends=True)
sections = [i for i, line in enumerate(lines) if re.match(r"^\s*\[[^]]+\]\s*$", line)]
remove = set()
for index, start in enumerate(sections):
    if lines[start].strip() != "[Peer]": continue
    end = sections[index + 1] if index + 1 < len(sections) else len(lines)
    # A managed name belongs to the following section, not the previous peer.
    if index + 1 < len(sections) and lines[end - 1].startswith("# "): end -= 1
    name = lines[start - 1].strip()[2:] if start and lines[start - 1].startswith("# ") else ""
    keys = [m.group(1) for line in lines[start:end]
            if (m := re.match(r"^\s*PublicKey\s*=\s*(\S+)\s*$", line))]
    if name in targets or any(key in targets for key in keys):
        remove.update(range(start - int(bool(name)), end))
path.write_text("".join(line for i, line in enumerate(lines) if i not in remove))
PY
    mv -f "$stage/candidate" "$config" || exit 1
    promoted=1
    systemctl restart wg-quick@wg0 && systemctl is-active --quiet wg-quick@wg0 || exit 1
)

# Remove one or more legacy DB users without deleting their metadata first.
# Account scripts and installer/domain operations must run serially.
db_remove_users() (
    local proto="$1" dir db base stage file i user names="" changed=0 failed=0
    shift
    case "$proto" in
        zivpn)
            dir=udp
            db=/etc/zivpn/users.db
            ;;
        hysteria | hysteria1 | juicity | mieru | ikev2)
            dir="$proto"
            db="/etc/$proto/users.db"
            ;;
        *)
            echo "ERROR: unsupported DB protocol: $proto" >&2
            exit 1
            ;;
    esac
    (($# > 0)) || exit 1
    for user in "$@"; do
        valid_username "$user" || {
            echo "ERROR: invalid username." >&2
            exit 1
        }
        names+=" $user"
    done
    base="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
    [[ -f "$base/$dir/rebuild-config.sh" && -f "$db" ]] ||
        {
            echo "ERROR: account database or rebuild helper is missing for $proto." >&2
            exit 1
        }
    exec 8>"$db.flock" || exit 1
    flock -w 30 8 || {
        echo "ERROR: account database is busy." >&2
        exit 1
    }
    umask 077
    stage=$(mktemp -d "$(dirname "$db")/.delete.XXXXXX") || exit 1
    # shellcheck disable=SC2329  # invoked indirectly by the trap below.
    _db_remove_finish() {
        local rc="$?"
        trap - EXIT HUP INT TERM
        if ((rc != 0 && changed)); then
            for i in 0 1; do
                [[ -f "$stage/$i" ]] || continue
                file="$db"
                ((i == 0)) || file="$db.locked"
                cp -p "$stage/$i" "$stage/restore.$i" && mv -f "$stage/restore.$i" "$file" || failed=1
            done
            echo "ERROR: $proto removal failed; account metadata was retained." >&2
        fi
        if ((failed)); then
            echo "ERROR: database recovery incomplete; private files: $stage" >&2
        else
            rm -rf -- "$stage"
        fi
        return "$rc"
    }
    trap _db_remove_finish EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    i=0
    for file in "$db" "$db.locked"; do
        if [[ -e "$file" || -L "$file" ]]; then
            [[ -f "$file" && ! -L "$file" ]] || exit 1
            cp -p "$file" "$stage/$i" && cp -p "$file" "$stage/new.$i" || exit 1
            awk -v names="$names " 'index(names, " " $1 " ") == 0' "$file" >"$stage/new.$i" || exit 1
        fi
        i=$((i + 1))
    done
    changed=1
    i=0
    for file in "$db" "$db.locked"; do
        [[ ! -f "$stage/new.$i" ]] || mv -f "$stage/new.$i" "$file" || exit 1
        i=$((i + 1))
    done
    bash "$base/$dir/rebuild-config.sh" || exit 1
)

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
            awk '/^  userpass:/{f=1;next} /^[^ ]/{f=0} f' /etc/hysteria/config.yaml |
                grep -qE "^    (\"$user\"|$user):" 2>/dev/null
            ;;
        hysteria1)
            [[ -f /etc/hysteria1/config.json ]] || return 1
            # v1 authenticates by password only (no userpass mode):
            # look the user's password up in users.db, then check
            # it is in the live config's password list.
            local _hp
            _hp=$(awk -v u="$user" '$1 == u {print $2; exit}' /etc/hysteria1/users.db 2>/dev/null)
            [[ -n "$_hp" ]] || return 1
            jq -e --arg p "$_hp" '.auth.config | index($p) != null' /etc/hysteria1/config.json >/dev/null 2>&1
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
                root | ubuntu | opc | mita | nobody) continue ;;
            esac
            [[ "$_uid" -ge 1000 ]] 2>/dev/null || continue
            case "$_shell" in
                */bash | */sh | */zsh) ;;
                *) continue ;;
            esac
            _sp=$(awk -F: -v u="$_u" '$1 == u { print $2 }' /etc/shadow 2>/dev/null)
            case "$_sp" in
                "" | "!" | "*" | "!!") continue ;;
            esac
            [[ "$(user_field "$_u" protocol)" == "ssh" ]] && continue
            printf '%s|%s|\n' "$_u" "unlimited"
        done </etc/passwd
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
        awk '{print $1"|"$2"|"}' /etc/zivpn/users.db 2>/dev/null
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
        hysteria)
            awk '{print $1"|"$3"|"}' /etc/hysteria/users.db 2>/dev/null
            return 0
            ;;
        anytls)
            awk '{print $1"|"$3"|"}' /etc/sing-box/users.db 2>/dev/null
            return 0
            ;;
        juicity)
            awk '{print $1"|"$4"|"}' /etc/juicity/users.db 2>/dev/null
            return 0
            ;;
        mieru)
            awk '{print $1"|"$3"|"}' /etc/mieru/users.db 2>/dev/null
            return 0
            ;;
        tuic)
            awk '{print $1"|"$4"|"}' /etc/sing-box/tuic-users.db 2>/dev/null
            return 0
            ;;
        ikev2)
            awk '{print $1"|"$3"|"}' /etc/ikev2/users.db 2>/dev/null
            return 0
            ;;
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
        e=$(user_field "$u" expiry)
        uuid=$(user_field "$u" uuid)
        printf '%s|%s|%s\n' "$u" "${e:-unlimited}" "${uuid:-}"
    done
}

# ---------- Xray config helpers ----------
# xray_backup — copy config to .bak (called before every edit)
xray_backup() { cp -f -- "$XRAY_CONFIG" "$XRAY_CONFIG.bak" && chmod 600 "$XRAY_CONFIG.bak"; }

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
        tmpjson=$(mktemp --suffix=.json) || return 1
        cp -f -- "$1" "$tmpjson" || {
            rm -f "$tmpjson"
            return 1
        }
        xray -test -config "$tmpjson" >/dev/null 2>&1 || {
            rm -f "$tmpjson"
            return 1
        }
        rm -f "$tmpjson"
    fi
    return 0
}

# xray_apply TMPFILE — validate, replace, restart; restores backup on failure
xray_apply() {
    local tmp="$1" staged rollback
    if ! xray_validate "$tmp"; then
        echo "ERROR: New Xray config is invalid — keeping the old one." >&2
        rm -f "$tmp"
        return 1
    fi
    # Stage beside the live file for an atomic rename, even when /tmp
    # is on another filesystem. Keep a private rollback copy per apply.
    staged=$(mktemp "${XRAY_CONFIG}.stage.XXXXXX") || {
        rm -f "$tmp"
        return 1
    }
    rollback=$(mktemp "${XRAY_CONFIG}.rollback.XXXXXX") || {
        rm -f "$staged" "$tmp"
        return 1
    }
    if ! cp -- "$tmp" "$staged" || ! chmod 600 "$staged" ||
        ! cp -- "$XRAY_CONFIG" "$rollback" || ! xray_backup ||
        ! mv -f -- "$staged" "$XRAY_CONFIG"; then
        echo "ERROR: Could not install the new Xray config — keeping the old one." >&2
        rm -f "$staged" "$rollback" "$tmp"
        return 1
    fi
    rm -f "$tmp"
    if ! systemctl restart xray 2>/dev/null || ! systemctl is-active --quiet xray 2>/dev/null; then
        echo "ERROR: Xray failed to start — restoring backup." >&2
        if ! mv -f -- "$rollback" "$XRAY_CONFIG"; then
            echo "ERROR: Restore failed; the previous config is preserved at $rollback." >&2
            return 1
        fi
        systemctl restart xray 2>/dev/null || true
        return 1
    fi
    rm -f "$rollback"
    return 0
}

# xray_tags_for PROTOCOL -> space-separated inbound tags
# Every VLESS user is automatically available over Reality too: the
# "vless-reality" inbound is part of the vless set, so one _jq_add
# puts the same UUID on WS, gRPC, mKCP, XHTTP-H3 and Reality. A
# "reality" user is a VLESS user whose record says so — same tags.
xray_tags_for() {
    case "$1" in
        vmess) echo "vmess-ws-tls vmess-ws-nontls vmess-grpc vmess-mkcp dnstt-vmess" ;;
        vless) echo "vless-ws-tls vless-ws-nontls vless-grpc vless-mkcp vless-xhttp-h3 vless-reality dnstt-entry" ;;
        reality) xray_tags_for vless ;;
        trojan) echo "trojan-ws-tls trojan-grpc" ;;
        ssws) echo "ssws-ws-tls ssws-ws-nontls ssws-grpc" ;;
        *) echo "" ;;
    esac
}

# xray_client_field PROTOCOL -> client identity field ("id" or "password")
xray_client_field() {
    case "$1" in vmess | vless | reality) echo "id" ;; *) echo "password" ;; esac
}

# ---------- Xray share links ----------
# One builder per link shape, shared by xray/xray-users.sh (public
# endpoint: nginx / HAProxy on 443 and 80) and dnstt/m-dnstt (loopback
# endpoint behind dnstt-client on 127.0.0.1:10000). The same account is
# printed in two different places, so without a single builder the two
# copies drift and one of them ends up handing out a broken link.
# Every builder prints the ready-to-share URI and nothing else.

# xray_vmess_ws_link PS ADD PORT ID NET PATH TLS HOST [SNI] -> vmess://...
# The SNI key is emitted only for TLS, which is what both menus did by
# hand before (a plain-WebSocket link must not carry an sni field).
xray_vmess_ws_link() {
    local ps="$1" add="$2" port="$3" id="$4" net="$5" path="$6" tls="$7" host="${8:-}" sni="${9:-}"
    local json
    json=$(printf '{"v":"2","ps":"%s","add":"%s","port":"%s","id":"%s","aid":"0","net":"%s","type":"none","host":"%s","path":"%s","tls":"%s"' \
        "$ps" "$add" "$port" "$id" "$net" "$host" "$path" "$tls")
    if [[ "$tls" == "tls" && -n "$sni" ]]; then
        json+=$(printf ',"sni":"%s"' "$sni")
    fi
    json+='}'
    printf 'vmess://%s' "$(printf '%s' "$json" | base64 -w 0 | tr -d '\n')"
}

# xray_vless_uri USER UUID HOST PORT SECURITY TYPE [PATH] [SNI] -> vless://...
# PATH is passed already percent-encoded (%2Fvless), SNI omitted when
# the link has no TLS.
xray_vless_uri() {
    local user="$1" id="$2" host="$3" port="$4" sec="$5" type="$6" path="${7:-}" sni="${8:-}"
    local uri="vless://$id@$host:$port?encryption=none&security=$sec"
    [[ -n "$sni" ]] && uri+="&sni=$sni"
    uri+="&type=$type"
    [[ -n "$path" ]] && uri+="&path=$path"
    printf '%s#%s' "$uri" "$user"
}

# xray_trojan_uri USER PASSWORD HOST PORT SECURITY TYPE [PATH] [SNI] -> trojan://...
# The password is percent-encoded here so no caller can forget it.
xray_trojan_uri() {
    local user="$1" pass="$2" host="$3" port="$4" sec="$5" type="$6" path="${7:-}" sni="${8:-}"
    local uri enc
    enc=$(printf '%s' "$pass" | jq -sRr '@uri' 2>/dev/null) || enc="$pass"
    uri="trojan://$enc@$host:$port?security=$sec"
    [[ -n "$sni" ]] && uri+="&sni=$sni"
    uri+="&type=$type"
    [[ -n "$path" ]] && uri+="&path=$path"
    printf '%s#%s' "$uri" "$user"
}

# xray_ss_uri USER CIPHER PASSWORD HOST PORT [TLS] [PLUGIN_HOST] [PATH] -> ss://...
# TLS / PLUGIN_HOST / PATH are the v2ray-plugin flags; pass "" to leave
# one out (the loopback SlowDNS-Xray link carries the path only).
xray_ss_uri() {
    local user="$1" cipher="$2" pass="$3" host="$4" port="$5" tls="${6:-}" phost="${7:-}" path="${8:-}"
    local b64 plugin enc
    b64=$(printf '%s:%s@%s:%s' "$cipher" "$pass" "$host" "$port" | base64 -w 0 | tr '+/' '-_' | tr -d '=')
    plugin="v2ray-plugin"
    [[ -n "$tls" ]] && plugin+=";$tls"
    [[ -n "$phost" ]] && plugin+=";host=$phost"
    [[ -n "$path" ]] && plugin+=";path=$path"
    enc=$(printf '%s' "$plugin" | sed -e 's|/|%2F|g' -e 's|=|%3D|g' -e 's|;|%3B|g')
    printf 'ss://%s/?plugin=%s#%s' "$b64" "$enc" "$user"
}

# ---------- NS delegation check ----------
# ns_record_status NS_DOMAIN MAIN_DOMAIN -> one token on stdout:
#   ok <target>      the NS record points at the main domain
#   missing          no NS record answers for the tunnel domain
#   mismatch <list>  an NS record exists but names something else
#   unknown          neither dig nor a probe command is available
# The NS record lives at the DNS provider, so it is the one part of a
# DNS tunnel the installer cannot create — check it right after the
# install instead of letting the first client fail. Never fatal.
# AUTOVPN_NS_CHECK_CMD replaces the probe (offline boxes and tests).
ns_record_status() {
    local ns="${1:-}" main="${2:-}" answer
    if [[ -z "$ns" || -z "$main" ]]; then
        printf 'unknown\n'
        return 0
    fi
    main="${main%.}"
    if [[ -n "${AUTOVPN_NS_CHECK_CMD:-}" ]]; then
        answer=$(bash -c "$AUTOVPN_NS_CHECK_CMD" 2>/dev/null || true)
    elif command -v dig >/dev/null 2>&1; then
        answer=$(dig +time=1 +tries=1 +short NS "$ns" 2>/dev/null || true)
    else
        printf 'unknown\n'
        return 0
    fi
    answer=$(printf '%s\n' "$answer" | tr '[:upper:]' '[:lower:]' | sed -e 's/\.$//' -e '/^$/d')
    if [[ -z "$answer" ]]; then
        printf 'missing\n'
        return 0
    fi
    if printf '%s\n' "$answer" | grep -qFx "$main"; then
        printf 'ok %s\n' "$main"
        return 0
    fi
    printf 'mismatch %s\n' "$(printf '%s\n' "$answer" | tr '\n' ' ' | sed 's/ $//')"
}

# ---------- pause ----------
pause() {
    read -n 1 -s -r -p "Press any key to continue..."
    echo ""
}

# ==========================================================
#  ONLINE USERS — REAL counting, no invented numbers.
#  How each protocol is counted (also documented in docs/REFERENCE.md):
#   SSH:       `who` — real logged-in sshd sessions. A user is online
#              while at least one sshd session exists for them.
#   Xray:      /var/log/xray/access.log, last 15 minutes. Xray writes
#              one "accepted ... [inbound >> outbound] email: user" line per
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
        / accepted / {
            if (($1" "substr($2, 1, 8)) < cutoff) next;
            # Brackets contain routing tags, not the client identity.
            if (!match($0, / email: [A-Za-z0-9_-]+[[:space:]]*$/)) next;
            em = substr($0, RSTART + 8, RLENGTH - 8);
            sub(/[[:space:]]+$/, "", em);
            ip = "";
            for (i = 3; i <= NF; i++) if ($i == "accepted") { ip = $(i-1); break; }
            sub(/^(tcp|udp):/, "", ip);
            sub(/:[0-9]+$/, "", ip);
            sub(/^\[/, "", ip); sub(/\]$/, "", ip);
            if (ip != "") seen[em] = ip;
        }
        END { for (e in seen) print e"|"seen[e]; }
    ' "$XRAY_LOG" 2>/dev/null | sort
}

# wg_online_users -> usernames with a handshake in the last 180 seconds
wg_online_users() {
    local now key ts user
    [[ -f /etc/wireguard/wg0.conf ]] || return 0
    command -v wg >/dev/null 2>&1 || return 0
    now=$(date +%s)
    wg show wg0 latest-handshakes 2>/dev/null | while read -r key ts; do
        [[ "$ts" == "0" ]] && continue
        if ((now - ts <= 180)); then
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
        ssh) ssh_online_users | wc -l ;;
        xray) xray_online_users | wc -l ;;
        wireguard) wg_online_users | wc -l ;;
        openvpn) openvpn_online_users | wc -l ;;
        *) echo 0 ;;
    esac
}

# total_online -> sum of distinct online users across protocols
total_online() {
    local t=0
    t=$((t + $(online_count ssh)))
    t=$((t + $(online_count xray)))
    t=$((t + $(online_count wireguard)))
    t=$((t + $(online_count openvpn)))
    printf '%s' "$t"
}
