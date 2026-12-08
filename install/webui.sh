#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - install/webui.sh
#  Installs the Web UI (Flask) behind Nginx at /panel/.
#  Asks for the admin username/password (never writes a
#  default password). The password is stored as a werkzeug
#  hash in /etc/vpn/webui.conf (600). The service binds
#  127.0.0.1 on an internal port; Nginx proxies /panel/ to it.
# ==========================================================
set -u
umask 077
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"
installer_begin "autovpn-webui nginx" \
    /etc/autoscriptvpn/webui \
    /etc/vpn/webui.conf \
    /etc/vpn/webui-secret \
    /etc/systemd/system/autovpn-webui.service \
    /root/accounts/webui-admin-password.txt \
    /etc/nginx/conf.d/xray.conf || exit 1

step "Installing the Web UI..."
run_with_progress "Updating package lists" apt update -y || warn "apt update failed; continuing."
run_with_progress "Installing Web UI dependencies" apt install -y python3-pip python3-flask || warn "Flask package install reported an error."
# v2.54: pip differs per OS — `--break-system-packages` only exists in pip >= 23.0.1
# (it is REJECTED by the pip of Ubuntu 20.04/22.04, Debian 10/11), Ubuntu 23.04+ /
# Debian 12+ REQUIRE it (PEP 668), and Flask 3.x needs Python >= 3.8 (Debian 10 has
# 3.7). Try the variants in order and accept any Flask >= 2.
if ! python3 -c "import sys; from importlib.metadata import version; sys.exit(0 if int(version('flask').split('.')[0]) >= 2 else 1)" 2>/dev/null; then
    for _pipargs in '--break-system-packages "Flask>=3.0"' '"Flask>=3.0"' '--break-system-packages "Flask>=2.2,<3"' '"Flask>=2.2,<3"'; do
        # shellcheck disable=SC2086  # $_pipargs is a pre-built argument
        # string whose embedded quotes eval must re-parse.
        if eval run_with_progress '"Installing Flask via pip"' python3 -m pip install $_pipargs; then break; fi
    done
fi
python3 -c "import flask" 2>/dev/null || warn "Flask is not available — the Web UI cannot start without it."
python3 -c "import flask" 2>/dev/null || {
    err "Flask is not installed. Install it and re-run this script."
    exit 1
}

mkdir -p /etc/autoscriptvpn/webui /etc/vpn || exit 1
if [[ "$SCRIPT_DIR/webui" != /etc/autoscriptvpn/webui ]]; then
    cp -a "$SCRIPT_DIR/webui/." /etc/autoscriptvpn/webui/ || exit 1
fi
chmod 755 /etc/autoscriptvpn/webui/app.py /etc/autoscriptvpn/webui/telegram_bot.py 2>/dev/null || true

# ---------- admin credentials (asked, never defaulted) ----------
if [[ -f /etc/vpn/webui.conf ]]; then
    if ! grep -qE "^WEBUI_USER=.+" /etc/vpn/webui.conf ||
        ! grep -qE "^WEBUI_PASS_HASH=.+" /etc/vpn/webui.conf; then
        err "Existing Web UI credentials are incomplete. Repair webui.conf before reinstalling."
        exit 1
    fi
    chmod 600 /etc/vpn/webui.conf || exit 1
