#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - menu.sh
#  Main menu. Same layout as AutoscriptXRAY (System Info,
#  Bandwidth, User Stats, Service, Main Menu) with real
#  online-user counts — see lib.sh for how each protocol is
#  counted. Run with: menu  (or: vpn)
# ==========================================================

# ---------- theme + library ----------
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
# Real installed version (was a static "V2.0"); theme.sh reads it from VERSION.
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

RED='\033[1;38;5;203m'
GREEN='\033[1;38;5;48m'
YELLOW='\033[1;38;5;220m'
CYAN='\033[1;38;5;51m'
WHITE='\033[1;38;5;231m'
NC='\033[0m'

CONFIG="/etc/xray/config.json"

# ---------- animation ----------
loading() {
    local text="$1"
    echo -ne "${CYAN}> ${text}${NC}"
    for _ in 1 2 3; do
        echo -ne "."
        sleep 0.3
    done
    echo ""
}

type_text() {
    local delay="${2:-0.02}"
    while IFS= read -r -n1 char; do
        printf "%s" "$char"
        sleep "$delay"
    done
    echo
}

# ---------- system info ----------
# v2.48: the network lookups (IP/ISP) used to run before the banner,
# so a slow/dead API stalled the menu before anything was shown.
# They now run here, right before the banner is printed.
DOMAIN=$(cat /etc/xray/domain 2>/dev/null || echo "N/A")
UPTIME=$(uptime -p 2>/dev/null | sed 's/up //')
TIME=$(date "+%d-%m-%Y %H:%M:%S")
OS=$(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d= -f2 | tr -d '"')
CPU=$(top -bn1 2>/dev/null | grep "Cpu(s)" | awk '{print $2+$4"%"}')
RAM=$(free -m 2>/dev/null | awk 'NR==2{printf "%sMB / %sMB",$3,$2}')
DISK=$(df -h / 2>/dev/null | awk 'NR==2{print $3 "/" $2}')

# ---------- bandwidth ----------
IFACE=$(ip route get 1.1.1.1 2>/dev/null | awk '{print $5; exit}')
MONTH_NAME=$(date +"%Y-%m")
TODAY=$(vnstat -i "$IFACE" 2>/dev/null | awk '/today/ {print $8" "$9}')
YESTERDAY=$(vnstat -i "$IFACE" 2>/dev/null | awk '/yesterday/ {print $8" "$9}')
MONTH=$(vnstat -i "$IFACE" 2>/dev/null | awk -v m="$MONTH_NAME" '$1 ~ m {print $8" "$9}')
TOTAL_BW=$(vnstat --oneline 2>/dev/null | cut -d\; -f15)
[[ -z "$YESTERDAY" ]] && YESTERDAY="0 B"
[[ -z "$TOTAL_BW" ]] && TOTAL_BW="0 B"
[[ -z "$TODAY" ]] && TODAY="0 B"
[[ -z "$MONTH" ]] && MONTH="0 B"

# ---------- service status ----------
# Plain ONLINE/OFFLINE words (no colour codes) so callers can pad and
# colour them safely. Colouring a pre-coloured string breaks printf
# field widths and makes the SERVICE columns drift.
svc_status() {
    if systemctl is-active --quiet "$1" 2>/dev/null; then
        printf 'ONLINE'
    else
        printf 'OFFLINE'
    fi
}
XRAY=$(svc_status xray)
NGINX=$(svc_status nginx)
WG=$(svc_status wg-quick@wg0)
ZIVPN=$(svc_status zivpn)
UDPCUSTOM=$(svc_status udp-custom)
DROPBEARWS=$(svc_status dropbear-ws)
STUNNELWS=$(svc_status stunnel-ws)
DROPBEAR=$(svc_status dropbear)
OPENVPN=$(addon_status openvpn)
SLOWDNS=$(svc_status slowdns)
HAPROXY=$(svc_status haproxy)
HYSTERIA=$(svc_status hysteria-server)
HYSTERIA1=$(svc_status hysteria1-server)
ANYTLS=$(svc_status sing-box)
JUICITY=$(svc_status juicity-server)
MIERU=$(svc_status mita)
if mita status 2>/dev/null | grep -qi RUNNING; then MIERU=ONLINE; fi
TUIC=$(svc_status sing-box)
IKEV2=$(addon_status ikev2)
DNSBOOST=$(svc_status dns-router)
SLIPSTREAM=$(svc_status slipstream)
SLOWDNSXRAY=$(svc_status slowdns-xray)

