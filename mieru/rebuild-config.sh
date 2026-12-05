#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - mieru/rebuild-config.sh — rebuilds the Mieru
# server config from /etc/mieru/users.db (lines: "username
# password expiry") and applies it with `mita replace config`
# + `mita reload`. User changes do NOT disturb active
# connections; only port changes need a restart.
# NOTE: Mieru itself has no per-user expiry — the expiry in
# users.db is enforced by the project's own tooling
# (check-limits.sh removes expired users).
set -u
DB="/etc/mieru/users.db"
mkdir -p /etc/mieru
touch "$DB"

# Build the users array with jq (handles escaping).
USERS_JSON=$(jq -Rn '[inputs | select(test("^\\s*$") | not) | split(" ") | {name: .[0], password: .[1]}]' "$DB" 2>/dev/null || echo "[]")

# v2.54: Mieru refuses to start with zero users ("no user found"), so
# on a fresh install with an empty users.db write a placeholder with
# a random password nobody knows (mirrors Hysteria2's placeholder).
# It disappears the moment the first real user is added (the config
# is rebuilt from users.db, which has no placeholder in it).
if [[ "$USERS_JSON" == "[]" ]]; then
    _ph=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 32)
    USERS_JSON=$(jq -n --arg pw "$_ph" '[{name: "placeholder", password: $pw}]')
fi

TMPF="$(mktemp)"
jq -n --argjson users "$USERS_JSON" '{
  portBindings: [{ port: 9443, protocol: "TCP" }],
  users: $users,
  loggingLevel: "INFO"
}' > "$TMPF" 2>/dev/null || {
    echo "Failed to build Mieru config (jq missing or bad input)." >&2
    rm -f "$TMPF"
    exit 1
}

if command -v mita >/dev/null 2>&1; then
    # v2.48: a failed replace must abort (old config stays live)
    # instead of reloading/starting anyway on a broken config.
    if ! mita replace config "$TMPF" 2>/dev/null; then
        echo "ERROR: mita replace config failed — keeping the previous config." >&2
        rm -f "$TMPF"
        exit 1
    fi
    # v2.52: a failed reload AND a failed start used to be swallowed
    # (|| true), leaving the server down with exit 0. Fail loudly
    # instead, then verify the server is actually listening.
    if ! mita reload 2>/dev/null && ! mita start 2>/dev/null; then
        echo "ERROR: mita reload and mita start both failed — Mieru server is not running." >&2
        rm -f "$TMPF"
        exit 1
    fi
    if command -v ss >/dev/null 2>&1; then
        _ok=0
        for _i in 1 2 3 4 5; do
            if ss -ltn 2>/dev/null | grep -q ':9443 '; then _ok=1; break; fi
            sleep 1
        done
        if [[ "$_ok" != 1 ]]; then
            echo "ERROR: Mieru server is not listening on TCP 9443 after config reload." >&2
            rm -f "$TMPF"
            exit 1
        fi
    fi
fi
rm -f "$TMPF"
