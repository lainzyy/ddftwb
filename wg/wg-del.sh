#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - wg/wg-del.sh — delete a WireGuard account (numbered list).
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh ../lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

# Non-interactive (panel/bot) mode: wg-del.sh USER deletes without
# prompts, pause or `exec m-wg` (v2.52).
if [[ $# -ge 1 && -n "${1:-}" ]]; then
    user="$1"
    valid_username "$user" || {
        echo "Invalid username." >&2
        exit 1
    }
    [[ -f /etc/wireguard/wg0.conf ]] || {
        echo "WireGuard is not installed!"
        exit 1
    }
    grep -q "^# $user$" /etc/wireguard/wg0.conf || {
        echo "User $user does not exist."
        exit 1
    }
    wg_remove_peers "$user" || exit 1
    rm -f "/etc/wireguard/clients/$user.conf" "/etc/wireguard/clients/$user.png"
    user_delete_record "$user" || exit 1
    rm -f "/etc/vpn/usage/$user.json" "$USERS_DIR/$user.locked"
    echo "Deleted WireGuard user $user."
    if grep -q "^# $user$" /etc/wireguard/wg0.conf; then
        echo "Verified: $user is STILL in wg0.conf — remove it manually."
        exit 1
    fi
    exit 0
fi

# Only real peer blocks: the comment directly before a [Peer] header.
# The file header's "# Copyright ..." / "# NOTE: ..." lines are not
# users (v2.47) — a section header resets the pending name, so a
# header comment can never leak into the first peer. A peer block
# with no such comment (added by hand) is listed by its public key
# instead of being invisible to Delete.
mapfile -t users < <(awk '/^# /{ name=$2; next } /^\[Interface\]/{ name=""; next } /^\[Peer\]/{ in_peer=1; peer_name=name; name=""; next } in_peer && /^PublicKey[[:space:]]*=/ { if (peer_name != "") print peer_name; else { sub(/^PublicKey[[:space:]]*=[[:space:]]*/, ""); print $0 } in_peer=0; peer_name="" }' /etc/wireguard/wg0.conf 2>/dev/null)
if [[ ${#users[@]} -eq 0 ]]; then
    echo "No WireGuard users found."
    pause
    exec m-wg
fi
i=1
for u in "${users[@]}"; do
    printf '  %s) %s\n' "$i" "$u"
    ((i++))
done
echo ""
read -rp "Number (0 to cancel): " num
[[ "$num" =~ ^[0-9]+$ ]] || {
    echo "Invalid number."
    exit 1
}
[[ "$num" == "0" ]] && exec m-wg
[[ "$num" -ge 1 && "$num" -le ${#users[@]} ]] || {
    echo "Number out of range."
    exit 1
}
user="${users[$((num - 1))]}"

read -rp "Delete WireGuard account: $user ? Type YES to confirm: " confirm
[[ "$confirm" == "YES" ]] || {
    echo "Cancelled."
    pause
    exec m-wg
}

wg_remove_peers "$user" || exit 1
if valid_username "$user"; then
    rm -f "/etc/wireguard/clients/$user.conf" "/etc/wireguard/clients/$user.png"
    user_delete_record "$user" || exit 1
    rm -f "/etc/vpn/usage/$user.json" "$USERS_DIR/$user.locked"
fi
echo ""
echo "WireGuard account '$user' deleted successfully!"
if grep -q "^# $user$" /etc/wireguard/wg0.conf; then
    echo "Verified: $user is STILL in wg0.conf — remove it manually."
else
    echo "Verified: $user is no longer in wg0.conf."
fi
pause
exec m-wg
