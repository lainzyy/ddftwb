#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - ssh/editssh.sh — edit an SSH account: password,
# data limit (GB), max connections, or expiry (remaining days).
# Passwords are hashed, so the current one cannot be shown — only
# replaced. Limits live in /etc/vpn/users/<user>.json (shared with
# the Web UI and Telegram bot); expiry is also applied to the
# system account with chage so logins actually stop on that date.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

clear
theme_banner "EDIT SSH USER"
echo ""

mapfile -t users < <(list_users ssh | awk -F'|' '{print $1}')
if [[ ${#users[@]} -eq 0 ]]; then
    theme_err "No SSH users found."
    pause
    exec m-ssh
fi

i=1
for u in "${users[@]}"; do
    exp=$(user_field "$u" expiry)
    gb=$(user_field "$u" data_limit_gb)
    conn=$(user_field "$u" conn_limit)
    printf '  %s) %s — expires %s | %s GB | %s conn\n' "$i" "$u" "${exp:-unlimited}" "${gb:-0}" "${conn:-0}"
    ((i++))
done
echo ""
# Every read treats a closed stdin as "user quit": without this the
# edit loop spun forever on EOF, and the password prompt generated and
# APPLIED a random password nobody ever saw.
read -rp "Number (0 to cancel): " num || exit 0
[[ "$num" =~ ^[0-9]+$ ]] || {
    theme_err "Invalid number."
    exit 1
}
[[ "$num" == "0" ]] && exec m-ssh
[[ "$num" -ge 1 && "$num" -le ${#users[@]} ]] || {
    theme_err "Number out of range."
    exit 1
}
user="${users[$((num - 1))]}"

# Current values (password is hashed — never shown, only replaced).
cur_exp=$(user_field "$user" expiry)
cur_gb=$(user_field "$user" data_limit_gb)
cur_conn=$(user_field "$user" conn_limit)
cur_uuid=$(user_field "$user" uuid)
[[ -z "$cur_exp" ]] && cur_exp="unlimited"
[[ -z "$cur_gb" ]] && cur_gb="0"
[[ -z "$cur_conn" ]] && cur_conn="0"

# Keep the details file in sync with the record.
sync_account_file() {
    local f="/root/accounts/${user}.txt"
    [[ -f "$f" ]] || return 0
    sed -i "s/^Expired  : .*/Expired  : $cur_exp/" "$f" 2>/dev/null || true
    sed -i "s/^Data limit (GB) : .*/Data limit (GB) : ${cur_gb} (0 = Unlimited)/" "$f" 2>/dev/null || true
    sed -i "s/^Max connections : .*/Max connections : ${cur_conn} (0 = Unlimited)/" "$f" 2>/dev/null || true
}

save_record() {
    # A failed record must abort the change: without this check the
    # menu printed "ok" for values that were never saved. On
    # failure the on-screen values are reloaded from disk so the
    # menu shows what is actually stored, not the unsaved change.
    if ! user_record "$user" "ssh" "$cur_uuid" "$cur_exp" "$cur_gb" "$cur_conn"; then
        cur_exp=$(user_field "$user" expiry)
        [[ -z "$cur_exp" ]] && cur_exp="unlimited"
        cur_gb=$(user_field "$user" data_limit_gb)
        [[ -z "$cur_gb" ]] && cur_gb="0"
        cur_conn=$(user_field "$user" conn_limit)
        [[ -z "$cur_conn" ]] && cur_conn="0"
        return 1
    fi
    sync_account_file
}

while true; do
    clear
    theme_banner "EDIT SSH USER: $user"
    echo ""
    echo "  Expiry         : $cur_exp"
    echo "  Data limit     : $cur_gb GB (0 = Unlimited)"
    echo "  Max connections: $cur_conn (0 = Unlimited)"
    echo "  Password       : ******** (hashed — use option 1 to change)"
    echo ""
    theme_item "1" "Change password"
    theme_item "2" "Change data limit (GB)"
    theme_item "3" "Change max connections"
    theme_item "4" "Change expiry (remaining days)"
    theme_item "x" "Back to SSH menu"
    theme_footer
    echo ""
    read -rp "$(echo -e "${GOLD}❯ Select : ${NC}")" choice || exit 0
    case "$choice" in
        1)
            echo ""
            read -rsp "New password (empty = generate one): " newpass || {
                echo ""
                exit 0
            }
            echo ""
            if [[ -z "$newpass" ]]; then
                newpass=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 12)
                echo "Generated password: $newpass"
            fi
            echo "$user:$newpass" | chpasswd -c SHA512 2>/dev/null ||
                {
                    theme_err "Failed to change password."
                    pause
                    continue
                }
            theme_ok "Password changed for $user."
            pause
            ;;
        2)
            echo ""
            read -rp "New data limit in GB (0 = Unlimited) [current: $cur_gb]: " newgb || exit 0
            [[ "$newgb" =~ ^[0-9]+$ ]] || {
                theme_err "Invalid data limit."
                pause
                continue
            }
            cur_gb="$newgb"
            if save_record; then
                theme_ok "Data limit for $user set to $cur_gb GB."
            else
                theme_err "Failed to save the user record — the data limit was not changed."
            fi
            pause
            ;;
        3)
            echo ""
            read -rp "New max connections (0 = Unlimited) [current: $cur_conn]: " newconn || exit 0
            [[ "$newconn" =~ ^[0-9]+$ ]] || {
                theme_err "Invalid connection limit."
                pause
                continue
            }
            cur_conn="$newconn"
            if save_record; then
                theme_ok "Max connections for $user set to $cur_conn."
            else
                theme_err "Failed to save the user record — the connection limit was not changed."
            fi
            pause
            ;;
        4)
            echo ""
            echo "Expiry options: 1) Set remaining days  2) Set unlimited  3) Set a date (YYYY-MM-DD)"
            read -rp "Choice: " echoice || exit 0
            case "$echoice" in
                1)
                    read -rp "Remaining days from today: " days || exit 0
                    [[ "$days" =~ ^[0-9]+$ && "$days" -gt 0 ]] || {
                        theme_err "Invalid days."
                        pause
                        continue
                    }
                    new_exp=$(date -d "$days days" +%Y-%m-%d)
                    ;;
                2)
                    new_exp="unlimited"
                    ;;
                3)
                    read -rp "Expiry date (YYYY-MM-DD): " new_exp || exit 0
                    date -d "$new_exp" +%F >/dev/null 2>&1 || {
                        theme_err "Invalid date."
                        pause
                        continue
                    }
                    new_exp=$(date -d "$new_exp" +%F)
                    ;;
                *)
                    theme_err "Invalid choice."
                    pause
                    continue
                    ;;
            esac
            if [[ "$new_exp" == "unlimited" ]]; then
                chage -E -1 "$user" 2>/dev/null || usermod -e "" "$user" 2>/dev/null ||
                    {
                        theme_err "Failed to remove the expiry."
                        pause
                        continue
                    }
            else
                chage -E "$new_exp" "$user" 2>/dev/null || usermod -e "$new_exp" "$user" 2>/dev/null ||
                    {
                        theme_err "Failed to update the account expiry."
                        pause
                        continue
                    }
            fi
            cur_exp="$new_exp"
            if save_record; then
                theme_ok "Expiry for $user set to $cur_exp."
            else
                theme_err "Failed to save the user record — the system expiry was updated but the record was not."
            fi
            pause
            ;;
        x | X) exec m-ssh ;;
        *)
            theme_err "Invalid choice."
            pause
            ;;
    esac
done
