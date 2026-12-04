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
    mita reload 2>/dev/null || mita start 2>/dev/null || true
fi
rm -f "$TMPF"
