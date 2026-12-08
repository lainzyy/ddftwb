#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - xray/menu-proto.sh — shared submenu for one Xray
# protocol. Called as: menu-proto.sh vmess|vless|trojan|ssws
PROTO="${1:-vmess}"
TITLE="$(echo "$PROTO" | tr '[:lower:]' '[:upper:]')"
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh ../theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d /etc/autoscriptvpn/xray ]] && DIR=/etc/autoscriptvpn/xray

clear
theme_banner "MENU $TITLE XRAY"
theme_item "1" "Add $TITLE Account"
theme_item "2" "Delete $TITLE Account"
theme_item "3" "Check $TITLE Login"
theme_item "4" "Renew Account"
theme_item "5" "Edit UUID"
theme_item "6" "Trial Account (1 day)"
theme_item "7" "List All $TITLE Accounts"
theme_item "x" "Back to main menu"
theme_footer

read -rp "$(echo -e "${GOLD}Select option: ${NC}")" opt || exit 0
case $opt in
    1)
        clear
        bash "$DIR/add-$PROTO.sh"
        ;;
    2)
        clear
        bash "$DIR/del-$PROTO.sh"
        ;;
    3)
        clear
        bash "$DIR/check-$PROTO.sh"
        ;;
    4)
        clear
        bash "$DIR/renew-$PROTO.sh"
        ;;
    5)
        clear
        bash "$DIR/edit-uuid.sh" "$PROTO"
        ;;
    6)
        clear
        bash "$DIR/trial-$PROTO.sh"
        ;;
    7)
        clear
        bash "$DIR/list-proto.sh" "$PROTO"
        ;;
    x) exec menu ;;
    *)
        echo "Invalid option!"
        sleep 1
        exec bash "$DIR/menu-proto.sh" "$PROTO"
        ;;
esac
