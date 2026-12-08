#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# Reuse installer validation and rollback for CLI credential changes.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh "$SCRIPT_DIR/theme.sh"; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
if command -v theme_banner >/dev/null 2>&1; then theme_banner "TELEGRAM SETTINGS"; else echo "Telegram Settings"; fi
echo "Get the token from @BotFather and your chat ID from @userinfobot."
if ! AUTOVPN_TELEGRAM_RECONFIGURE=1 bash "$SCRIPT_DIR/install/telegram.sh"; then
    echo "Telegram settings were not applied. Review the diagnostic and retry." >&2
    exit 1
fi
if [[ -t 0 ]]; then
    read -n 1 -s -r -p "Press any key to continue..." || true
    echo ""
    exec menu
fi