# ---------- user counts (registered accounts, not online) ----------
VMESS=$(jq '[.inbounds[] | select(.tag=="vmess-ws-tls").settings.clients[]?] | length' "$CONFIG" 2>/dev/null || echo 0)
VLESS=$(jq '[.inbounds[] | select(.tag=="vless-ws-tls").settings.clients[]?] | length' "$CONFIG" 2>/dev/null || echo 0)
TROJAN=$(jq '[.inbounds[] | select(.tag=="trojan-ws-tls").settings.clients[]?] | length' "$CONFIG" 2>/dev/null || echo 0)
SSWS=$(jq '[.inbounds[] | select(.tag=="ssws-ws-tls").settings.clients[]?] | length' "$CONFIG" 2>/dev/null || echo 0)
ZIVPN_USER=$(grep -c . /etc/zivpn/users.db 2>/dev/null)
ZIVPN_USER=${ZIVPN_USER:-0}
HYSTERIA_USER=$(grep -c . /etc/hysteria/users.db 2>/dev/null)
HYSTERIA_USER=${HYSTERIA_USER:-0}
HYSTERIA1_USER=$(grep -c . /etc/hysteria1/users.db 2>/dev/null)
HYSTERIA1_USER=${HYSTERIA1_USER:-0}
ANYTLS_USER=$(grep -c . /etc/sing-box/users.db 2>/dev/null)
ANYTLS_USER=${ANYTLS_USER:-0}
JUICITY_USER=$(grep -c . /etc/juicity/users.db 2>/dev/null)
JUICITY_USER=${JUICITY_USER:-0}
MIERU_USER=$(grep -c . /etc/mieru/users.db 2>/dev/null)
MIERU_USER=${MIERU_USER:-0}
TUIC_USER=$(grep -c . /etc/sing-box/tuic-users.db 2>/dev/null)
TUIC_USER=${TUIC_USER:-0}
IKEV2_USER=$(grep -c . /etc/ikev2/users.db 2>/dev/null)
IKEV2_USER=${IKEV2_USER:-0}
# v2.52: count only VPN SSH users — users with a record in
# /etc/vpn/users/ (list_users ssh, lib.sh). The old loop also counted
# any UID >= 1000 account with a login shell, so the cloud default
# user (e.g. `ubuntu`) inflated the SSH total.
SSH_USER=$(list_users ssh 2>/dev/null | wc -l)
TOTAL=$((VMESS + VLESS + TROJAN + SSWS + ZIVPN_USER + HYSTERIA_USER + HYSTERIA1_USER + ANYTLS_USER + JUICITY_USER + MIERU_USER + TUIC_USER + IKEV2_USER + SSH_USER))

# ---------- REAL online users (see lib.sh for the method) ----------
ONLINE_SSH=$(online_count ssh)
ONLINE_XRAY=$(online_count xray)
ONLINE_WG=$(online_count wireguard)
ONLINE_OVPN=$(online_count openvpn)
ONLINE=$((ONLINE_SSH + ONLINE_XRAY + ONLINE_WG + ONLINE_OVPN))

# ---------- init ----------
clear
echo -ne "${MAGENTA}"
printf "Loading AutoVPN-Pro" | type_text
echo -e "${NC}"
loading "Loading System Modules"
loading "Checking Services"
loading "Reading Traffic Database"
echo ""
echo -e "${GREEN}System Ready!${NC}"
sleep 1
clear

