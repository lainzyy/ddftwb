#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - tools/dns-change.sh
#  Change the server DNS resolver.
#
#  The choice is saved in /etc/vpn/dns.conf and applied to:
#    * the server itself — /etc/resolv.conf, or the
#      systemd-resolved uplink DNS when resolv.conf is a
#      systemd stub symlink (the default on Ubuntu 24.04 /
#      Oracle Cloud), via a persistent resolved.conf drop-in;
#    * WireGuard — the DNS line in every saved peer config
#      (/etc/wireguard/clients/*.conf) and in wg0.conf if it
#      carries one, so clients use the new resolver;
#    * OpenVPN — the push "dhcp-option DNS ..." lines in
#      /etc/openvpn/server/server.conf;
#    * Xray — Xray has no dns section in its config, so it
#      uses the system resolver; the server DNS change covers
#      its outbound lookups. If a dns section is ever added
#      to /etc/xray/config.json, its servers are updated too.
#
#  Ad-blocking presets (AdGuard) block ads, trackers and
#  malware for everyone connected to the server, because the
#  new DNS is pushed to the VPN clients as well.
#
#  Connected clients must reconnect (WireGuard: re-import the
#  updated config; OpenVPN: reconnect) to pick up the new DNS.
#
#  Idempotent: running it again with the same choice rewrites
#  the same values and restarts nothing that did not change.
#  No live connectivity check is done — only strict IPv4
#  format validation — so the script never hangs on a dead
#  resolver. If a chosen server turns out unreachable, run
#  this tool again and pick another one.
# ==========================================================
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

DNS_CONF="/etc/vpn/dns.conf"
WG_CONF="/etc/wireguard/wg0.conf"
WG_CLIENTS_DIR="/etc/wireguard/clients"
OVPN_CONF="/etc/openvpn/server/server.conf"
XRAY_CONF="/etc/xray/config.json"
RESOLVED_DROPIN_DIR="/etc/systemd/resolved.conf.d"
RESOLVED_DROPIN="$RESOLVED_DROPIN_DIR/99-autovpn-dns.conf"

# Strict IPv4: four octets, each 0-255. Rejects anything else
# (hostnames, IPv6, trailing text, out-of-range octets).
IPV4_RE='^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])$'
valid_ipv4() {
    [[ "$1" =~ $IPV4_RE ]] && [[ "$1" != "0.0.0.0" ]]
}

# ---------- current choice ----------
current_dns="System default"
current_adblock="no"
if [[ -s "$DNS_CONF" ]]; then
    # shellcheck disable=SC1090
    source "$DNS_CONF" 2>/dev/null || true
    [[ -n "${DNS_PRIMARY:-}" ]] && current_dns="$DNS_NAME ($DNS_PRIMARY${DNS_SECONDARY:+, $DNS_SECONDARY})"
    current_adblock="${DNS_ADBLOCK:-no}"
else
    # No saved choice yet: show what the server uses now.
    if command -v resolvectl >/dev/null 2>&1; then
        _now=$(resolvectl dns 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | tr '\n' ' ' | sed 's/ *$//')
        [[ -n "$_now" ]] && current_dns="System default ($_now)"
    fi
    if [[ "$current_dns" == "System default" ]]; then
        _now=$(grep -E '^nameserver' /etc/resolv.conf 2>/dev/null | awk '{print $2}' | tr '\n' ' ' | sed 's/ *$//')
        [[ -n "$_now" ]] && current_dns="System default ($_now)"
    fi
fi

clear
theme_banner "CHANGE SERVER DNS"
echo ""
theme_kv "Current DNS" "$current_dns"
theme_kv "Ad-blocking" "$([ "$current_adblock" == "yes" ] && echo "ON" || echo "OFF")"
echo ""
echo "Pick the DNS resolver for the server and all VPN clients."
echo "Ad-blocking choices block ads, trackers and malware for"
echo "everyone connected to this server."
echo ""
theme_item "1" "AdGuard DNS - Ad Blocking        (94.140.14.14, 94.140.15.15)"
theme_item "2" "AdGuard DNS - Family Protection  (94.140.14.15, 94.140.15.16)"
theme_item "3" "Cloudflare                       (1.1.1.1, 1.0.0.1)"
theme_item "4" "Google                           (8.8.8.8, 8.8.4.4)"
theme_item "5" "Quad9                            (9.9.9.9, 149.112.112.112)"
theme_item "6" "Custom DNS (type your own)"
theme_item "x" "Back to main menu"
theme_footer
echo ""
read -rp "Select option: " opt || exit 1

