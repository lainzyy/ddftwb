#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - tools/usage-collect.sh
#  Collects per-user traffic every 5 minutes (cron) and
#  accumulates it into /etc/vpn/usage/<user>.json:
#    {"username": "...", "used_bytes": N, "updated": "...",
#     "usage_available": true|false}
#  "usage_available" is false when the user's protocol has no
#  per-user counter — the panel/bot then show "n/a" instead of
#  a false 0.00 GB. It is true once a real counter has been read
#  for that user (or always, for SSH/Xray — see below).
#
#  Real sources only, never estimated:
#   - V2Ray users (vmess/vless/trojan/ssws AND reality): the Xray
#     statistics API. The Xray config enables stats + per-user
#     uplink/downlink and an "api" inbound (dokodemo-door,
#     127.0.0.1:10085). Values read:
#     user>>><email>>>>traffic>>>uplink
#     user>>><email>>>>traffic>>>downlink
#     Reality needs NO separate collection: it is a VLESS inbound
#     (tag "vless-reality") whose clients carry the same email as
#     the other VLESS inbounds, so Reality traffic accrues to the
#     same per-user counters above.
#   - SSH users: iptables owner-match accounting. Chain VPNACCT
#     (jumped to from OUTPUT) has one rule per user:
#     -m owner --uid-owner <uid> -j RETURN. The rule's byte
#     counter is outbound bytes sent by that user's processes
#     (owner match cannot count inbound traffic).
#     v3 (AVP-054, verified live 2026-12-05 with a real Dropbear
#     session): this counts ONLY traffic from processes the user
#     spawns in a shell. Port-forwarded VPN traffic is created by
#     the root-owned Dropbear session child — the child drops
#     privileges only when it execs a shell, not for direct-tcpip
#     forwarding — so forwarded bytes are owned by UID 0 and never
#     match the user's rule (proven: forwarded socket owner UID 0,
#     shell-spawned socket owner UID 1000). SSH GB limits are
#     therefore best-effort for VPN use. Do NOT present this as
#     full VPN usage until a session-aware counter exists.
#   - Hysteria2 users: the Hysteria2 Traffic Stats API. The
#     server config enables trafficStats (see
#     hysteria/rebuild-config.sh):
#       trafficStats: { listen: 127.0.0.1:10294, secret: <secret> }
#     GET /traffic (header "Authorization: <secret>") returns
#     cumulative per-user {"user": {"tx": N, "rx": N}} since the
#     server started. Servers installed before v2.49 have no
#     trafficStats block — the endpoint is absent and Hysteria2
#     usage stays "not available" until the config is regenerated
#     (add a user, or re-run hysteria/rebuild-config.sh).
#   - Mieru users: `mita get metrics` (JSON). Per-user groups are
#     named "user - <username>" with cumulative DownloadBytes /
#     UploadBytes counters, persisted in /var/lib/mita/metrics.pb
#     (they survive restarts). The `mita get users` table is NOT
#     used: its 1Day/30Days columns are rolling windows, so a delta
#     over them would over-count as old traffic ages out.
#   - IKEv2 users: `ipsec statusall` CHILD_SA byte counters. Each
#     IKE_SA's remote identity is the EAP username; the CHILD_SA
#     lines under it carry "<N> bytes_i ... <N> bytes_o ...".
#     A few minutes of one SA's traffic can be missed if the SA is
#     deleted between two runs (its final increment is only
#     captured while the SA still exists).
#  NO per-user counter exists for these protocols, so their usage
#  is recorded as "not available" (used_bytes stays 0 with
#  "usage_available": false) — total interface/port traffic is
#  NEVER attributed proportionally:
#   - AnyTLS / TUIC (sing-box): the official sing-box binaries do
#     not include the V2Ray API (with_v2ray_api build tag), and
#     the Clash API exposes connections with no user identity.
#     All users share one inbound/port, so no L3/L4 accounting
#     can tell them apart either.
#   - Juicity: juicity-server v0.5.0 exposes no metrics or stats
#     API of any kind.
#   - ZiVPN: the zivpn server exposes no per-user session table
#     or traffic counters (see udp/monitor-zivpn.sh).
#  Counters reset when a service restarts or the server reboots,
#  so this script stores the last-seen counter per user and adds
#  only the delta (current < last means the counter reset, so
#  the delta is the current value). That makes the total
#  persistent across restarts.
#  Usage: usage-collect.sh   (no output on success)
# ==========================================================
set -u
USAGE_DIR="/etc/vpn/usage"
USERS_DIR="/etc/vpn/users"
XRAY_CONFIG="/etc/xray/config.json"
mkdir -p "$USAGE_DIR" 2>/dev/null || true

