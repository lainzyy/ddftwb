#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# Restore direct UDP exceptions after ZiVPN or UDP Custom changes NAT.
set -u
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done

_udp_delete_all() {
    while iptables -w 5 -t nat -C PREROUTING "$@" 2>/dev/null; do
        iptables -w 5 -t nat -D PREROUTING "$@" || return 1
    done
}

apply_udp_rules() {
    local zivpn="$1" dns="$2" port
    # Remove the legacy broad rule, including duplicates from old installs.
    _udp_delete_all -p udp --dport 6000:19999 -j REDIRECT --to-ports 5667 || return 1
    _udp_delete_all -p udp --dport 6000:19999 -m multiport ! --dports 8443,9443,16491:16493 -j REDIRECT --to-ports 5667 || return 1
    if ((zivpn)); then
        # Exclusions remain safe even when this rule is later moved to the top.
        iptables -w 5 -t nat -I PREROUTING 1 -p udp --dport 6000:19999 \
            -m multiport ! --dports 8443,9443,16491:16493 -j REDIRECT --to-ports 5667 || return 1
    fi
    for port in 443 500 1194 2005 4500 5300 5667 7300 8443 9443 16491 16492 16493 36712 51820; do
        _udp_delete_all -p udp --dport "$port" -j ACCEPT || return 1
        iptables -w 5 -t nat -I PREROUTING 1 -p udp --dport "$port" -j ACCEPT || return 1
    done
    if ((dns)); then
        _udp_delete_all -p udp --dport 53 -j REDIRECT --to-ports 5300 || return 1
        iptables -w 5 -t nat -I PREROUTING 1 -p udp --dport 53 -j REDIRECT --to-ports 5300 || return 1
    fi
}

main() {
    [[ $EUID -eq 0 ]] || {
        echo "Run as root." >&2
        return 1
    }
    local zivpn=0 dns=0 i
    [[ -f /etc/zivpn/config.json || "${1:-}" == --zivpn ]] && zivpn=1
    [[ -f /etc/vpn/slowdns.conf || -f /etc/vpn/dnsboost.conf ]] && dns=1
    if [[ "${1:-}" == --custom-start ]]; then
        for ((i = 0; i < 30; i++)); do
            ss -uln 2>/dev/null | grep -q ':36712 ' && break
            sleep 1
        done
        ((i < 30)) || {
            echo "UDP Custom did not open port 36712." >&2
            return 1
        }
    fi
    mkdir -p /run/lock
    exec 9>/run/lock/autovpn-udp-gate.lock
    flock -w 15 9 || {
        echo "Another UDP gate update is running." >&2
        return 1
    }
    apply_udp_rules "$zivpn" "$dns" || return 1
    if command -v netfilter-persistent >/dev/null 2>&1; then
        netfilter-persistent save >/dev/null 2>&1 || return 1
    fi
}
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