DNS_PRIMARY=""
DNS_SECONDARY=""
DNS_NAME=""
DNS_ADBLOCK="no"

case "$opt" in
    1)
        DNS_PRIMARY="94.140.14.14"
        DNS_SECONDARY="94.140.15.15"
        DNS_NAME="AdGuard DNS - Ad Blocking"
        DNS_ADBLOCK="yes"
        ;;
    2)
        DNS_PRIMARY="94.140.14.15"
        DNS_SECONDARY="94.140.15.16"
        DNS_NAME="AdGuard DNS - Family Protection"
        DNS_ADBLOCK="yes"
        ;;
    3)
        DNS_PRIMARY="1.1.1.1"
        DNS_SECONDARY="1.0.0.1"
        DNS_NAME="Cloudflare"
        DNS_ADBLOCK="no"
        ;;
    4)
        DNS_PRIMARY="8.8.8.8"
        DNS_SECONDARY="8.8.4.4"
        DNS_NAME="Google"
        DNS_ADBLOCK="no"
        ;;
    5)
        DNS_PRIMARY="9.9.9.9"
        DNS_SECONDARY="149.112.112.112"
        DNS_NAME="Quad9"
        DNS_ADBLOCK="no"
        ;;
    6)
        echo ""
        read -rp "Primary DNS IPv4 address: " DNS_PRIMARY || exit 1
        DNS_PRIMARY=$(printf '%s' "$DNS_PRIMARY" | tr -d '[:space:]')
        if ! valid_ipv4 "$DNS_PRIMARY"; then
            theme_err "Invalid IPv4 address: '$DNS_PRIMARY'. DNS not changed."
            pause
            exec menu
        fi
        read -rp "Secondary DNS IPv4 address (Enter to skip): " DNS_SECONDARY || exit 1
        DNS_SECONDARY=$(printf '%s' "$DNS_SECONDARY" | tr -d '[:space:]')
        if [[ -n "$DNS_SECONDARY" ]] && ! valid_ipv4 "$DNS_SECONDARY"; then
            theme_err "Invalid IPv4 address: '$DNS_SECONDARY'. DNS not changed."
            pause
            exec menu
        fi
        DNS_NAME="Custom ($DNS_PRIMARY${DNS_SECONDARY:+, $DNS_SECONDARY})"
        DNS_ADBLOCK="no"
        ;;
    x | X)
        exec menu
        ;;
    *)
        theme_err "Invalid option!"
        sleep 1
        exec menu
        ;;
esac

# ---------- persist the choice ----------
mkdir -p /etc/vpn
[[ -s "$DNS_CONF" ]] && cp -f "$DNS_CONF" "$DNS_CONF.bak" 2>/dev/null || true
cat >"$DNS_CONF" <<EOF
# 2026//ddftwb
# AutoVPN-Pro server DNS choice (set by tools/dns-change.sh).
DNS_PRIMARY="$DNS_PRIMARY"
DNS_SECONDARY="$DNS_SECONDARY"
DNS_NAME="$DNS_NAME"
DNS_ADBLOCK="$DNS_ADBLOCK"
EOF
chmod 600 "$DNS_CONF"

# ---------- server's own DNS ----------
# /etc/resolv.conf on Ubuntu 24.04 / Oracle Cloud is a symlink
# to the systemd-resolved stub (nameserver 127.0.0.53). Editing
# the stub file does nothing — the uplink servers must be set
# in systemd-resolved. A resolved.conf drop-in survives reboot,
# unlike a runtime-only `resolvectl dns` setting.
server_dns_changed=0
if systemctl is-active --quiet systemd-resolved 2>/dev/null &&
    [[ -L /etc/resolv.conf ]] &&
    readlink /etc/resolv.conf 2>/dev/null | grep -q 'systemd/resolve'; then
    mkdir -p "$RESOLVED_DROPIN_DIR"
    _new_dropin="[Resolve]