# v2.52: serialize runs (cron overlap / manual run) — the
# read-modify-write below is not atomic, so two concurrent runs could
# clobber each other and lose increments. A second run exits quietly.
if command -v flock >/dev/null 2>&1; then
    exec 9>"$USAGE_DIR/.collect.lock"
    flock -n 9 2>/dev/null || exit 0
fi

# _save_usage USER USED_BYTES [KEY VALUE]... — write the usage file,
# preserving EVERY existing last_* counter except the keys being
# updated. The old _add_bytes / _store_counter rewrote the file with
# only used_bytes (or only the one last_* they were called with), so
# each run destroyed the other direction's last_* and the next run's
# delta became the FULL cumulative counter — users were falsely
# GB-locked (v2.47).
_save_usage() {
    local user="$1" used="$2" file="$USAGE_DIR/$1.json" _tmp
    shift 2
    local pairs=("$@") updated=" " i k v
    for (( i=0; i+1 < ${#pairs[@]}; i+=2 )); do updated="$updated${pairs[$i]} "; done
    # v2.52: unique temp name (mktemp) — the fixed "$file.tmp" let two
    # concurrent runs overwrite each other's in-progress file.
    _tmp=$(mktemp "$file.XXXXXX.tmp" 2>/dev/null) || _tmp="$file.tmp"
    {
        printf '{\n  "username": "%s",\n  "used_bytes": %s,\n  "updated": "%s"' \
            "$user" "$used" "$(date '+%Y-%m-%d %H:%M')"
        for (( i=0; i+1 < ${#pairs[@]}; i+=2 )); do
            printf ',\n  "last_%s": %s' "${pairs[$i]}" "${pairs[$i+1]}"
        done
        if [[ -f "$file" ]]; then
            grep -o '"last_[a-z_]*"[[:space:]]*:[[:space:]]*[0-9]*' "$file" 2>/dev/null | while IFS= read -r _line; do
                k=$(printf '%s' "$_line" | sed -n 's/^"last_\([a-z_]*\)".*/\1/p')
                v=$(printf '%s' "$_line" | grep -o '[0-9]*$')
                case "$updated" in *" $k "*) ;; *) printf ',\n  "last_%s": %s' "$k" "$v" ;; esac
            done
            # v2.49: also preserve the "usage_available" flag (set by
            # the .db protocol sections below). Without this, the next
            # _save_usage call would drop it and a user whose protocol
            # has no per-user counter would silently lose the "n/a"
            # marker and show a false 0.00 GB.
            _avail=$(grep -o '"usage_available"[[:space:]]*:[[:space:]]*\(true\|false\)' "$file" 2>/dev/null | grep -o '\(true\|false\)$' || true)
            [[ -n "$_avail" ]] && printf ',\n  "usage_available": %s' "$_avail"
        fi
        printf '\n}\n'
    } > "$_tmp"
    mv "$_tmp" "$file" 2>/dev/null || rm -f "$_tmp"
    chmod 600 "$file" 2>/dev/null || true
}

# _add_bytes USER DELTA — add DELTA bytes to the persistent total
_add_bytes() {
    local user="$1" delta="$2" used=0
    # NOTE: do NOT fold the file path into the same `local` line as
    # user= — bash expands every RHS before any assignment, so
    # file="$USAGE_DIR/$user.json" there expands with an empty $user
    # (the original bug: totals were written to usage/.json and the
    # real file never accumulated).
    local file="$USAGE_DIR/$user.json"
    [[ "$delta" -le 0 ]] && return 0
    if [[ -f "$file" ]]; then
        used=$(grep -o '"used_bytes"[[:space:]]*:[[:space:]]*[0-9]*' "$file" | grep -o '[0-9]*$' || echo 0)
        [[ -z "$used" ]] && used=0
    fi
    used=$(( used + delta ))
    _save_usage "$user" "$used"
}

# _last_counter USER KIND — read the stored last counter value
_last_counter() {
    local file="$USAGE_DIR/$1.json"
    [[ -f "$file" ]] || { echo 0; return; }
    local v
    v=$(grep -o "\"last_$2\"[[:space:]]*:[[:space:]]*[0-9]*" "$file" | grep -o '[0-9]*$' || echo 0)
    [[ -z "$v" ]] && v=0
    echo "$v"
}

# _store_counter USER KIND VALUE — persist the last counter value
_store_counter() {
    local file="$USAGE_DIR/$1.json" used=0
    if [[ -f "$file" ]]; then
        used=$(grep -o '"used_bytes"[[:space:]]*:[[:space:]]*[0-9]*' "$file" | grep -o '[0-9]*$' || echo 0)
        [[ -z "$used" ]] && used=0
    fi
    _save_usage "$1" "$used" "$2" "$3"
}

# _set_usage_available USER true|false — record whether this user's
# usage is actually measured. The flag is a top-level boolean in
# the usage file (preserved by _save_usage, see above) and is what
# the panel/bot read to show "n/a" instead of 0.00 GB. When jq is
# missing and the file already exists, the flag is left alone —
# the flag is display-only; used_bytes stays authoritative.
_set_usage_available() {
    local user="$1" value="$2" file="$USAGE_DIR/$1.json" tmp
    if [[ -f "$file" ]] && command -v jq >/dev/null 2>&1; then
        tmp=$(mktemp)
        if jq --argjson v "$value" '.usage_available = $v' "$file" > "$tmp" 2>/dev/null; then
            mv "$tmp" "$file" 2>/dev/null || rm -f "$tmp"
            chmod 600 "$file" 2>/dev/null || true
        else
            rm -f "$tmp"
        fi
    elif [[ ! -f "$file" ]]; then
        printf '{\n  "username": "%s",\n  "used_bytes": 0,\n  "updated": "%s",\n  "usage_available": %s\n}\n' \
            "$user" "$(date '+%Y-%m-%d %H:%M')" "$value" > "$file" 2>/dev/null || true
        chmod 600 "$file" 2>/dev/null || true
    fi
}

# _mark_proto_users DBFILE true|false — set usage_available for
# every user listed in a protocol's .db file (first field).
_mark_proto_users() {
    local db="$1" value="$2"
    [[ -f "$db" ]] || return 0
    awk '{print $1}' "$db" 2>/dev/null | while read -r _u; do
        [[ -n "$_u" ]] || continue
        _set_usage_available "$_u" "$value"
    done
}

# ---------- V2Ray: Xray statistics API ----------
if command -v xray >/dev/null 2>&1 && [[ -f "$XRAY_CONFIG" ]]; then
    stats=$(xray api statsquery --server=127.0.0.1:10085 2>/dev/null || true)
    if [[ -n "$stats" ]]; then
        # v3 (AVP-101): Xray 26.x statsquery emits JSON, not the flat
        # lines the old parser expected:
        #   {"stat":[{"name":"user>>>alice>>>traffic>>>uplink","value":178}, ...]}
        # (a zero counter omits "value"). The old sed never matched,
        # so Xray usage NEVER accumulated and Xray GB quotas NEVER
        # fired (verified live against Xray 26.11.9, the pinned
        # version). Parse the JSON with jq when available; keep the
        # flat-line parser as a fallback for older xray output.
        if command -v jq >/dev/null 2>&1 && printf '%s' "$stats" | jq -e . >/dev/null 2>&1; then
            printf '%s' "$stats" | jq -r '.stat[]? | select(.name | test("^user>>>[^>]+>>>traffic>>>(uplink|downlink)$")) | (.name | split(">>>")) as $p | "\($p[1]) \($p[3]) \(.value // 0)"' 2>/dev/null | while read -r name kind value; do
                # No user record for this email (stale client left in
                # the config, or a typo): skip it instead of creating
                # an orphan usage file for a user that does not exist.
                [[ -f "$USERS_DIR/$name.json" ]] || continue
                [[ "$value" =~ ^[0-9]+$ ]] || continue
                last=$(_last_counter "$name" "xray_$kind")
                if (( value >= last )); then delta=$(( value - last )); else delta=$value; fi
                _add_bytes "$name" "$delta"
                _store_counter "$name" "xray_$kind" "$value"
            done
        else
            # Legacy flat-line format (older xray):
            #   user>>>alice>>>traffic>>>uplink: 12345
            #   user>>>alice>>>traffic>>>downlink: 67890
            printf '%s\n' "$stats" | while IFS= read -r line; do
                name=$(printf '%s' "$line" | sed -n 's/^user>>>\([^>]*\)>>>traffic>>>\(uplink\|downlink\):[[:space:]]*\([0-9]*\).*/\1/p')
                [[ -n "$name" ]] || continue
                # No user record for this email (stale client left in the
                # config, or a typo): skip it instead of creating an
                # orphan usage file for a user that does not exist.
                [[ -f "$USERS_DIR/$name.json" ]] || continue
                kind=$(printf '%s' "$line" | sed -n 's/^user>>>[^>]*>>>traffic>>>\(uplink\|downlink\):.*/\1/p')
                value=$(printf '%s' "$line" | grep -o '[0-9]*$')
                [[ "$value" =~ ^[0-9]+$ ]] || continue
                last=$(_last_counter "$name" "xray_$kind")
                if (( value >= last )); then delta=$(( value - last )); else delta=$value; fi
                _add_bytes "$name" "$delta"
                _store_counter "$name" "xray_$kind" "$value"
            done
        fi
    fi
fi

# ---------- SSH: iptables owner-match counters ----------
if command -v iptables >/dev/null 2>&1; then
    iptables -L VPNACCT -vnx 2>/dev/null | awk '$1 ~ /^[0-9]+$/ && /owner UID match/ {
        # fields: pkts bytes target prot opt in out source destination ... owner UID match <uid>
        for (i=1; i<=NF; i++) if ($i == "UID") uid = $(i+2)
        print uid" "$2
    }' | while read -r uid bytes; do
        [[ "$uid" =~ ^[0-9]+$ && "$bytes" =~ ^[0-9]+$ ]] || continue
        user=$(getent passwd "$uid" 2>/dev/null | cut -d: -f1)
        [[ -n "$user" ]] || continue
        last=$(_last_counter "$user" "ssh")
        if (( bytes >= last )); then delta=$(( bytes - last )); else delta=$bytes; fi
        _add_bytes "$user" "$delta"
        _store_counter "$user" "ssh" "$bytes"
    done
fi

# ---------- Hysteria2: Traffic Stats API ----------
# GET /traffic returns cumulative per-user {"user": {"tx": N, "rx": N}}
# since the server started. Auth is the "Authorization: <secret>"
# header (all three endpoints use it). A non-clear read is used on
# purpose: the delta logic above (last_hysteria) is the same as for
# Xray/SSH, so a failed collector run loses nothing (the ?clear=1
# variant would lose traffic if this script died mid-run).
# The secret is NEVER passed on the curl command line (it would be
# visible in `ps`): it goes in a mode-600 curl config file instead.
HY_STATS_SECRET_FILE="/etc/hysteria/traffic-stats.secret"
if [[ -s "$HY_STATS_SECRET_FILE" ]] && command -v curl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    _hy_secret=$(cat "$HY_STATS_SECRET_FILE" 2>/dev/null | tr -d '[:space:]')
    _hy_cfg=$(mktemp)
    chmod 600 "$_hy_cfg" 2>/dev/null || true
    printf 'header = "Authorization: %s"\n' "$_hy_secret" > "$_hy_cfg"
    _hy_json=$(curl -fsSL -m 10 -K "$_hy_cfg" http://127.0.0.1:10294/traffic 2>/dev/null || true)
    rm -f "$_hy_cfg"
    if printf '%s' "$_hy_json" | jq -e 'type == "object"' >/dev/null 2>&1; then
        printf '%s' "$_hy_json" | jq -r 'to_entries[] | "\(.key) \(.value.tx // 0) \(.value.rx // 0)"' 2>/dev/null | while read -r _user _tx _rx; do
            [[ "$_tx" =~ ^[0-9]+$ && "$_rx" =~ ^[0-9]+$ ]] || continue
            # Only real users of this protocol (a name in the stats
            # map that is not in users.db is ignored, never inventoried).
            grep -q "^$_user[[:space:]]" /etc/hysteria/users.db 2>/dev/null || continue
            _total=$(( _tx + _rx ))
            _last=$(_last_counter "$_user" "hysteria")
            if (( _total >= _last )); then _delta=$(( _total - _last )); else _delta=$_total; fi
            _add_bytes "$_user" "$_delta"
            _store_counter "$_user" "hysteria" "$_total"
        done
        _mark_proto_users /etc/hysteria/users.db true
    else
        # Endpoint absent (config predates v2.49 — no trafficStats
        # block) or unreachable: usage is not available yet.
        _mark_proto_users /etc/hysteria/users.db false
    fi
elif [[ ! -s "$HY_STATS_SECRET_FILE" ]]; then
    # No Traffic Stats secret: the hysteria config has no
    # trafficStats block (pre-v2.49 install), or Hysteria2 is not
    # installed at all (then users.db does not exist either and
    # _mark_proto_users is a no-op).
    _mark_proto_users /etc/hysteria/users.db false
fi

# ---------- Mieru: mita get metrics ----------
# Per-user groups are "user - <username>" with cumulative
# DownloadBytes/UploadBytes counters. The jq filter accepts a plain
# number, or an object carrying .Total/.Value (defensive shape
# handling — the metric is a counter either way); any other shape
# yields 0 and is skipped, never guessed.
if command -v mita >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    _mi_json=$(mita get metrics 2>/dev/null || true)
    if printf '%s' "$_mi_json" | jq -e 'type == "object"' >/dev/null 2>&1; then
        printf '%s' "$_mi_json" | jq -r '
            to_entries[] | select(.key | startswith("user - ")) |
            (.key | sub("^user - "; "")) as $u |
            ((.value.DownloadBytes // .value.traffic.DownloadBytes // 0)
                | if type == "number" then . elif type == "object" then (.Total // .Value // 0) else 0 end) as $down |
            ((.value.UploadBytes // .value.traffic.UploadBytes // 0)
                | if type == "number" then . elif type == "object" then (.Total // .Value // 0) else 0 end) as $up |
            # mita may report the counters as floats (e.g. 12345.0):
            # floor the total so the integer-only check below accepts it.
            "\($u) \(($down + $up) | floor)"
        ' 2>/dev/null | while read -r _user _total; do
            [[ "$_total" =~ ^[0-9]+$ ]] || continue
            grep -q "^$_user[[:space:]]" /etc/mieru/users.db 2>/dev/null || continue
            _last=$(_last_counter "$_user" "mieru")
            if (( _total >= _last )); then _delta=$(( _total - _last )); else _delta=$_total; fi
            _add_bytes "$_user" "$_delta"
            _store_counter "$_user" "mieru" "$_total"
        done
        _mark_proto_users /etc/mieru/users.db true
    else
        # mita is installed but the daemon did not answer.
        _mark_proto_users /etc/mieru/users.db false
    fi
fi

# ---------- IKEv2: strongSwan CHILD_SA byte counters ----------
# `ipsec statusall` prints one IKE_SA per connected user (remote
# identity = the EAP username) and, under it, CHILD_SA lines with
# "<N> bytes_i (...) <N> bytes_o (...)". awk sums both directions
# per identity across all of that user's SAs (a user on two devices
# has two IKE_SAs). Counters reset on rekey/reconnect — the delta
# logic handles that, the same as the Xray/SSH counters.
if command -v ipsec >/dev/null 2>&1; then
    _ike_status=$(ipsec statusall 2>/dev/null); _ike_rc=$?
    if (( _ike_rc == 0 )); then
        printf '%s\n' "$_ike_status" | awk '
            /: ESTABLISHED / {
                cur = $0
                sub(/.*\[/, "", cur)
                sub(/\].*/, "", cur)
                next
            }
            /bytes_i/ && cur != "" {
                bi = 0; bo = 0
                if (match($0, /[0-9]+ bytes_i/)) { s = substr($0, RSTART, RLENGTH); sub(/ bytes_i/, "", s); bi = s + 0 }
                if (match($0, /[0-9]+ bytes_o/)) { s = substr($0, RSTART, RLENGTH); sub(/ bytes_o/, "", s); bo = s + 0 }
                total[cur] += bi + bo
            }
            END { for (u in total) print u, total[u] }
        ' | while read -r _user _total; do
            [[ "$_total" =~ ^[0-9]+$ ]] || continue
            grep -q "^$_user[[:space:]]" /etc/ikev2/users.db 2>/dev/null || continue
            _last=$(_last_counter "$_user" "ikev2")
            if (( _total >= _last )); then _delta=$(( _total - _last )); else _delta=$_total; fi
            _add_bytes "$_user" "$_delta"
            _store_counter "$_user" "ikev2" "$_total"
        done
        _mark_proto_users /etc/ikev2/users.db true
    else
        # charon is down (or ipsec could not talk to it).
        _mark_proto_users /etc/ikev2/users.db false
    fi
fi

# ---------- No per-user counter: AnyTLS / TUIC / Juicity / ZiVPN ----------
# See the file header for why each of these has no reliable source.
# Their users are marked "not available" so the panel/bot show "n/a"
# instead of a false 0.00 GB. used_bytes stays 0 and no limit is
# enforced for them (see tools/check-limits.sh).
_mark_proto_users /etc/sing-box/users.db false
_mark_proto_users /etc/sing-box/tuic-users.db false
_mark_proto_users /etc/juicity/users.db false
_mark_proto_users /etc/zivpn/users.db false

exit 0
