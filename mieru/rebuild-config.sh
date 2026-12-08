#!/bin/bash
# 2026//ddftwb
# Rebuild Mieru users through its CLI while retaining other existing settings.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/tools/config-rebuild.sh"
DB=/etc/mieru/users.db
command -v mita >/dev/null 2>&1 || {
    echo "ERROR: mita is not installed." >&2
    exit 1
}
mkdir -p /etc/mieru || exit 1
touch "$DB" || exit 1
config_rebuild_begin "${MITA_CONFIG_FILE:-${MITA_CONFIG_JSON_FILE:-/etc/mita/server.conf.pb}}" mita tcp 9443 || exit 1
RECORDS=$(config_rebuild_records "$DB" 3) || exit 1
USERS_JSON=$(printf '%s' "$RECORDS" | jq 'map({name: .[0], password: .[1]})') || exit 1
# Mieru requires a nonempty list even before the first real account exists.
# Keep the random inaccessible bootstrap identity out of the account DB.
if [[ "$USERS_JSON" == '[]' ]]; then
    PASSWORD=$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n') || exit 1
    USERS_JSON=$(jq -n --arg pass "$PASSWORD" '[{name: "placeholder", password: $pass}]') || exit 1
fi
BASE="$_REBUILD_STAGE/base.json"
if [[ -s "$_REBUILD_LIVE" ]]; then
    mita describe config >"$BASE" || exit 1
    jq -e 'type == "object" and (.portBindings | type == "array")' "$BASE" >/dev/null || exit 1
else
    printf '%s\n' '{"portBindings":[{"port":9443,"protocol":"TCP"}],"loggingLevel":"INFO"}' >"$BASE" || exit 1
fi
jq --argjson users "$USERS_JSON" '.users = $users' "$BASE" >"$_REBUILD_STAGE/candidate" || exit 1
[[ $# == 0 || ($# == 1 && "$1" == --no-restart) ]] || {
    echo "ERROR: unsupported rebuild arguments." >&2
    exit 1
}
_REBUILD_PROMOTED=1
mita replace config "$_REBUILD_STAGE/candidate" || exit 1
chown mita:mita "$_REBUILD_LIVE" && chmod 640 "$_REBUILD_LIVE" || exit 1
[[ "${1:-}" != --no-restart ]] || exit 0
if ! mita reload && ! mita start; then
    echo "ERROR: Mieru apply failed; restoring its previous config." >&2
    exit 1
fi
for _i in {1..10}; do
    if systemctl is-active --quiet mita && ss -tln 2>/dev/null | grep -q ':9443 '; then exit 0; fi
    sleep 1
done
echo "ERROR: Mieru is not listening on TCP 9443." >&2
exit 1
