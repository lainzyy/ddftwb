#!/bin/bash
# 2026//ddftwb
# Stage validated IKEv2 credentials and reload them without dropping sessions.
set -u
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$BASE/tools/config-rebuild.sh" || exit 1
DB=/etc/ikev2/users.db
mkdir -p /etc/ikev2 || exit 1
touch "$DB" || exit 1
config_rebuild_begin /etc/ipsec.secrets strongswan-starter udp 500 || exit 1
config_rebuild_records "$DB" 3 > "$_REBUILD_STAGE/records.json" || exit 1
# Passwords use the existing DB alphabet; reject data that could inject syntax.
jq -e 'all(.[]; .[1] | test("^[A-Za-z0-9]{1,64}$"))' "$_REBUILD_STAGE/records.json" >/dev/null || exit 1
{
    printf ': RSA "privkey.pem"\n'
    jq -r '.[] | .[0] + " : EAP " + (.[1] | @json)' "$_REBUILD_STAGE/records.json"
} > "$_REBUILD_STAGE/candidate" || exit 1
[[ $# == 0 || ( $# == 1 && "$1" == --no-restart ) ]] || exit 1
chmod 600 "$_REBUILD_STAGE/candidate" && mv -f "$_REBUILD_STAGE/candidate" "$_REBUILD_LIVE" || exit 1
_REBUILD_PROMOTED=1
[[ "${1:-}" == --no-restart ]] || ipsec rereadsecrets || exit 1
