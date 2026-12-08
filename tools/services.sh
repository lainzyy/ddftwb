#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - tools/services.sh
#  Manage services: list every VPN / system service with its
#  real state (ONLINE / OFFLINE from systemctl is-active),
#  then restart, disable (stop + disable) or enable + start
#  any of them. Restart works even on a stopped service.
#  Disabling the web panel stops it, so that choice asks for
#  a typed confirmation first — the panel is the only way
#  back in from the browser.
# ==========================================================
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done

# Display name + systemd unit, in menu order. sing-box serves
# both AnyTLS and TUIC, so it is listed once.
NAMES=(
    "SSH (sshd)" "Xray" "HAProxy" "Nginx" "SSH TLS (stunnel4)" "Dropbear"
    "SSH WS (dropbear-ws)" "WSS (stunnel-ws)" "UDP Gateway (udpgw)" "WireGuard"
    "OpenVPN" "ZiVPN" "UDP Custom" "SlowDNS (DNSTT)"
    "DNS Router (DNS Boost)" "SlowDNS 2" "SlowDNS-Xray" "Slipstream"
    "Hysteria2" "sing-box (AnyTLS/TUIC)" "Juicity" "Mieru"
    "Hysteria1" "IKEv2" "Web Panel" "Telegram Bot"
)
UNITS=(
    "ssh" "xray" "haproxy" "nginx" "stunnel4" "dropbear"
    "dropbear-ws" "stunnel-ws" "udpgw" "wg-quick@wg0"
    "openvpn-server@server" "zivpn" "udp-custom" "slowdns"
    "dns-router" "slowdns2" "slowdns-xray" "slipstream"
    "hysteria-server" "sing-box" "juicity-server" "mita"
    "hysteria1-server" "strongswan-starter" "autovpn-webui" "autovpn-telegram"
)

# _state UNIT -> ONLINE / OFFLINE (real systemctl state)
_state() {
    if systemctl is-active --quiet "$1" 2>/dev/null; then
        printf 'ONLINE'
    else
        printf 'OFFLINE'
    fi
}

# _row NUM "Name (unit)" STATE — same ❮n❯ style as theme_item,
# printed directly so ONLINE / OFFLINE can be coloured
# (theme_item prints its label with %s, which cannot carry
# colour codes).
_row() {
    local color
    [[ "$3" == "ONLINE" ]] && color="$NEON" || color="$ROSE"
    printf '  %b❮%b%s%b❯%b  %-36s %b%s%b\n' \
        "$MAGENTA" "$GOLD" "$1" "$MAGENTA" "$NC" "$2" "$color" "$3" "$NC"
}

while true; do
    clear
    theme_banner "MANAGE SERVICES"
    echo ""
    for i in "${!UNITS[@]}"; do
        _row "$((i + 1))" "${NAMES[$i]} (${UNITS[$i]})" "$(_state "${UNITS[$i]}")"
    done
    echo ""
    theme_item "x" "Back to main menu"
    theme_footer
    read -rp "$(echo -e "${GOLD}Select service number: ${NC}")" pick
    [[ "$pick" == "x" || "$pick" == "X" ]] && exec menu
    if [[ ! "$pick" =~ ^[0-9]+$ ]] || ((pick < 1 || pick > ${#UNITS[@]})); then
        theme_err "Invalid service number!"
        sleep 1
        continue
    fi

    unit="${UNITS[$((pick - 1))]}"
    name="${NAMES[$((pick - 1))]}"

    # ---------- action menu for this service ----------
    while true; do
        clear
        theme_banner "MANAGE SERVICES"
        echo ""
        theme_kv "Service" "$name ($unit)"
        theme_kv "State" "$(_state "$unit")"
        echo ""
        theme_item "1" "Restart service"
        theme_item "2" "Disable service (stop + disable)"
        theme_item "3" "Enable + start service"
        theme_item "4" "Back to service list"
        theme_footer
        read -rp "$(echo -e "${GOLD}Select action: ${NC}")" act
        case "$act" in
            1)
                echo ""
                echo "Restarting $unit ..."
                if systemctl restart "$unit" 2>/dev/null; then
                    # v2.48: restarting the mita daemon wipes the "started"
                    # runtime state, so the proxy ends STOPPED with no
                    # :9443 listener — re-start it after every restart.
                    [[ "$unit" == "mita" ]] && mita start 2>/dev/null || true
                    theme_ok "$name restarted."
                else
                    theme_err "$name failed to restart."
                fi
                ;;
            2)
                if [[ "$unit" == "autovpn-webui" ]]; then
                    echo ""
                    theme_warn "Disabling the web panel STOPS the panel."
                    theme_warn "You will not be able to open it until it is enabled again."
                    read -rp "Type y to confirm: " confirm
                    if [[ "$confirm" != "y" && "$confirm" != "Y" ]]; then
                        echo "Cancelled."
                        sleep 1
                        continue
                    fi
                fi
                echo ""
                echo "Stopping and disabling $unit ..."
                systemctl stop "$unit" 2>/dev/null || true
                if systemctl disable "$unit" 2>/dev/null; then
                    theme_ok "$name stopped and disabled."
                else
                    theme_err "$name could not be disabled."
                fi
                ;;
            3)
                echo ""
                echo "Enabling and starting $unit ..."
                systemctl enable "$unit" 2>/dev/null || true
                if systemctl start "$unit" 2>/dev/null; then
                    theme_ok "$name enabled and started."
                else
                    theme_err "$name failed to start."
                fi
                ;;
            4) break ;;
            *)
                theme_err "Invalid option!"
                sleep 1
                continue
                ;;
        esac
        echo ""
        theme_kv "New state" "$(_state "$unit")"
        echo ""
        pause
        break
    done
done
