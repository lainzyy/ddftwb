#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - tools/torrent.sh
#  Torrent support toggle: enable or disable torrent
#  downloading through this VPN server.
#
#  The setting is persisted in /etc/vpn/torrent.conf as
#  TORRENT_ENABLED=yes/no (mode 600). Default is ENABLED
#  when the file does not exist, because torrents were
#  previously unrestricted on this server.
#
#  When DISABLED, iptables rules (all tagged with the
#  comment "autovpn-torrent-block" so they can be found and
#  removed reliably) drop:
#    - TCP and UDP traffic on the classic BitTorrent ports
#      6881-6889, in the FORWARD chain (VPN client traffic)
#      and the OUTPUT chain (traffic the server itself
#      sends out, e.g. on behalf of Xray clients).
#    - TCP packets carrying the "BitTorrent protocol"
#      handshake string, in FORWARD and OUTPUT, when the
#      iptables string module is available (skipped
#      gracefully when it is not).
#  The rules are INSERTED at the top of each chain (-I 1),
#  never appended: the FORWARD chain already holds ACCEPT
#  rules for WireGuard / IKEv2 traffic, and an appended
#  DROP rule would never be reached. Rules are added
#  check-first (iptables -C before -I) so re-running never
#  duplicates them, and saved with netfilter-persistent
#  save - the same persistence mechanism every other
#  installer in this project uses (see install/slowdns.sh).
#
#  HONEST LIMIT: this is best-effort filtering, not a
#  guarantee. Encrypted or obfuscated torrent traffic
#  (protocol encryption, VPN-inside-VPN, random ports,
#  DHT over arbitrary UDP ports) does not match the port
#  or handshake-string rules and cannot be blocked this
#  way. A client that really wants to torrent can usually
#  work around port/string filtering.
# ==========================================================
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
# pause() lives in lib.sh, which menu.sh sources - but this
# script can also run standalone, so define it if missing.
command -v pause >/dev/null 2>&1 || pause() {
    read -n 1 -s -r -p "Press any key to continue..."
    echo ""
}
# warn() lives in install/common.sh, which tools do not
# source - define it if missing so error paths never fail.
command -v warn >/dev/null 2>&1 || warn() { printf '[WARN] %s\n' "$*" >&2; }

CONF="/etc/vpn/torrent.conf"
MARKER="autovpn-torrent-block"

# ---------- current state ----------
# Default ENABLED: torrents were unrestricted before this
# feature existed, so a missing config must not change
# behaviour on its own.
TORRENT_ENABLED="yes"
if [[ -s "$CONF" ]]; then
    _saved=$(grep -oP '^TORRENT_ENABLED=\K(yes|no)' "$CONF" 2>/dev/null || true)
    [[ -n "$_saved" ]] && TORRENT_ENABLED="$_saved"
fi
if [[ "$TORRENT_ENABLED" == "yes" ]]; then
    STATE="ENABLED"
else
    STATE="DISABLED"
fi

# ---------- helpers ----------
save_rules() {
    # Rules must survive a reboot: netfilter-persistent loads
    # /etc/iptables/rules.v4 at boot. A bare `iptables-save >
    # /etc/iptables/rules.v4` writes the file but nothing loads
    # it, so install iptables-persistent first when it is missing.
    if ! command -v netfilter-persistent >/dev/null 2>&1 &&
        command -v apt-get >/dev/null 2>&1; then
        DEBIAN_FRONTEND=noninteractive apt-get install -y iptables-persistent >/dev/null 2>&1 || true
    fi
    if command -v netfilter-persistent >/dev/null 2>&1; then
        mkdir -p /etc/iptables 2>/dev/null || true
        netfilter-persistent save >/dev/null 2>&1 || warn "Could not save iptables rules (netfilter-persistent save failed)."
    else
        mkdir -p /etc/iptables 2>/dev/null || true
        iptables-save >/etc/iptables/rules.v4 2>/dev/null ||
            warn "Could not save iptables rules (iptables-save failed)."
        warn "iptables-persistent is NOT installed, so the rules in /etc/iptables/rules.v4 are NOT loaded at boot — install iptables-persistent to make them survive a reboot."
    fi
}

write_conf() {
    mkdir -p /etc/vpn
    {
        echo "# 2026//ddftwb"
        echo "# AutoVPN-Pro torrent support: yes = torrents allowed, no = blocked."
        echo "TORRENT_ENABLED=$1"
    } >"$CONF"
    chmod 600 "$CONF" 2>/dev/null || true
}

# Does this kernel's iptables accept the string match?
# iptables -C returns 1 when the module loads but the rule
# is absent, and 2 when the match module cannot be loaded.
has_string_match() {
    iptables -C OUTPUT -p tcp -m string --algo bm --string "BitTorrent protocol" -j DROP >/dev/null 2>&1
    local rc=$?
    [[ $rc -eq 0 || $rc -eq 1 ]]
}

