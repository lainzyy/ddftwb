#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - wg/wg-add.sh — add a WireGuard account.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh ../theme.sh; do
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

[[ -f /etc/wireguard/wg0.conf ]] || {
    echo "WireGuard is not installed!"
    exit 1
}

# Non-interactive (panel/bot) mode: wg-add.sh USER [DAYS GB CONN].
# No prompts, no pause and no `exec m-wg` in this mode (v2.52).
# DAYS 0 = unlimited expiry (record only — the WireGuard config
# itself has no expiry; expire-accounts.sh removes the peer).
NONINTERACTIVE=0
days=0
gb=0
conn=0
if [[ $# -ge 1 && -n "${1:-}" ]]; then
    NONINTERACTIVE=1
    user="$1"
    days="${2:-0}"
    gb="${3:-0}"
    conn="${4:-0}"
    [[ "$days" =~ ^[0-9]+$ ]] || {
        echo "Invalid expiry days."
        exit 1
    }
    [[ "$gb" =~ ^[0-9]+$ ]] || {
        echo "Invalid data limit."
        exit 1
    }
    [[ "$conn" =~ ^[0-9]+$ ]] || {
        echo "Invalid connection limit."
        exit 1
    }
fi

if [[ "$NONINTERACTIVE" == "1" ]]; then
    valid_username "$user" || {
        echo "Invalid username!"
        exit 1
    }
    grep -q "^# $user$" /etc/wireguard/wg0.conf && {
        echo "User already exists!"
        exit 1
    }
else
    read -rp "Enter username: " user
    valid_username "$user" || {
        echo "Invalid username!"
        exit 1
    }
    grep -q "^# $user$" /etc/wireguard/wg0.conf && {
        echo "User already exists!"
        exit 1
    }
fi

priv_key=$(wg genkey)
pub_key=$(printf '%s' "$priv_key" | wg pubkey)
psk=$(wg genpsk)

last_ip=$(grep "^AllowedIPs = 10\.66\.66\." /etc/wireguard/wg0.conf |
    tail -n1 | awk '{print $3}' | cut -d'.' -f4 | cut -d'/' -f1)
[[ -z "$last_ip" ]] && last_ip=1
next_ip=$((last_ip + 1))
((next_ip > 254)) && {
    echo "IP pool exhausted!"
    exit 1
}
client_ip="10.66.66.${next_ip}/32"

mkdir -p /etc/wireguard/clients || {
    echo "Could not create /etc/wireguard/clients."
    exit 1
}
client_config="/etc/wireguard/clients/$user.conf"

server_ip=$(get_public_ip)
[[ -z "$server_ip" || "$server_ip" == "N/A" ]] && {
    echo "Failed to get server IP!"
    exit 1
}
server_port=$(grep ListenPort /etc/wireguard/wg0.conf | awk '{print $3}')
server_pubkey=$(wg show wg0 public-key 2>/dev/null)
# v2.48: an empty server key (WireGuard down) used to write a broken
# client file anyway. Abort before appending anything.
[[ -n "$server_pubkey" ]] || {
    echo "WireGuard is down (no server public key) — aborting, no peer added."
    exit 1
}

# Client DNS comes from the server-wide choice in /etc/vpn/dns.conf
# (set by Tools > Change Server DNS), falling back to Cloudflare
# when no choice has been saved yet.
CLIENT_DNS="1.1.1.1"
if [[ -f /etc/vpn/dns.conf ]]; then
    # shellcheck disable=SC1091
    source /etc/vpn/dns.conf 2>/dev/null || true
    [[ -n "${DNS_PRIMARY:-}" ]] && CLIENT_DNS="$DNS_PRIMARY"
fi

# The client file is written BEFORE the peer is appended: a peer that
# cannot hand out its own config must never reach wg0.conf.
client_tmp="$client_config.tmp.$$"
if ! cat >"$client_tmp" <<EOF
[Interface]
PrivateKey = $priv_key
Address = $client_ip
DNS = $CLIENT_DNS

[Peer]
PublicKey = $server_pubkey
PresharedKey = $psk
Endpoint = $server_ip:$server_port
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
EOF
then
    echo "Failed to write the client configuration — no peer was added."
    rm -f "$client_tmp"
    exit 1
fi
chmod 600 "$client_tmp" || {
    rm -f "$client_tmp"
    echo "Could not protect the client configuration — no peer was added."
    exit 1
}

# Undo everything this run changed. The block is matched from its
# "# <user>" comment down to that peer's AllowedIPs line, so cleanup
# never depends on a fixed number of lines (the old "+4d" did).
rollback_peer() {
    sed -i "/^# $user\$/,/^AllowedIPs = 10\.66\.66\.[0-9][0-9]*\/32\$/d" /etc/wireguard/wg0.conf 2>/dev/null || true
    rm -f "$client_tmp" "$client_config" "/etc/wireguard/clients/${user}.png"
    systemctl restart wg-quick@wg0 >/dev/null 2>&1 || true
}

if ! printf '\n# %s\n[Peer]\nPublicKey = %s\nPresharedKey = %s\nAllowedIPs = %s\n' \
    "$user" "$pub_key" "$psk" "$client_ip" >>/etc/wireguard/wg0.conf; then
    echo "Failed to append the peer to /etc/wireguard/wg0.conf."
    rm -f "$client_tmp"
    exit 1
fi

wg-quick strip wg0 >/dev/null 2>&1 || {
    echo "Invalid WireGuard configuration — the peer was not added."
    rollback_peer
    exit 1
}
_restart_rc=0
systemctl restart wg-quick@wg0 || _restart_rc=$?
sleep 2
if ((_restart_rc != 0)) || ! systemctl is-active --quiet wg-quick@wg0; then
    echo "WireGuard failed to restart — removing the appended peer."
    rollback_peer
    exit 1
fi
# Verify the peer actually loaded into the running interface.
# (With SaveConfig = true in wg0.conf, the restart used to wipe
# peers added to the file — the script printed "success" while
# the peer was gone. This check catches that immediately.)
if ! wg show wg0 2>/dev/null | grep -q "$pub_key"; then
    echo "WireGuard peer did not load — removing the appended peer."
    rollback_peer
    exit 1
fi
if ! mv -f "$client_tmp" "$client_config"; then
    echo "Could not install the client configuration — removing the appended peer."
    rollback_peer
    exit 1
fi

qrencode -o "/etc/wireguard/clients/${user}.png" <"$client_config" 2>/dev/null || true

if [[ "$days" == "0" ]]; then
    EXP="unlimited"
else
    EXP=$(date -d "$days days" +%Y-%m-%d)
fi

# Save the record (shared with the web UI and Telegram bot). A
# failed record must roll the peer back: without this the peer
# stays live with no record, invisible to list/renew/expire.
if ! user_record "$user" "wireguard" "" "$EXP" "$gb" "$conn"; then
    echo "Failed to save the user record — removing the appended peer."
    rollback_peer
    exit 1
fi

echo ""
echo "WireGuard account '$user' created successfully!"
echo "Config:"
cat "$client_config"
echo ""
echo "QR Code (scan with the WireGuard app):"
qrencode -t ansiutf8 <"$client_config" 2>/dev/null || true
if [[ "$NONINTERACTIVE" == "1" ]]; then
    exit 0
fi
pause
exec m-wg
