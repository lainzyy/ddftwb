#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - install/telegram.sh
#  Installs the Telegram bot (standard library only — no pip
#  packages). Asks for the bot token and chat ID and stores
#  them in /etc/vpn/telegram.conf (600). The bot only answers
#  the configured CHAT_ID. It starts only after /start is
#  pressed in the bot chat — until then Telegram answers
#  "chat not found" for notifications.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"
installer_begin "autovpn-telegram" \
    /etc/autoscriptvpn/webui/telegram_bot.py \
    /etc/vpn/telegram.conf \
    /etc/systemd/system/autovpn-telegram.service || exit 1


step "Installing the Telegram bot..."
mkdir -p /etc/autoscriptvpn/webui /etc/vpn || exit 1
if [[ "$SCRIPT_DIR/webui/telegram_bot.py" != /etc/autoscriptvpn/webui/telegram_bot.py ]]; then
    cp -p "$SCRIPT_DIR/webui/telegram_bot.py" /etc/autoscriptvpn/webui/telegram_bot.py || exit 1
fi
chmod 755 /etc/autoscriptvpn/webui/telegram_bot.py || exit 1

configure_telegram; config_rc=$?
if (( config_rc == 2 )); then
    ok "Telegram scripts installed; bot configuration was skipped."
    exit 0
fi
(( config_rc == 0 )) || exit 1

cp "$SCRIPT_DIR/webui/autovpn-telegram.service" /etc/systemd/system/autovpn-telegram.service || exit 1
chmod 644 /etc/systemd/system/autovpn-telegram.service || exit 1

enable_service autovpn-telegram || { err "Telegram service failed to start."; exit 1; }
ok "Telegram bot installed and token authenticated. Open the bot and press /start."