# Add one block rule, check-first so re-running never duplicates
# it. The rule is passed as separate argv words (never as one
# string that gets word-split): quotes inside an unquoted $spec
# expansion are literal characters, not syntax, so the old
# string-based form stored the comment WITH its double quotes
# (and the "BitTorrent protocol" string WITH its quotes, so it
# never matched a real handshake).
_add_block_rule() {
    local chain="$1"
    shift
    if ! iptables -C "$chain" "$@" >/dev/null 2>&1; then
        # Insert at the TOP (-I 1): FORWARD already has ACCEPT
        # rules for wg0 / IPsec, and an appended DROP would sit
        # below them and never fire.
        iptables -I "$chain" 1 "$@" 2>/dev/null ||
            warn "Could not add iptables rule: $chain $*"
    fi
}

add_block_rules() {
    local proto
    for proto in tcp udp; do
        _add_block_rule FORWARD -p "$proto" --dport 6881:6889 -m comment --comment "$MARKER" -j DROP
        _add_block_rule OUTPUT -p "$proto" --dport 6881:6889 -m comment --comment "$MARKER" -j DROP
    done
    if has_string_match; then
        _add_block_rule FORWARD -p tcp -m string --algo bm --string "BitTorrent protocol" -m comment --comment "$MARKER" -j DROP
        _add_block_rule OUTPUT -p tcp -m string --algo bm --string "BitTorrent protocol" -m comment --comment "$MARKER" -j DROP
    fi
}

# Remove every rule carrying the marker comment, from both
# chains. v2.48: deletes by rule NUMBER (descending, so earlier
# numbers stay valid) instead of `eval` on the spec text — the
# spec contains a quoted comment with spaces, so word-splitting
# it into argv would break the comment match.
remove_block_rules() {
    local chain nums n
    for chain in FORWARD OUTPUT; do
        nums=$(iptables -L "$chain" --line-numbers -n 2>/dev/null | grep -F -- "$MARKER" | awk '{print $1}' | sort -rn || true)
        for n in $nums; do
            iptables -D "$chain" "$n" 2>/dev/null || true
        done
    done
}

count_block_rules() {
    local n=0
    n=$((n + $(iptables -S FORWARD 2>/dev/null | grep -cF -- "$MARKER" || true)))
    n=$((n + $(iptables -S OUTPUT 2>/dev/null | grep -cF -- "$MARKER" || true)))
    printf '%s' "$n"
}

# ---------- menu ----------
clear
theme_banner "TORRENT SUPPORT"
echo ""
echo "Current state : $STATE"
echo "Config file   : $CONF"
echo "Block rules   : $(count_block_rules) active iptables rule(s) with the '$MARKER' marker"
echo ""
echo "  1) Enable torrent support  (allow torrent traffic)"
echo "  2) Disable torrent support (block torrent traffic)"
echo "  x) Back to main menu"
echo ""
read -rp "Select option: " opt

case $opt in
    1)
        remove_block_rules
        write_conf "yes"
        save_rules
        echo ""
        theme_ok "Torrent support is now ENABLED."
        echo "  All '$MARKER' iptables rules were removed."
        echo "  Active block rules: $(count_block_rules)"
        echo "  Setting saved in $CONF (TORRENT_ENABLED=yes)."
        ;;
    2)
        if ! has_string_match; then
            echo ""
            warn "The iptables string module is not available on this server,"
            warn "so the BitTorrent handshake rule is skipped - only the"
            warn "classic ports 6881-6889 (TCP + UDP) are blocked."
        fi
        add_block_rules
        write_conf "no"
        save_rules
        echo ""
        theme_ok "Torrent support is now DISABLED."
        echo "  Block rules added (FORWARD + OUTPUT):"
        echo "    - TCP 6881-6889 DROP (classic BitTorrent ports)"
        echo "    - UDP 6881-6889 DROP (classic BitTorrent / DHT ports)"
        if has_string_match; then
            echo "    - TCP handshake string \"BitTorrent protocol\" DROP"
        fi
        echo "  Active block rules: $(count_block_rules)"
        echo "  Setting saved in $CONF (TORRENT_ENABLED=no)."
        echo "  Rules saved with netfilter-persistent (survive reboot)."
        echo ""
        echo "  NOTE: this is best-effort filtering, not a guarantee."
        echo "  Encrypted or obfuscated torrent traffic (protocol"
        echo "  encryption, random ports, DHT over arbitrary UDP"
        echo "  ports) does not match these rules and cannot be"
        echo "  fully blocked by port/string filtering."
        ;;
    x)
        exec menu
        ;;
    *)
        # Invalid input (including EOF on a closed stdin): say so
        # and go back to the main menu. Never re-exec this script
        # here - on EOF that would loop forever.
        theme_err "Invalid option!"
        sleep 1
        exec menu
        ;;
esac

echo ""
pause
exec menu
