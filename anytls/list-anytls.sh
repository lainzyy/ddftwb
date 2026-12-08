#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ddftwb - anytls/list-anytls.sh — list AnyTLS users.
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

# List active and parked accounts through the same lock as account writes.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for _manager in /etc/ddftwb/tools/singbox-users.sh "$DIR/../tools/singbox-users.sh"; do
    if [[ -f "$_manager" ]]; then
        bash "$_manager" --interactive list anytls
        exit $?
    fi
done
echo "ERROR: tools/singbox-users.sh is missing. Update the CLI tools first." >&2
exit 1
