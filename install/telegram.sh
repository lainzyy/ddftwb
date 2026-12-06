#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/telegram.sh
#  Installs the Telegram bot (standard library only — no pip
#  packages). Asks for the bot token, chat ID and (for group
#  chats) the admin user ID, and stores them in
#  /etc/vpn/telegram.conf (600). The bot only answers the
#  configured CHAT_ID, and only to the admin user (v3 AVP-067).
#  It starts only after /start is
#  pressed in the bot chat — until then Telegram answers
#  "chat not found" for notifications.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

step "Installing the Telegram bot..."
mkdir -p /etc/autoscriptvpn/webui /etc/vpn
cp -rf "$SCRIPT_DIR/webui/"* /etc/autoscriptvpn/webui/ 2>/dev/null || true
chmod 755 /etc/autoscriptvpn/webui/telegram_bot.py 2>/dev/null || true

# v2.48: also prompt when the file exists but the token is empty —
# the old version never re-prompted, so a skipped token stayed empty
# forever even on a re-run of this installer.
if [[ ! -f /etc/vpn/telegram.conf ]] || ! grep -q '^BOT_TOKEN=[^[:space:]]' /etc/vpn/telegram.conf 2>/dev/null; then
    BOT_TOKEN=""
    CHAT_ID=""
    ADMIN_USER_ID=""
    read -rp "Telegram bot token (from @BotFather, empty to skip): " BOT_TOKEN || true
    if [[ -n "$BOT_TOKEN" ]]; then
        read -rp "Your Telegram chat ID (from @userinfobot): " CHAT_ID || true
        # v3 AVP-067: the admin's own user id. Needed when the chat
        # is a GROUP (a group chat id is not any member's user id),
        # so the bot can tell the admin apart from other members.
        # Empty = private chat with the admin (chat id == user id).
        read -rp "Admin user ID (from @userinfobot, empty if this is a private chat with you): " ADMIN_USER_ID || true
        cat > /etc/vpn/telegram.conf <<EOF
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
BOT_TOKEN=$BOT_TOKEN
CHAT_ID=$CHAT_ID
ADMIN_USER_ID=$ADMIN_USER_ID
EOF
        chmod 600 /etc/vpn/telegram.conf
        step "Telegram config saved. Open the bot in Telegram and press /start."
    else
        warn "No token given — the bot was installed but cannot start. Set it later in Tools > Telegram Settings."
        printf '# %s\nBOT_TOKEN=\nCHAT_ID=\nADMIN_USER_ID=\n' "$COPYRIGHT_LINE" > /etc/vpn/telegram.conf
        chmod 600 /etc/vpn/telegram.conf
    fi
fi

cp "$SCRIPT_DIR/webui/autovpn-telegram.service" /etc/systemd/system/autovpn-telegram.service
chmod 644 /etc/systemd/system/autovpn-telegram.service

if grep -q '^BOT_TOKEN=.\+' /etc/vpn/telegram.conf 2>/dev/null; then
    # v2.52: the old code ignored enable_service's result and never
    # checked the token — a bad token crash-looped silently behind
    # an ok "Telegram bot installed." message. Fail the module if
    # the service does not come up or the token does not authenticate.
    enable_service autovpn-telegram \
        || { err "Telegram bot service failed to start — check 'systemctl status autovpn-telegram'."; exit 1; }
    # v3 AVP-084: the token used to be part of the curl URL (visible
    # in `ps` to any local user). It now comes from curl's config on
    # stdin (--config -), so it never appears in the process args.
    _TG_TOKEN=$(grep '^BOT_TOKEN=' /etc/vpn/telegram.conf 2>/dev/null | cut -d= -f2- | tr -d '[:space:]')
    if [[ -z "$_TG_TOKEN" ]] || ! printf 'url = "https://api.telegram.org/bot%s/getMe"\n' "$_TG_TOKEN" \
        | curl -fsS --max-time 15 --config - 2>/dev/null | grep -q '"ok":true'; then
        err "Telegram token does not authenticate (getMe failed) — check the token from @BotFather and set it in Tools > Telegram Settings."
        exit 1
    fi
    step "Telegram bot started and the token authenticates. If notifications say 'chat not found', open the bot and press /start first."
else
    warn "Bot token is empty — autovpn-telegram was not started."
fi
ok "Telegram bot installed."
