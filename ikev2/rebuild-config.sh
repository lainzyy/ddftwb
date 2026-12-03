#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - ikev2/rebuild-config.sh — rebuilds
# /etc/ipsec.secrets from /etc/ikev2/users.db (lines:
# "username password expiry") and reloads the secrets live
# with `ipsec rereadsecrets` (no restart, no dropped
# sessions). The first line is always the RSA server key.
# NOTE: StrongSwan itself has no per-user expiry — the
# expiry in users.db is enforced by the project's own
# tooling (check-limits.sh removes expired users).
set -u
DB="/etc/ikev2/users.db"
SECRETS="/etc/ipsec.secrets"
mkdir -p /etc/ikev2
touch "$DB"

{
    printf ': RSA "privkey.pem"\n'
    while read -r u p _exp; do
        [[ -z "$u" ]] && continue
        printf '%s : EAP "%s"\n' "$u" "$p"
    done < "$DB"
} > "$SECRETS"
chmod 600 "$SECRETS"

# Reload the secrets live (no restart, no dropped sessions).
ipsec rereadsecrets 2>/dev/null || true