# ---------- header ----------
IP=$(get_public_ip)
ISP=$(get_isp "$IP")
theme_banner_main

# ---------- system info ----------
theme_section "SYSTEM INFO"
printf " ${AQUA}IP VPS      ${NC}: %-25s\n" "$IP"
printf " ${AQUA}DOMAIN      ${NC}: %-25s\n" "$DOMAIN"
printf " ${AQUA}ISP         ${NC}: %-25s\n" "$ISP"
printf " ${AQUA}OS          ${NC}: %-25s\n" "$OS"
printf " ${AQUA}UPTIME      ${NC}: %-25s\n" "$UPTIME"
printf " ${AQUA}CPU USAGE   ${NC}: %-25s\n" "$CPU"
printf " ${AQUA}RAM USAGE   ${NC}: %-25s\n" "$RAM"
printf " ${AQUA}DISK USAGE  ${NC}: %-25s\n" "$DISK"
printf " ${AQUA}SERVER TIME ${NC}: %-25s\n" "$TIME"
theme_end

# ---------- bandwidth ----------
theme_section "BANDWIDTH"
printf " ${AQUA}TODAY${NC}   : %-10s" "$TODAY"
printf " ${AQUA}YESTERDAY${NC}  : %-10s\n" "$YESTERDAY"
printf " ${AQUA}MONTH${NC}   : %-10s" "$MONTH"
printf " ${AQUA}TOTAL${NC}      : %-10s\n" "$TOTAL_BW"
theme_end

# ---------- user stats ----------
theme_section "USER STATS"
echo -e " ${AQUA}VMESS${NC} : $VMESS     ${AQUA}VLESS${NC} : $VLESS     ${AQUA}TROJAN${NC} : $TROJAN"
echo -e " ${AQUA}SSWS${NC}  : $SSWS     ${AQUA}SSH${NC}   : $SSH_USER     ${AQUA}ZIVPN${NC} : $ZIVPN_USER     ${AQUA}HYSTERIA1${NC} : $HYSTERIA1_USER"
echo -e " ${AQUA}TOTAL${NC} : $TOTAL    ${AQUA}ONLINE${NC} : $ONLINE"
theme_end

# ---------- service ----------
theme_section "SERVICE"
# One row of two "NAME : STATUS" pairs. Names are padded to 10 and
# statuses to 13 with printf, including NOT INSTALLED, so the
# second service column stays aligned. (Hand-counted spaces drifted:
# the WSS row had one space too few before the second name.)
svc_line() {
    local n1="$1" s1="$2" n2="$3" s2="$4" c1 c2
    case "$s1" in ONLINE) c1="$GREEN" ;; 'NOT INSTALLED') c1="$YELLOW" ;; *) c1="$RED" ;; esac
    if [[ -n "$n2" ]]; then
        case "$s2" in ONLINE) c2="$GREEN" ;; 'NOT INSTALLED') c2="$YELLOW" ;; *) c2="$RED" ;; esac
        printf " %b%-10s%b: %b%-13s%b  %b%-10s%b: %b%s%b\n" \
            "$AQUA" "$n1" "$NC" "$c1" "$s1" "$NC" "$AQUA" "$n2" "$NC" "$c2" "$s2" "$NC"
    else
        printf " %b%-10s%b: %b%s%b\n" "$AQUA" "$n1" "$NC" "$c1" "$s1" "$NC"
    fi
}
svc_line "XRAY" "$XRAY" "NGINX" "$NGINX"
svc_line "DROPBEAR" "$DROPBEAR" "WIREGUARD" "$WG"
svc_line "UDP CUSTOM" "$UDPCUSTOM" "UDP ZIVPN" "$ZIVPN"
svc_line "SSH WS" "$DROPBEARWS" "WSS" "$STUNNELWS"
svc_line "OPENVPN" "$OPENVPN" "SLOWDNS" "$SLOWDNS"
svc_line "HAPROXY" "$HAPROXY" "HYSTERIA" "$HYSTERIA"
svc_line "ANYTLS" "$ANYTLS" "JUICITY" "$JUICITY"
svc_line "MIERU" "$MIERU" "TUIC" "$TUIC"
svc_line "IKEV2" "$IKEV2" "DNSBOOST" "$DNSBOOST"
svc_line "SLIPSTREAM" "$SLIPSTREAM" "HYSTERIA1" "$HYSTERIA1"
svc_line "DNS-XRAY" "$SLOWDNSXRAY"
theme_end

