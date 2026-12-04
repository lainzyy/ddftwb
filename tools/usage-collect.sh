#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - tools/usage-collect.sh
#  Collects per-user traffic every 5 minutes (cron) and
#  accumulates it into /etc/vpn/usage/<user>.json:
#    {"username": "...", "used_bytes": N, "updated": "..."}
#
#  Real sources only, never estimated:
#   - V2Ray users: the Xray statistics API. The Xray config
#     enables stats + per-user uplink/downlink and an "api"
#     inbound (dokodemo-door, 127.0.0.1:10085). Values read:
#     user>>><email>>>>traffic>>>uplink
#     user>>><email>>>>traffic>>>downlink
#   - SSH users: iptables owner-match accounting. Chain VPNACCT
#     (jumped to from OUTPUT) has one rule per user:
#     -m owner --uid-owner <uid> -j RETURN. The rule's byte
#     counter is outbound bytes sent by that user's processes
#     (owner match cannot count inbound traffic).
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

# _save_usage USER USED_BYTES [KEY VALUE]... — write the usage file,
# preserving EVERY existing last_* counter except the keys being
# updated. The old _add_bytes / _store_counter rewrote the file with
# only used_bytes (or only the one last_* they were called with), so
# each run destroyed the other direction's last_* and the next run's
# delta became the FULL cumulative counter — users were falsely
# GB-locked (v2.47).
_save_usage() {
    local user="$1" used="$2" file="$USAGE_DIR/$1.json"
    shift 2
    local pairs=("$@") updated=" " i k v
    for (( i=0; i+1 < ${#pairs[@]}; i+=2 )); do updated="$updated${pairs[$i]} "; done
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
        fi
        printf '\n}\n'
    } > "$file.tmp"
    mv "$file.tmp" "$file" 2>/dev/null || true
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

# ---------- V2Ray: Xray statistics API ----------
if command -v xray >/dev/null 2>&1 && [[ -f "$XRAY_CONFIG" ]]; then
    stats=$(xray api statsquery --server=127.0.0.1:10085 2>/dev/null || true)
    if [[ -n "$stats" ]]; then
        # statsquery prints lines like:
        #   user>>>alice>>>traffic>>>uplink: 12345
        #   user>>>alice>>>traffic>>>downlink: 67890
        printf '%s\n' "$stats" | while IFS= read -r line; do
            name=$(printf '%s' "$line" | sed -n 's/^user>>>\([^>]*\)>>>traffic>>>\(uplink\|downlink\):[[:space:]]*\([0-9]*\).*/\1/p')
            [[ -n "$name" ]] || continue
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

exit 0
