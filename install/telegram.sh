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

# v2.48: also prompt when the file exists but the token is empty —
# the old version never re-prompted, so a skipped token stayed empty
# forever even on a re-run of this installer.
if [[ ! -f /etc/vpn/telegram.conf ]] || ! grep -q '^BOT_TOKEN=[^[:space:]]' /etc/vpn/telegram.conf 2>/dev/null; then
    BOT_TOKEN=""
    CHAT_ID=""
    read -rp "Telegram bot token (from @BotFather, empty to skip): " BOT_TOKEN || true
    if [[ -n "$BOT_TOKEN" ]]; then
        read -rp "Your Telegram chat ID (from @userinfobot): " CHAT_ID || true
        cat > /etc/vpn/telegram.conf <<EOF || exit 1
# 2026//ddftwb
BOT_TOKEN=$BOT_TOKEN
CHAT_ID=$CHAT_ID
EOF
        chmod 600 /etc/vpn/telegram.conf || exit 1
        step "Telegram config saved. Open the bot in Telegram and press /start."
    else
        warn "No token given — the bot was installed but cannot start. Set it later in Tools > Telegram Settings."
        printf '# %s\nBOT_TOKEN=\nCHAT_ID=\n' "$COPYRIGHT_LINE" > /etc/vpn/telegram.conf
        chmod 600 /etc/vpn/telegram.conf || exit 1
    fi
fi

cp "$SCRIPT_DIR/webui/autovpn-telegram.service" /etc/systemd/system/autovpn-telegram.service || exit 1
chmod 644 /etc/systemd/system/autovpn-telegram.service || exit 1

if grep -q '^BOT_TOKEN=.\+' /etc/vpn/telegram.conf 2>/dev/null; then
    # v2.52: the old code ignored enable_service's result and never
    # checked the token — a bad token crash-looped silently behind
    # an ok "Telegram bot installed." message. Fail the module if
    # the service does not come up or the token does not authenticate.
    enable_service autovpn-telegram \
        || { err "Telegram bot service failed to start — check 'systemctl status autovpn-telegram'."; exit 1; }
    _TG_TOKEN=$(grep '^BOT_TOKEN=' /etc/vpn/telegram.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]')
    if [[ -z "$_TG_TOKEN" ]] || ! curl -fsS --max-time 15 "https://api.telegram.org/bot${_TG_TOKEN}/getMe" 2>/dev/null | python3 -c 'import json, sys; sys.exit(0 if json.load(sys.stdin).get("ok") is True else 1)'; then
        err "Telegram token does not authenticate (getMe failed) — check the token from @BotFather and set it in Tools > Telegram Settings."
        exit 1
    fi
    step "Telegram bot started and the token authenticates. If notifications say 'chat not found', open the bot and press /start first."
else
    warn "Bot token is empty — autovpn-telegram was not started."
fi
ok "Telegram bot installed."
