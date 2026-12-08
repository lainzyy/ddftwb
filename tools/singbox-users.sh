#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# Shared account entry point for the CLI, Telegram bot and expiry sweep.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKEND="$SCRIPT_DIR/singbox-users.py"
[[ -f "$BACKEND" ]] || {
    echo "ERROR: singbox-users.py is missing." >&2
    exit 1
}

# Machine mode is non-interactive and reads JSON from stdin with --json.
if [[ "${1:-}" != "--interactive" ]]; then
    exec python3 "$BACKEND" "$@"
fi
shift
action="${1:-}"
proto="${2:-}"
case "$action:$proto" in
    create:anytls | trial:anytls | renew:anytls | delete:anytls | list:anytls | show:anytls | create:tuic | trial:tuic | renew:tuic | delete:tuic | list:tuic | show:tuic) ;;
    *)
        echo "ERROR: Unknown sing-box account action or protocol." >&2
        exit 1
        ;;
esac
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh "$SCRIPT_DIR/../theme.sh"; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh "$SCRIPT_DIR/../lib.sh"; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done
clear
theme_banner "${action^^} ${proto^^} USER"
echo "Core: sing-box"
echo ""
args=("$action" "$proto")
case "$action" in
    create)
        read -rp "Username       : " user || exit 1
        read -rsp "Password (empty = generate one): " AUTOVPN_SINGBOX_PASSWORD || exit 1
        echo ""
        export AUTOVPN_SINGBOX_PASSWORD
        read -rp "Expiry (days, 0 = unlimited): " days || exit 1
        args+=("$user" "$days")
        ;;
    renew | delete | show)
        result=$(python3 "$BACKEND" list "$proto" --json) || {
            echo "$result" >&2
            exit 1
        }
        mapfile -t users < <(printf '%s' "$result" | jq -r '.users[].username')
        if ((${#users[@]} == 0)); then
            echo "No $proto users found."
            pause
            exec "m-$proto"
        fi
        for index in "${!users[@]}"; do
            printf '  %s) %s\n' "$((index + 1))" "${users[$index]}"
        done
        read -rp "Number (0 to cancel): " number || exit 1
        [[ "$number" =~ ^[0-9]{1,6}$ ]] || {
            echo "ERROR: Invalid number." >&2
            exit 1
        }
        number=$((10#$number))
        ((number == 0)) && exec "m-$proto"
        ((number >= 1 && number <= ${#users[@]})) || {
            echo "ERROR: Number out of range." >&2
            exit 1
        }
        user="${users[$((number - 1))]}"
        args+=("$user")
        if [[ "$action" == renew ]]; then
            echo "Add days: 1) 7   2) 30   3) 90   4) 180   5) Custom"
            read -rp "Choice: " choice || exit 1
            case "$choice" in
                1) days=7 ;; 2) days=30 ;; 3) days=90 ;; 4) days=180 ;;
                5) read -rp "Custom days: " days || exit 1 ;;
                *)
                    echo "ERROR: Invalid choice." >&2
                    exit 1
                    ;;
            esac
            args+=("$days")
        fi
        if [[ "$action" != show ]]; then
            read -rp "$action $proto user $user? Type YES to confirm: " confirm || exit 1
            [[ "$confirm" == YES ]] || {
                echo "Cancelled."
                pause
                exec "m-$proto"
            }
        fi
        ;;
esac
python3 "$BACKEND" "${args[@]}" || exit 1
unset AUTOVPN_SINGBOX_PASSWORD
pause
exec "m-$proto"
