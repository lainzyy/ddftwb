#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ddftwb - anytls/renew-anytls.sh — renew an AnyTLS user by days.
# Rule: new expiry = current expiry + days. If the account is already
# expired, new expiry = today + days.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/ddftwb/anytls ]] && DIR=/etc/ddftwb/anytls
for _t in /etc/ddftwb/theme.sh /root/ddftwb/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _l in /etc/ddftwb/lib.sh /root/ddftwb/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

# Both interactive menus and the bot use the same locked account operations.
for _manager in /etc/ddftwb/tools/singbox-users.sh "$DIR/../tools/singbox-users.sh"; do
    if [[ -f "$_manager" ]]; then
        bash "$_manager" --interactive renew anytls
        exit $?
    fi
done
echo "ERROR: tools/singbox-users.sh is missing. Update the CLI tools first." >&2
exit 1