fi
if [[ ! -f /etc/vpn/webui.conf ]]; then
    WEBUI_USER="admin"
    # v2.52: validate the username — a name with spaces breaks the
    # KEY=VALUE conf file (and the panel login). Re-prompt until it
    # matches ^[A-Za-z0-9_-]{3,32}$; on EOF (read fails) keep the
    # default "admin" instead of looping.
    while true; do
        read -rp "Web UI admin username [admin]: " _u || break
        [[ -z "$_u" ]] && break
        if [[ "$_u" =~ ^[A-Za-z0-9_-]{3,32}$ ]]; then
            WEBUI_USER="$_u"
            break
        fi
        err "Invalid username — use 3-32 letters, digits, _ or - (no spaces)."
    done
    # Password: WEBUI_PASS env wins; on a terminal ask (retry until
    # non-empty); with no terminal (unattended run, stdin /dev/null)
    # generate a random one and print it. A bare prompt loop here
    # spun forever on EOF — read returns instantly with an empty
    # value and the loop never ends (v2.42: 5M+ error lines and a
    # 384 MB log in minutes, before the install was killed).
    if [[ -n "${WEBUI_PASS:-}" ]]; then
        : # env-provided password, use as-is
    elif [[ ! -t 0 ]]; then
        WEBUI_PASS="$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 16)"
        # v2.48: NEVER print the password (it lands in the install
        # log) — write it to a 600 file the admin can read instead.
        mkdir -p /root/accounts || exit 1
        printf '%s\n' "$WEBUI_PASS" >/root/accounts/webui-admin-password.txt
        chmod 600 /root/accounts/webui-admin-password.txt || exit 1
        step "No terminal for the Web UI password prompt — a random admin password was generated and saved to /root/accounts/webui-admin-password.txt (600). Change it after first login: Tools > Change Web UI password"
    else
        WEBUI_PASS=""
        while [[ -z "$WEBUI_PASS" ]]; do
            # v2.52: break out on EOF (Ctrl-D / closed stdin) — the
            # old loop never ended: read fails instantly with an
            # empty value and the loop spins forever (v2.42).
            read -rsp "Web UI admin password: " WEBUI_PASS || break
            echo "" >&2
            [[ -z "$WEBUI_PASS" ]] && err "Password must not be empty."
        done
        # No password typed (EOF above): fall back to a random one,
        # saved to a 600 file like the no-terminal path below.
        if [[ -z "$WEBUI_PASS" ]]; then
            WEBUI_PASS="$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 16)"
            mkdir -p /root/accounts || exit 1
            printf '%s\n' "$WEBUI_PASS" >/root/accounts/webui-admin-password.txt
            chmod 600 /root/accounts/webui-admin-password.txt || exit 1
            step "No password entered (input closed) — a random admin password was generated and saved to /root/accounts/webui-admin-password.txt (600). Change it after first login: Tools > Change Web UI password"
        fi
    fi
    # v2.48: pass the password via stdin, never via argv (argv is
    # visible to every user in `ps`) and never echo it.
    WEBUI_HASH=$(printf '%s' "$WEBUI_PASS" | python3 -c "
from werkzeug.security import generate_password_hash
import sys
print(generate_password_hash(sys.stdin.read()))" 2>/dev/null)
    unset WEBUI_PASS
    [[ -n "$WEBUI_HASH" ]] || {
        err "Could not hash the password."
        exit 1
    }
    cat >/etc/vpn/webui.conf <<EOF || exit 1
# 2026//ddftwb
WEBUI_USER=$WEBUI_USER
WEBUI_PASS_HASH=$WEBUI_HASH
WEBUI_PORT=18080
WEBUI_BIND=127.0.0.1
EOF
    chmod 600 /etc/vpn/webui.conf || exit 1
    step "Web UI admin user: $WEBUI_USER (change the password after first login: Tools > Change Web UI password)"
fi

# ---------- secret key ----------
if [[ ! -s /etc/vpn/webui-secret ]]; then
    python3 -c "import secrets; print(secrets.token_hex(32))" >/etc/vpn/webui-secret 2>/dev/null ||
        {
            err "Could not generate the Web UI secret key."
            exit 1
        }
    [[ -s /etc/vpn/webui-secret ]] || {
        err "Web UI secret key is empty."
        exit 1
    }
    chmod 600 /etc/vpn/webui-secret || exit 1
fi

# ---------- service ----------
cp "$SCRIPT_DIR/webui/autovpn-webui.service" /etc/systemd/system/autovpn-webui.service || exit 1
chmod 644 /etc/systemd/system/autovpn-webui.service || exit 1

# ---------- Nginx /panel/ location (TLS server block only) ----------
ensure_panel_location || exit 1

enable_service autovpn-webui || exit 1
# Verify the listener — enable_service only checks is-active,
# and a service can report active while not bound.
# v2.55 (E8): patient listener wait. Flask's first start (imports
# + app load) is slower than the old 2x2s loop on a busy first
# install — both attempts failed while the panel was healthy and
# answering seconds later. Poll without restarting: restarting a
# starting service kills its listener window and makes the check
# fail forever.
if ! verify_listener tcp 127.0.0.1 18080 30; then
    # One restart, then a short second wait, in case the first start
    # died before binding.
    systemctl restart autovpn-webui >/dev/null 2>&1 || true
    if ! verify_listener tcp 127.0.0.1 18080 10; then
        warn "Web UI is not listening on 127.0.0.1:18080 after 30s (+10s after one restart) — check 'systemctl status autovpn-webui'."
        exit 1
    fi
fi
domain="$(cat /root/domain 2>/dev/null | tr -d '[:space:]')"
ok "Web UI installed. Open https://$domain/panel/ and log in."