# ---------- menu ----------
theme_section "MAIN MENU"
echo -e " ${MAGENTA}❮${GOLD}1${MAGENTA}❯${NC} ${WHITE}SSH${NC}          ${MAGENTA}❮${GOLD}8${MAGENTA}❯${NC} ${WHITE}TOOLS${NC}"
echo -e " ${MAGENTA}❮${GOLD}2${MAGENTA}❯${NC} ${WHITE}VMESS${NC}        ${MAGENTA}❮${GOLD}9${MAGENTA}❯${NC} ${WHITE}STATUS${NC}"
echo -e " ${MAGENTA}❮${GOLD}3${MAGENTA}❯${NC} ${WHITE}VLESS${NC}        ${MAGENTA}❮${GOLD}10${MAGENTA}❯${NC} ${WHITE}CLEAR RAM${NC}"
echo -e " ${MAGENTA}❮${GOLD}4${MAGENTA}❯${NC} ${WHITE}TROJAN${NC}       ${MAGENTA}❮${GOLD}11${MAGENTA}❯${NC} ${WHITE}REBOOT VPS${NC}"
echo -e " ${MAGENTA}❮${GOLD}5${MAGENTA}❯${NC} ${WHITE}SSWS${NC}         ${MAGENTA}❮${GOLD}12${MAGENTA}❯${NC} ${WHITE}UNINSTALL${NC}"
echo -e " ${MAGENTA}❮${GOLD}6${MAGENTA}❯${NC} ${WHITE}WIREGUARD${NC}    ${MAGENTA}❮${GOLD}13${MAGENTA}❯${NC} ${WHITE}UDP CUSTOM${NC}"
echo -e " ${MAGENTA}❮${GOLD}7${MAGENTA}❯${NC} ${WHITE}UDP ZIVPN${NC}    ${MAGENTA}❮${GOLD}14${MAGENTA}❯${NC} ${WHITE}OPENVPN ADDON${NC}"
echo -e " ${MAGENTA}❮${GOLD}15${MAGENTA}❯${NC} ${WHITE}SLOWDNS${NC}      ${MAGENTA}❮${GOLD}16${MAGENTA}❯${NC} ${WHITE}ONLINE USERS${NC}"
echo -e " ${MAGENTA}❮${GOLD}17${MAGENTA}❯${NC} ${WHITE}USAGE${NC}        ${MAGENTA}❮${GOLD}18${MAGENTA}❯${NC} ${WHITE}HYSTERIA${NC}"
echo -e " ${MAGENTA}❮${GOLD}19${MAGENTA}❯${NC} ${WHITE}ANYTLS${NC}       ${MAGENTA}❮${GOLD}20${MAGENTA}❯${NC} ${WHITE}JUICITY${NC}"
echo -e " ${MAGENTA}❮${GOLD}21${MAGENTA}❯${NC} ${WHITE}MIERU${NC}        ${MAGENTA}❮${GOLD}22${MAGENTA}❯${NC} ${WHITE}TUIC${NC}"
echo -e " ${MAGENTA}❮${GOLD}23${MAGENTA}❯${NC} ${WHITE}IKEV2 ADDON${NC}  ${MAGENTA}❮${GOLD}24${MAGENTA}❯${NC} ${WHITE}DNS BOOST${NC}"
echo -e " ${MAGENTA}❮${GOLD}25${MAGENTA}❯${NC} ${WHITE}REALITY${NC}       ${MAGENTA}❮${GOLD}26${MAGENTA}❯${NC} ${WHITE}SLIPSTREAM${NC}"
echo -e " ${MAGENTA}❮${GOLD}27${MAGENTA}❯${NC} ${WHITE}MANAGE SERVICES${NC}    ${MAGENTA}❮${GOLD}x${MAGENTA}❯${NC} ${WHITE}EXIT${NC}"
echo -e " ${MAGENTA}❮${GOLD}28${MAGENTA}❯${NC} ${WHITE}HYSTERIA1${NC}"
echo -e " ${MAGENTA}❮${GOLD}29${MAGENTA}❯${NC} ${WHITE}SLOWDNS-XRAY${NC}"
theme_end

