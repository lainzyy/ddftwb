#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - tools/services.sh
#  Manage services: list every VPN / system service with its
#  real state (ONLINE / OFFLINE from systemctl is-active),
#  then restart, disable (stop + disable), enable + start,
#  or REINSTALL any of them (re-runs the install module
#  non-interactively, users/config/keys kept), or restart
#  ALL services at once. Restart works even on a stopped
#  service. Disabling the web panel stops it, so that choice
#  asks for a typed confirmation first — the panel is the only
#  way back in from the browser.
# ==========================================================
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done

# Display name + systemd unit, in menu order. sing-box serves
# both AnyTLS and TUIC, so it is listed once.
NAMES=(
    "SSH (sshd)" "Xray" "HAProxy" "Nginx" "SSH TLS (stunnel4)" "Dropbear"
    "SSH WS (dropbear-ws)" "WSS (stunnel-ws)" "UDP Gateway (udpgw)" "WireGuard"
    "OpenVPN" "ZiVPN" "UDP Custom" "SlowDNS (DNSTT)"
    "DNS Router (DNS Boost)" "SlowDNS 2" "Slipstream"
    "Hysteria2" "sing-box (AnyTLS/TUIC)" "Juicity" "Mieru"
    "IKEv2" "Web Panel" "Telegram Bot"
)
UNITS=(
    "ssh" "xray" "haproxy" "nginx" "stunnel4" "dropbear"
    "dropbear-ws" "stunnel-ws" "udpgw" "wg-quick@wg0"
    "openvpn-server@server" "zivpn" "udp-custom" "slowdns"
    "dns-router" "slowdns2" "slipstream"
    "hysteria-server" "sing-box" "juicity-server" "mita"
    "strongswan-starter" "autovpn-webui" "autovpn-telegram"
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

# _restart_all — restart every service that is currently
# ONLINE, then print a summary table. OFFLINE services are
# left alone: restarting one would resurrect a service the
# admin deliberately disabled. Asks for a typed confirmation
# first — every connection drops briefly. A failed restart
# never stops the loop; the summary shows which services
# came back ONLINE and which did not.
_restart_all() {
    clear
    theme_banner "RESTART ALL SERVICES"
    echo ""
    theme_warn "This restarts every service that is currently ONLINE."
    theme_warn "All connections will drop briefly."
    theme_warn "Services that are OFFLINE are left alone."
    echo ""
    read -rp "Type y to confirm: " confirm
    if [[ "$confirm" != "y" && "$confirm" != "Y" ]]; then
        echo "Cancelled."
        sleep 1
        return 0
    fi
    echo ""
    local i unit name restarted=0 skipped=0 failed=0
    local -a _results=()
    for i in "${!UNITS[@]}"; do
        unit="${UNITS[$i]}"
        name="${NAMES[$i]}"
        if systemctl is-active --quiet "$unit" 2>/dev/null; then
            printf '  Restarting %-36s ... ' "$name"
            systemctl restart "$unit" 2>/dev/null || true
            # v2.48: restarting the mita daemon wipes the "started"
            # runtime state, so the proxy ends STOPPED with no
            # :9443 listener — re-start it after every restart.
            [[ "$unit" == "mita" ]] && mita start 2>/dev/null || true
            if systemctl is-active --quiet "$unit" 2>/dev/null; then
                printf '%bONLINE%b\n' "$NEON" "$NC"
                _results+=("$name|ONLINE")
                restarted=$((restarted + 1))
            else
                printf '%bOFFLINE%b\n' "$ROSE" "$NC"
                _results+=("$name|OFFLINE")
                failed=$((failed + 1))
            fi
        else
            _results+=("$name|SKIPPED")
            skipped=$((skipped + 1))
        fi
    done
    echo ""
    theme_banner "RESTART ALL — SUMMARY"
    echo ""
    local entry st color
    for entry in "${_results[@]}"; do
        name="${entry%%|*}"
        st="${entry##*|}"
        case "$st" in
            ONLINE) color="$NEON" ;;
            OFFLINE) color="$ROSE" ;;
            *) color="$GOLD" ;;
        esac
        printf '  %-36s %b%s%b\n' "$name" "$color" "$st" "$NC"
    done
    echo ""
    theme_kv "Restarted" "$restarted online"
    theme_kv "Still OFFLINE" "$failed"
    theme_kv "Skipped (were OFFLINE)" "$skipped"
    echo ""
    pause
}

while true; do
    clear
    theme_banner "MANAGE SERVICES"
    echo ""
    for i in "${!UNITS[@]}"; do
        _row "$((i + 1))" "${NAMES[$i]} (${UNITS[$i]})" "$(_state "${UNITS[$i]}")"
    done
    echo ""
    theme_item "a" "Restart all services"
    theme_item "x" "Back to main menu"
    theme_footer
    read -rp "$(echo -e "${GOLD}Select service number (or 'a' for all): ${NC}")" pick
    [[ "$pick" == "x" || "$pick" == "X" ]] && exec menu
    if [[ "$pick" == "a" || "$pick" == "A" ]]; then
        _restart_all
        continue
    fi
    if [[ ! "$pick" =~ ^[0-9]+$ ]] || (( pick < 1 || pick > ${#UNITS[@]} )); then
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
        theme_item "4" "Reinstall service (re-run installer, keeps users/config)"
        theme_item "5" "Back to service list"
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
        4)
            # Reinstall: re-run the install module for this unit
            # non-interactively (users/config/keys kept). The work
            # lives in tools/reinstall-service.sh so the panel and
            # the bot can reuse it later; it asks for the typed
            # confirmation itself and reports the result.
            _helper=""
            for _h in "$(dirname "$0")/reinstall-service.sh" /etc/autoscriptvpn/tools/reinstall-service.sh /root/AutoVPN-Pro/tools/reinstall-service.sh ./tools/reinstall-service.sh; do
                [[ -f "$_h" ]] && { _helper="$_h"; break; }
            done
            if [[ -z "$_helper" ]]; then
                theme_err "Reinstall helper (tools/reinstall-service.sh) not found — run Tools > Update first."
                echo ""
                pause
                break
            fi
            bash "$_helper" "$unit"
            _rc=$?
            # 2 = user cancelled at the confirmation prompt —
            # show the action menu again, no pause.
            if (( _rc == 2 )); then
                continue
            fi
            ;;
        5) break ;;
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