DNS=$DNS_PRIMARY${DNS_SECONDARY:+ $DNS_SECONDARY}"
    if [[ ! -f "$RESOLVED_DROPIN" ]] || [[ "$(cat "$RESOLVED_DROPIN" 2>/dev/null)" != "$_new_dropin" ]]; then
        printf '%s\n' "$_new_dropin" >"$RESOLVED_DROPIN"
        systemctl restart systemd-resolved 2>/dev/null || true
        server_dns_changed=1
    fi
else
    # No systemd-resolved (or a plain static resolv.conf): write
    # the nameservers directly. If resolv.conf is a symlink to
    # anything else, replace the link with a static file so the
    # servers actually take effect.
    _new_resolv="nameserver $DNS_PRIMARY"
    [[ -n "$DNS_SECONDARY" ]] && _new_resolv="$_new_resolv
nameserver $DNS_SECONDARY"
    if [[ ! -f /etc/resolv.conf ]] || [[ "$(cat /etc/resolv.conf 2>/dev/null)" != "$_new_resolv" ]]; then
        [[ -L /etc/resolv.conf ]] && rm -f /etc/resolv.conf
        printf '%s\n' "$_new_resolv" >/etc/resolv.conf
        chmod 644 /etc/resolv.conf
        server_dns_changed=1
    fi
fi