theme_footer

# run_submenu CMD — run a submenu. If the command is missing (incomplete
# install), warn and show this menu again instead of exiting: the login
# shell runs `exec menu`, so an exit here closes the whole SSH session.
# A submenu normally `exec`s back to the menu itself; the trailing
# `exec "$0"` only runs if it returns without doing so.
run_submenu() {
    if command -v "$1" >/dev/null 2>&1; then
        "$1"
    else
        echo -e "${RED}Submenu '$1' is not installed. Re-run the installer to restore the menu.${NC}"
        sleep 2
    fi
    exec "$0"
}

# run_tool PATH — run a tool script. Same guard as run_submenu: if the
# file is missing (incomplete install), warn and show this menu again
# instead of exiting — the login shell runs `exec menu`, so an exit
# here closes the whole SSH session. (v2.52)
run_tool() {
    if [[ -f "$1" ]]; then
        bash "$1"
    else
        echo -e "${RED}Tool '$1' is not installed. Re-run the installer to restore it.${NC}"
        sleep 2
    fi
    exec "$0"
}

# v2.52: exit on EOF (stdin closed) — the old bare `read` left
# $menu empty, printed "Invalid menu!" and re-exec'd this script,
# spinning forever with stdin closed.
read -rp "$(echo -e "${GOLD}❯ Select Menu : ${NC}")" menu || exit 0

case $menu in
    1) run_submenu m-ssh ;;
    2) run_submenu m-vmess ;;
    3) run_submenu m-vless ;;
    4) run_submenu m-trojan ;;
    5) run_submenu m-ssws ;;
    6) run_submenu m-wg ;;
    7) run_submenu m-zivpn ;;
    8) run_submenu tools-menu ;;
    9) run_tool /etc/autoscriptvpn/tools/running.sh ;;
    10)
        sync
        echo 3 >/proc/sys/vm/drop_caches 2>/dev/null
        echo "RAM cache cleared."
        sleep 1
        exec "$0"
        ;;
    11) reboot ;;
    12) bash /etc/autoscriptvpn/uninstall.sh ;;
    13)
        systemctl status udp-custom --no-pager
        echo ""
        pause
        exec "$0"
        ;;
    14) run_submenu m-openvpn ;;
    15) run_tool /etc/autoscriptvpn/tools/slowdns-info.sh ;;
    16) run_tool /etc/autoscriptvpn/tools/online.sh ;;
    17) run_tool /etc/autoscriptvpn/tools/usage.sh ;;
    18) run_submenu m-hysteria ;;
    19) run_submenu m-anytls ;;
    20) run_submenu m-juicity ;;
    21) run_submenu m-mieru ;;
    22) run_submenu m-tuic ;;
    23) run_submenu m-ikev2 ;;
    24) run_submenu m-dnsboost ;;
    25) run_submenu m-reality ;;
    26) run_submenu m-slipstream ;;
    27) run_tool /etc/autoscriptvpn/tools/services.sh ;;
    28) run_submenu m-hysteria1 ;;
    29) run_submenu m-dnstt ;;
    x) exit 0 ;;
    *)
        echo -e "${RED}Invalid menu!${NC}"
        sleep 1
        exec "$0"
        ;;
esac
