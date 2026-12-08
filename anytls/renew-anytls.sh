#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - anytls/renew-anytls.sh — renew an AnyTLS user by days.
# Rule: new expiry = current expiry + days. If the account is already
# expired, new expiry = today + days.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/anytls ]] && DIR=/etc/autoscriptvpn/anytls
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

# Both interactive menus and the bot use the same locked account operations.
for _manager in /etc/autoscriptvpn/tools/singbox-users.sh "$DIR/../tools/singbox-users.sh"; do
    if [[ -f "$_manager" ]]; then
        bash "$_manager" --interactive renew anytls
        exit $?
    fi
done
echo "ERROR: tools/singbox-users.sh is missing. Update the CLI tools first." >&2
exit 1
