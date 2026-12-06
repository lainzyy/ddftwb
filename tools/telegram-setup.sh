#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - tools/telegram-setup.sh
#  Set up (or change) the Telegram bot from the menu.
#  The installer asks for the token and chat ID once; users
#  who skipped it end up with an empty /etc/vpn/telegram.conf
#  and a bot that never starts. This script fixes that:
#  it shows the current status, asks for the token (from
#  @BotFather) and the chat ID (from @userinfobot), saves
#  them to /etc/vpn/telegram.conf (600), then enables and
#  restarts autovpn-telegram and checks it is running.
#  The bot token is NEVER printed. The chat ID is shown
#  masked, with only the last 3 characters visible.
#  The bot only answers after /start is pressed in the bot
#  chat — until then Telegram answers "chat not found".
# ==========================================================
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && { source "$_l"; break; }
done
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done

TG_CONF="/etc/vpn/telegram.conf"
SERVICE="autovpn-telegram"

# _mask_chat ID -> "***123" (last 3 characters only)
_mask_chat() {
    local id="$1"
    if [[ ${#id} -le 3 ]]; then
        printf '%s' "***"
    else
        printf '***%s' "${id: -3}"
    fi
}

clear
theme_banner "TELEGRAM SETTINGS"
echo ""

# ---------- current status ----------
BOT_TOKEN=""
CHAT_ID=""
ADMIN_USER_ID=""
if [[ -f "$TG_CONF" ]]; then
    # shellcheck disable=SC1090
    source "$TG_CONF" 2>/dev/null || true
fi
BOT_TOKEN="${BOT_TOKEN:-}"
CHAT_ID="${CHAT_ID:-}"
ADMIN_USER_ID="${ADMIN_USER_ID:-}"

if [[ -n "$BOT_TOKEN" && -n "$CHAT_ID" ]]; then
    theme_ok "Bot is configured."
else
    theme_warn "Bot is NOT configured yet."
fi
if [[ -n "$BOT_TOKEN" ]]; then
    theme_kv "Bot Token" "set (hidden)"
else
    theme_kv "Bot Token" "not set"
fi
if [[ -n "$CHAT_ID" ]]; then
    theme_kv "Chat ID" "$(_mask_chat "$CHAT_ID")"
else
    theme_kv "Chat ID" "not set"
fi
if [[ -n "$ADMIN_USER_ID" ]]; then
    theme_kv "Admin User ID" "$(_mask_chat "$ADMIN_USER_ID")"
else
    theme_kv "Admin User ID" "not set (private chat)"
fi
if systemctl is-active --quiet "$SERVICE" 2>/dev/null; then
    theme_kv "Bot Service" "ACTIVE"
else
    theme_kv "Bot Service" "INACTIVE"
fi
echo ""
echo "Get a token from @BotFather and your chat ID from @userinfobot."
echo "Press Enter to keep the current chat ID / admin ID (the token must always be typed)."
echo ""

# ---------- ask for the token ----------
while true; do
    # read fails on EOF — with no terminal nobody can answer, so fail
    # fast instead of spinning forever (same class of bug as the Web
    # UI password prompt loop fixed in v2.43).
    if ! read -rp "Bot Token (from @BotFather): " new_token; then
        theme_err "No input (stdin is closed). Run this from a terminal."
        exit 1
    fi
    if [[ -z "$new_token" ]]; then
        theme_err "Bot token must not be empty."
        continue
    fi
    if [[ "$new_token" != *:* ]]; then
        theme_err "That does not look like a bot token (format: 123456:ABC...). Try again."
        continue
    fi
    break
done

# ---------- ask for the chat ID ----------
while true; do
    if ! read -rp "Chat ID (from @userinfobot): " new_chat; then
        theme_err "No input (stdin is closed). Run this from a terminal."
        exit 1
    fi
    if [[ -z "$new_chat" ]]; then
        new_chat="$CHAT_ID"
    fi
    if [[ -z "$new_chat" ]]; then
        theme_err "Chat ID must not be empty."
        continue
    fi
    if [[ ! "$new_chat" =~ ^-?[0-9]+$ ]]; then
        theme_err "Chat ID must be a number. Try again."
        continue
    fi
    break
done

# ---------- ask for the admin user ID (v3 AVP-067) ----------
# Only needed when the chat is a GROUP: the bot must know which
# member is the admin, since the group chat id is not a user id.
# Empty keeps the current value; in a private chat with the admin
# it stays empty (chat id == user id there).
while true; do
    if ! read -rp "Admin User ID (from @userinfobot, empty = private chat): " new_admin; then
        theme_err "No input (stdin is closed). Run this from a terminal."
        exit 1
    fi
    if [[ -z "$new_admin" ]]; then
        new_admin="$ADMIN_USER_ID"
    fi
    if [[ -n "$new_admin" ]] && [[ ! "$new_admin" =~ ^-?[0-9]+$ ]]; then
        theme_err "Admin User ID must be a number. Try again."
        continue
    fi
    break
done

# ---------- save + restart the bot ----------
echo ""
echo "Saving..."
mkdir -p /etc/vpn
printf '# %s\nBOT_TOKEN=%s\nCHAT_ID=%s\nADMIN_USER_ID=%s\n' \
    "${COPYRIGHT_LINE:-Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.}" \
    "$new_token" "$new_chat" "$new_admin" > "$TG_CONF"
chmod 600 "$TG_CONF"
theme_ok "Saved to $TG_CONF (mode 600)."

systemctl daemon-reload 2>/dev/null || true
systemctl enable "$SERVICE" 2>/dev/null || true
systemctl restart "$SERVICE" 2>/dev/null || true

echo ""
if systemctl is-active --quiet "$SERVICE" 2>/dev/null; then
    theme_ok "Telegram bot is ACTIVE."
else
    theme_err "Telegram bot FAILED to start. Check: systemctl status $SERVICE"
fi
echo ""
echo "Reminder: open the bot in Telegram and press /start,"
echo "otherwise notifications fail with 'chat not found'."
echo ""
pause
exec menu