# ---------- WireGuard: peer configs + wg0.conf ----------
# The server config (wg0.conf) has no DNS line — DNS lives in
# each saved peer config (/etc/wireguard/clients/*.conf), which
# is what users import. Update those, and wg0.conf too if it
# ever carries a DNS line.
wg_changed=0
if [[ -d "$WG_CLIENTS_DIR" ]]; then
    for _f in "$WG_CLIENTS_DIR"/*.conf; do
        [[ -f "$_f" ]] || continue
        if grep -q '^DNS[[:space:]]*=' "$_f"; then
            _new_dns="DNS = $DNS_PRIMARY${DNS_SECONDARY:+, $DNS_SECONDARY}"
            if ! grep -qxF "$_new_dns" "$_f"; then
                sed -i "s|^DNS[[:space:]]*=.*|$_new_dns|" "$_f"
                wg_changed=1
            fi
        fi
    done
fi
if [[ -f "$WG_CONF" ]] && grep -q '^DNS[[:space:]]*=' "$WG_CONF"; then
    _new_dns="DNS = $DNS_PRIMARY${DNS_SECONDARY:+, $DNS_SECONDARY}"
    if ! grep -qxF "$_new_dns" "$WG_CONF"; then
        sed -i "s|^DNS[[:space:]]*=.*|$_new_dns|" "$WG_CONF"
        wg_changed=1
    fi
fi
# Peer configs are files users download — no service restart
# needed for them. Restart wg-quick only if wg0.conf itself
# changed (it normally has no DNS line, so this rarely runs).
if [[ "$wg_changed" == "1" ]] && [[ -f "$WG_CONF" ]] &&
    grep -q '^DNS[[:space:]]*=' "$WG_CONF" &&
    systemctl is-active --quiet wg-quick@wg0 2>/dev/null; then
    systemctl restart wg-quick@wg0 2>/dev/null || true
fi

# ---------- OpenVPN: pushed DNS ----------
ovpn_changed=0
if [[ -f "$OVPN_CONF" ]]; then
    _new_push="push \"dhcp-option DNS $DNS_PRIMARY\""
    [[ -n "$DNS_SECONDARY" ]] && _new_push="$_new_push
push \"dhcp-option DNS $DNS_SECONDARY\""
    _old_push=$(grep '^push "dhcp-option DNS ' "$OVPN_CONF" 2>/dev/null || true)
    if [[ "$_old_push" != "$_new_push" ]]; then
        # Drop the old pushed DNS lines, then add the new ones
        # right after the redirect-gateway push (same place the
        # installer puts them). The rewrite goes through a temp
        # file, so restore the original permissions afterwards —
        # a plain awk redirect would reset them to the umask.
        _ovpn_mode=$(stat -c %a "$OVPN_CONF" 2>/dev/null || echo 600)
        awk -v p="$DNS_PRIMARY" -v s="$DNS_SECONDARY" '
            /^push "dhcp-option DNS / { next }
            { print }
            /^push "redirect-gateway/ {
                print "push \"dhcp-option DNS " p "\""
                if (s != "") print "push \"dhcp-option DNS " s "\""
                inserted = 1
            }
            END {
                if (!inserted) {
                    print "push \"dhcp-option DNS " p "\""
                    if (s != "") print "push \"dhcp-option DNS " s "\""
                }
            }' "$OVPN_CONF" >"$OVPN_CONF.tmp" && mv "$OVPN_CONF.tmp" "$OVPN_CONF"
        chmod "$_ovpn_mode" "$OVPN_CONF" 2>/dev/null || true
        ovpn_changed=1
    fi
fi
if [[ "$ovpn_changed" == "1" ]] &&
    systemctl is-active --quiet openvpn-server@server 2>/dev/null; then
    systemctl restart openvpn-server@server 2>/dev/null || true
fi

# ---------- Xray: only if it has an explicit dns section ----------
# Xray normally has no dns section and uses the system resolver,
# which was already changed above. Only touch the config if a
# top-level "dns": key exists — a bare '"dns"' match fires on the
# word anywhere (e.g. inside a string value) and Python would
# then ADD a dns section to a config that never had one.
xray_changed=0
if [[ -f "$XRAY_CONF" ]] && grep -qE '^[[:space:]]*"dns"[[:space:]]*:' "$XRAY_CONF"; then
    if command -v python3 >/dev/null 2>&1; then
        DNS_PRIMARY="$DNS_PRIMARY" DNS_SECONDARY="$DNS_SECONDARY" \
            python3 - "$XRAY_CONF" <<'PYEOF' 2>/dev/null && xray_changed=1
import json, os, sys
path = sys.argv[1]
with open(path) as f:
    cfg = json.load(f)
# The grep above can still match a nested "dns" key (e.g. inside
# an outbound); only update a real top-level dns section.
if "dns" not in cfg:
    sys.exit(2)
servers = [os.environ["DNS_PRIMARY"]]
if os.environ.get("DNS_SECONDARY"):
    servers.append(os.environ["DNS_SECONDARY"])
cfg["dns"]["servers"] = servers
with open(path, "w") as f:
    json.dump(cfg, f, indent=2)
    f.write("\n")
PYEOF
    else
        theme_warn "Xray has a dns section but python3 is missing — Xray DNS not updated."
    fi
fi
if [[ "$xray_changed" == "1" ]] &&
    systemctl is-active --quiet xray 2>/dev/null; then
    systemctl restart xray 2>/dev/null || true
fi

# ---------- summary ----------
echo ""
theme_ok "Server DNS changed to: $DNS_NAME"
theme_kv "Primary DNS" "$DNS_PRIMARY"
theme_kv "Secondary DNS" "${DNS_SECONDARY:-none}"
theme_kv "Ad-blocking" "$([ "$DNS_ADBLOCK" == "yes" ] && echo "ON — ads, trackers and malware are blocked" || echo "OFF")"
theme_kv "Saved in" "$DNS_CONF"
[[ "$server_dns_changed" == "1" ]] && theme_info "Server resolver updated."
[[ "$wg_changed" == "1" ]] && theme_info "WireGuard peer configs updated."
[[ "$ovpn_changed" == "1" ]] && theme_info "OpenVPN pushed DNS updated (service restarted)."
[[ "$xray_changed" == "1" ]] && theme_info "Xray dns section updated (service restarted)."
echo ""
echo "Connected clients must reconnect to pick up the new DNS:"
echo "  WireGuard: re-import the updated config from the panel"
echo "             or menu, then reconnect."
echo "  OpenVPN:   reconnect — the new DNS is pushed on connect."
echo ""
echo "To change back, run this tool again and pick another DNS."
echo ""
pause
exec menu
