# AutoVPN-Pro - Telegram Bot
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
#
# Telegram bot for AutoVPN-Pro. Python standard library ONLY
# (urllib + json, getUpdates long polling). No extra packages.
# Token and chat ID come from /etc/vpn/telegram.conf (mode 600).
# The token is never logged or printed. Only the configured CHAT_ID
# may use the bot; every other chat is ignored silently.

import json
import os
import re
import shutil
import subprocess
import sys
import time
import uuid
from datetime import date, datetime, timedelta
from urllib import request as urlrequest
from urllib.error import URLError, HTTPError

COPYRIGHT = "Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved."
PRODUCT = "AutoVPN-Pro"

TELEGRAM_CONF = "/etc/vpn/telegram.conf"
XRAY_CONFIG = "/etc/xray/config.json"
XRAY_CONFIG_BAK = "/etc/xray/config.json.bak"
DOMAIN_FILE = "/etc/xray/domain"
USERS_DIR = "/etc/vpn/users"
USAGE_DIR = "/etc/vpn/usage"
BANNER_FILE = "/etc/issue.net"
XRAY_ACCESS_LOG = "/var/log/xray/access.log"
WG_CONF = "/etc/wireguard/wg0.conf"
OPENVPN_STATUS = "/etc/openvpn/server/openvpn-status.log"
BACKUP_ZIP = "/root/backup-autovpn-pro.zip"

USERNAME_RE = re.compile(r"^[a-zA-Z0-9_-]{3,32}$")
UUID_RE = re.compile(
    r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$",
    re.IGNORECASE)

SERVICES = [
    "xray", "nginx", "ssh", "dropbear", "dropbear-ws", "stunnel-ws",
    # NOTE (v2.51): ws-dropbear / ws-stunnel intentionally not listed —
    # they are the Python fallback services, installed but not started
    # by default (the Go dropbear-ws / stunnel-ws already listen on
    # 2082/2096). Listing them showed "Offline" for services meant
    # to be off. The fallback files/units stay on disk for manual use.
    "udpgw", "udp-custom", "wg-quick@wg0", "zivpn",
    "hysteria-server", "sing-box", "juicity-server", "mita",
    "strongswan-starter",
    "openvpn-server@server", "slowdns", "slowdns2", "dns-router", "slipstream", "haproxy",
    "autovpn-webui", "autovpn-telegram",
]

XRAY_PROTOCOLS = {
    "vmess": ["vmess-ws-tls", "vmess-ws-nontls", "vmess-grpc", "vmess-mkcp"],
    "vless": ["vless-ws-tls", "vless-ws-nontls", "vless-grpc", "vless-mkcp", "vless-xhttp-h3", "vless-reality"],
    # Reality is a VLESS user: the same UUID works on every VLESS
    # inbound (WS, gRPC, mKCP, XHTTP-H3 and Reality, TCP 8443).
    "reality": ["vless-ws-tls", "vless-ws-nontls", "vless-grpc", "vless-mkcp", "vless-xhttp-h3", "vless-reality"],
    "trojan": ["trojan-ws-tls", "trojan-grpc"],
    "ssws": ["ssws-ws-tls", "ssws-ws-nontls", "ssws-grpc"],
}

POLL_TIMEOUT = 30
MAX_BACKOFF = 60

# Per-chat conversation state, kept in memory only.
# state = {"step": ..., "data": {...}, "message_id": ...}
STATES = {}


# ---------------------------------------------------------------- config

def read_kv_file(path):
    values = {}
    try:
        with open(path, "r", encoding="utf-8") as fh:
            for line in fh:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                key, value = line.split("=", 1)
                values[key.strip()] = value.strip().strip('"').strip("'")
    except FileNotFoundError:
        pass
    return values


def load_telegram_config():
    if not os.path.exists(TELEGRAM_CONF):
        sys.stderr.write(
            "Telegram config file is missing: %s. "
            "Run the AutoVPN-Pro setup to create it.\n" % TELEGRAM_CONF)
        sys.exit(1)
    cfg = read_kv_file(TELEGRAM_CONF)
    if not cfg.get("BOT_TOKEN") or not cfg.get("CHAT_ID"):
        sys.stderr.write(
            "Telegram config %s is incomplete: BOT_TOKEN and CHAT_ID "
            "are required.\n" % TELEGRAM_CONF)
        sys.exit(1)
    return cfg


TG_CFG = load_telegram_config()
TOKEN = TG_CFG["BOT_TOKEN"]
CHAT_ID = TG_CFG["CHAT_ID"]
API = "https://api.telegram.org/bot%s" % TOKEN


# ------------------------------------------------------------ telegram api

def api_call(method, payload):
    """POST to the Telegram Bot API. Returns the decoded JSON result."""
    data = json.dumps(payload).encode("utf-8")
    req = urlrequest.Request(API + "/" + method, data=data,
                             headers={"Content-Type": "application/json"})
    try:
        with urlrequest.urlopen(req, timeout=POLL_TIMEOUT + 15) as resp:
            body = json.loads(resp.read().decode("utf-8"))
    except (URLError, HTTPError, TimeoutError, json.JSONDecodeError) as exc:
        raise RuntimeError("Telegram API call %s failed: %s" % (method, exc))
    if not body.get("ok"):
        raise RuntimeError("Telegram API error on %s: %s"
                           % (method, body.get("description", "unknown")))
    return body.get("result")


def send_message(chat_id, text, reply_markup=None):
    payload = {"chat_id": chat_id, "text": text, "parse_mode": "HTML"}
    if reply_markup:
        payload["reply_markup"] = reply_markup
    return api_call("sendMessage", payload)


def edit_message(chat_id, message_id, text, reply_markup=None):
    payload = {"chat_id": chat_id, "message_id": message_id,
               "text": text, "parse_mode": "HTML"}
    if reply_markup is not None:
        payload["reply_markup"] = reply_markup
    return api_call("editMessageText", payload)


def answer_callback(callback_query_id, text=None):
    payload = {"callback_query_id": callback_query_id}
    if text:
        payload["text"] = text
    return api_call("answerCallbackQuery", payload)


def keyboard(rows):
    """rows: list of lists of (label, callback_data)."""
    return {"inline_keyboard": [
        [{"text": label, "callback_data": data} for label, data in row]
        for row in rows
    ]}


def esc(text):
    return (str(text).replace("&", "&amp;").replace("<", "&lt;")
            .replace(">", "&gt;"))


MAIN_KEYBOARD = keyboard([
    [("SSH Users", "menu:ssh"), ("V2Ray Users", "menu:v2ray")],
    [("Services", "menu:services"), ("Online Users", "menu:online")],
    [("Usage", "menu:usage"), ("Tools", "menu:tools")],
    [("Refresh", "menu:main")],
])

BACK_KEYBOARD = keyboard([[("Back", "menu:main")]])


def main_menu_text():
    return ("<b>%s</b>\n\n"
            "Choose an option below.\n\n%s"
            % (esc(PRODUCT), esc(COPYRIGHT)))


# -------------------------------------------------------------- shell out

def run_cmd(args, timeout=30):
    try:
        proc = subprocess.run(args, capture_output=True, text=True,
                              timeout=timeout)
        return proc.returncode, proc.stdout, proc.stderr
    except (subprocess.TimeoutExpired, FileNotFoundError, OSError) as exc:
        return 1, "", str(exc)


def service_status(unit):
    _rc, out, _ = run_cmd(["systemctl", "is-active", unit])
    return out.strip() or "unknown"


def service_action(unit, action):
    if unit not in SERVICES or action not in ("start", "stop", "restart",
                                              "enable", "disable"):
        return False, "Unknown service or action."
    rc, out, err = run_cmd(["systemctl", action, unit], timeout=60)
    if rc == 0:
        return True, "Service %s: %s succeeded." % (unit, action)
    return False, "Service %s: %s failed: %s" % (unit, action, (err or out).strip())


def load_xray_config():
    with open(XRAY_CONFIG, "r", encoding="utf-8") as fh:
        return json.load(fh)


def validate_xray_config():
    rc, out, err = run_cmd(["xray", "-test", "-config", XRAY_CONFIG], timeout=30)
    if rc == 0:
        return True, "Xray config is valid."
    return False, "Xray config test failed: %s" % (err or out).strip()


def save_xray_config(cfg):
    if not os.path.exists(XRAY_CONFIG):
        return False, "Xray config not found: %s" % XRAY_CONFIG
    shutil.copy2(XRAY_CONFIG, XRAY_CONFIG_BAK)
    try:
        with open(XRAY_CONFIG, "w", encoding="utf-8") as fh:
            json.dump(cfg, fh, indent=2)
            fh.write("\n")
    except OSError as exc:
        return False, "Could not write Xray config: %s" % exc
    ok, msg = validate_xray_config()
    if not ok:
        try:
            shutil.copy2(XRAY_CONFIG_BAK, XRAY_CONFIG)
        except OSError:
            pass
        return False, "%s The previous config was restored." % msg
    run_cmd(["systemctl", "restart", "xray"], timeout=60)
    return True, "Xray config updated and xray restarted."


def load_user_records():
    records = {}
    if not os.path.isdir(USERS_DIR):
        return records
    for name in sorted(os.listdir(USERS_DIR)):
        if not name.endswith(".json"):
            continue
        try:
            with open(os.path.join(USERS_DIR, name), "r", encoding="utf-8") as fh:
                rec = json.load(fh)
            if isinstance(rec, dict) and rec.get("username"):
                records[rec["username"]] = rec
        except (OSError, ValueError):
            continue
    return records


def save_user_record(rec):
    os.makedirs(USERS_DIR, exist_ok=True)
    path = os.path.join(USERS_DIR, "%s.json" % rec["username"])
    with open(path, "w", encoding="utf-8") as fh:
        json.dump(rec, fh, indent=2)
        fh.write("\n")


def delete_user_record(username):
    path = os.path.join(USERS_DIR, "%s.json" % username)
    if os.path.exists(path):
        os.remove(path)


def expiry_from_days(days):
    if days <= 0:
        return "unlimited"
    return (date.today() + timedelta(days=days)).isoformat()


def _ssh_expiry_args(days):
    """useradd -e args for a bot SSH account (mirrors addssh.sh)."""
    expiry = expiry_from_days(days)
    return ["-e", expiry] if expiry != "unlimited" else []


def create_ssh_fallback(username, password, days):
    """Create the system SSH account directly (bot fallback when the
    CLI helper is absent). Mirrors ssh/addssh.sh: /bin/bash shell
    (/bin/false is not in /etc/shells, so Dropbear refuses the login),
    useradd -e expiry, and the VPNACCT iptables accounting rule so
    usage is actually measured (v2.47). Returns (ok, error)."""
    rc, _, err = run_cmd(["useradd", "-m", "-s", "/bin/bash"]
                         + _ssh_expiry_args(days) + [username])
    if rc != 0:
        return False, err.strip()
    proc = subprocess.run(["chpasswd"], input="%s:%s" % (username, password),
                          capture_output=True, text=True)
    if proc.returncode != 0:
        return False, "password could not be set"
    rc, out, _ = run_cmd(["id", "-u", username])
    if rc == 0 and out.strip().isdigit():
        uid = out.strip()
        rc, _, _ = run_cmd(["iptables", "-C", "OUTPUT", "-j", "VPNACCT"])
        if rc != 0:
            run_cmd(["iptables", "-A", "OUTPUT", "-j", "VPNACCT"])
        rc, _, _ = run_cmd(["iptables", "-C", "VPNACCT", "-m", "owner",
                            "--uid-owner", uid, "-j", "RETURN"])
        if rc != 0:
            run_cmd(["iptables", "-A", "VPNACCT", "-m", "owner",
                     "--uid-owner", uid, "-j", "RETURN"])
        run_cmd(["netfilter-persistent", "save"])
    try:
        os.makedirs("/root/accounts", exist_ok=True)
        with open("/root/accounts/%s.txt" % username, "w", encoding="utf-8") as fh:
            fh.write("SSH ACCOUNT\nUsername: %s\nExpired: %s\n" % (username, expiry_from_days(days)))
    except OSError:
        pass
    return True, ""


def delete_ssh_fallback(username):
    """Mirror ssh/delssh.sh when the CLI helper is absent: kill
    sessions, remove the VPNACCT rule (+ save), remove the system
    user, the account file and the usage file (v2.47)."""
    rc, out, _ = run_cmd(["id", "-u", username])
    uid = out.strip() if rc == 0 else ""
    run_cmd(["pkill", "-u", username])
    if uid.isdigit():
        run_cmd(["iptables", "-D", "VPNACCT", "-m", "owner",
                 "--uid-owner", uid, "-j", "RETURN"])
        run_cmd(["netfilter-persistent", "save"])
    # v2.48: check the result — True only when the system user
    # is actually gone; the caller deletes the record on success.
    run_cmd(["userdel", "-r", username])
    rc, _, _ = run_cmd(["id", "-u", username])
    if rc == 0:
        return False
    for path in ("/root/accounts/%s.txt" % username,
                 "/etc/vpn/usage/%s.json" % username,
                 "/etc/vpn/users/%s.trial" % username):
        try:
            os.remove(path)
        except OSError:
            pass
    return True


def find_cli_tool(name):
    for base in ("/etc/autoscriptvpn/ssh", "/etc/autoscriptvpn/tools",
                 "/etc/autoscriptvpn/xray", "/etc/autoscriptvpn/wg",
                 "/etc/autoscriptvpn/udp"):
        path = os.path.join(base, name)
        if os.path.isfile(path):
            return path
    return None


def run_cli_tool(name, args, timeout=60):
    path = find_cli_tool(name)
    if not path:
        return False, False, ""
    rc, out, err = run_cmd(["bash", path] + [str(a) for a in args], timeout=timeout)
    return True, rc == 0, (out + err).strip()


# ------------------------------------------------------- online counting
# Real counting only, per CONTRACT.md. Never invent a number.

def online_ssh():
    rc, out, _ = run_cmd(["who"])
    users = {}
    if rc == 0:
        for line in out.splitlines():
            parts = line.split()
            if parts:
                users[parts[0]] = users.get(parts[0], 0) + 1
    return users


def online_xray(minutes=15):
    users = {}
    cutoff = time.time() - minutes * 60
    try:
        with open(XRAY_ACCESS_LOG, "r", encoding="utf-8", errors="ignore") as fh:
            for line in fh:
                match = re.match(r"^(\d{4})/(\d{2})/(\d{2}) (\d{2}):(\d{2}):(\d{2})", line)
                if not match:
                    continue
                try:
                    ts = datetime(*[int(g) for g in match.groups()]).timestamp()
                except ValueError:
                    continue
                if ts < cutoff:
                    continue
                email_match = re.search(r"\[([^ ]+) >> ", line)
                if email_match:
                    email = email_match.group(1)
                    users[email] = users.get(email, 0) + 1
    except FileNotFoundError:
        pass
    return users


def online_wireguard():
    key_to_user = {}
    try:
        with open(WG_CONF, "r", encoding="utf-8") as fh:
            # v2.48: the "# name" comment comes BEFORE its [Peer]
            # block, so it is the NEXT PublicKey's name (same
            # off-by-one fix as webui/app.py).
            pending_name = None
            for line in fh:
                line = line.strip()
                if line.startswith("#"):
                    name = line.lstrip("#").strip()
                    if name:
                        pending_name = name
                elif line.startswith("PublicKey"):
                    key = line.split("=", 1)[1].strip()
                    if pending_name and key:
                        key_to_user[key] = pending_name
                    pending_name = None
    except FileNotFoundError:
        pass
    users = {}
    rc, out, _ = run_cmd(["wg", "show", "wg0", "latest-handshakes"])
    if rc == 0:
        now = int(time.time())
        for line in out.splitlines():
            parts = line.split()
            if len(parts) != 2:
                continue
            try:
                ts = int(parts[1])
            except ValueError:
                continue
            if ts and now - ts < 180:
                users[key_to_user.get(parts[0], parts[0])] = 1
    return users


def online_openvpn():
    users = {}
    try:
        with open(OPENVPN_STATUS, "r", encoding="utf-8", errors="ignore") as fh:
            for line in fh:
                if line.startswith("CLIENT_LIST"):
                    parts = line.strip().split(",")
                    if len(parts) >= 2 and parts[1]:
                        users[parts[1]] = users.get(parts[1], 0) + 1
    except FileNotFoundError:
        pass
    return users


def online_text():
    ssh = online_ssh()
    xray = online_xray()
    wg = online_wireguard()
    ovpn = online_openvpn()
    total = len(set(ssh) | set(xray) | set(wg) | set(ovpn))

    def fmt(users):
        if not users:
            return "none"
        return ", ".join("%s (%d)" % (u, c) for u, c in sorted(users.items()))

    lines = [
        "<b>Online Users</b>",
        "",
        "Total online: <b>%d</b>" % total,
        "",
        "SSH (%d): %s" % (len(ssh), fmt(ssh)),
        "Xray (%d): %s" % (len(xray), fmt(xray)),
        "  Note: Xray counts users with traffic in the last 15 minutes.",
        "WireGuard (%d): %s" % (len(wg), fmt(wg)),
        "OpenVPN (%d): %s" % (len(ovpn), fmt(ovpn)),
        "ZiVPN / UDP Custom / BadVPN / SlowDNS: - (No per-user session data)",
    ]
    return "\n".join(lines)


def load_usage():
    """Load {username: {"used_bytes": int, "available": bool}} from
    /etc/vpn/usage/*.json (mirrors webui/app.py). "available" is
    False when the user's protocol has no per-user counter (see
    tools/usage-collect.sh) — those users show n/a, never a false
    0.00 GB. Files written before v2.49 have no "usage_available"
    key; they are treated as available."""
    usage = {}
    if not os.path.isdir(USAGE_DIR):
        return usage
    for name in sorted(os.listdir(USAGE_DIR)):
        if not name.endswith(".json"):
            continue
        try:
            with open(os.path.join(USAGE_DIR, name), "r", encoding="utf-8") as fh:
                data = json.load(fh)
            if isinstance(data, dict) and data.get("username"):
                usage[data["username"]] = {
                    "used_bytes": int(data.get("used_bytes") or 0),
                    "available": data.get("usage_available", True),
                }
        except (OSError, ValueError, TypeError):
            continue
    return usage


def usage_text():
    """Per-user GB used / GB limit, for every protocol. Measured by
    real counters only (Xray stats API incl. Reality, iptables for
    SSH, Hysteria2 Traffic Stats API, Mieru metrics, IKEv2 CHILD_SA
    counters). Protocols with no per-user counter (anytls, tuic,
    juicity, zivpn) show n/a instead of a false 0.00 GB."""
    usage = load_usage()
    records = load_user_records()
    lines = ["<b>Usage Monitoring</b>", "",
             "GB used is measured by real counters, collected every 5 minutes.",
             "Protocols without a per-user counter show n/a.", ""]
    if not records:
        lines.append("No users yet.")
        return "\n".join(lines)
    for username in sorted(records):
        rec = records[username]
        proto = rec.get("protocol", "?")
        try:
            limit = int(rec.get("data_limit_gb") or 0)
        except (TypeError, ValueError):
            limit = 0
        entry = usage.get(username)
        if proto in ("ssh", "vmess", "vless", "trojan", "ssws", "reality"):
            available = True
        elif entry is not None:
            available = bool(entry.get("available", False))
        else:
            available = False
        if available:
            used_gb = (entry.get("used_bytes", 0) if entry else 0) / 1073741824.0
            limit_s = ("%d GB" % limit) if limit > 0 else "Unlimited"
            status = "LIMIT REACHED" if limit > 0 and used_gb >= limit else "OK"
            lines.append("- %s (%s): %.2f GB used / %s [%s]"
                         % (esc(username), esc(proto), used_gb, limit_s, status))
        else:
            lines.append("- %s (%s): n/a (no per-user counter)"
                         % (esc(username), esc(proto)))
    return "\n".join(lines)


def usage_menu(chat_id, message_id):
    edit_message(chat_id, message_id, usage_text(), BACK_KEYBOARD)


# ------------------------------------------------------------ menu screens

def show_main(chat_id, message_id=None):
    STATES.pop(chat_id, None)
    if message_id:
        edit_message(chat_id, message_id, main_menu_text(), MAIN_KEYBOARD)
    else:
        send_message(chat_id, main_menu_text(), MAIN_KEYBOARD)


def show_error(chat_id, message_id, text, retry_data):
    kb = keyboard([
        [("Retry", retry_data)],
        [("Back", "menu:main")],
    ])
    edit_message(chat_id, message_id,
                 "<b>Error</b>\n\n%s\n\n%s" % (esc(text), esc(COPYRIGHT)), kb)


def working(chat_id, message_id, text="Working..."):
    edit_message(chat_id, message_id, esc(text))


def ssh_menu(chat_id, message_id):
    records = load_user_records()
    ssh_users = [r for r in records.values() if r.get("protocol") == "ssh"]
    lines = ["<b>SSH Users</b>", ""]
    if not ssh_users:
        lines.append("No SSH users yet.")
    for rec in sorted(ssh_users, key=lambda r: r["username"]):
        lines.append("- %s (expires: %s, data: %s GB, max connections: %s)"
                     % (esc(rec["username"]), esc(rec.get("expiry", "-")),
                        esc(rec.get("data_limit_gb", 0) or "Unlimited"),
                        esc(rec.get("conn_limit", 0) or "Unlimited")))
    kb = keyboard([
        [("Create SSH User", "ssh:create")],
        [("Delete SSH User", "ssh:del_list"), ("Renew SSH User", "ssh:renew_list")],
        [("Back", "menu:main")],
    ])
    edit_message(chat_id, message_id, "\n".join(lines), kb)


def v2ray_menu(chat_id, message_id):
    records = load_user_records()
    v2ray = [r for r in records.values()
             if r.get("protocol") in XRAY_PROTOCOLS]
    lines = ["<b>V2Ray Users</b>", ""]
    if not v2ray:
        lines.append("No V2Ray users yet.")
    for rec in sorted(v2ray, key=lambda r: r["username"]):
        lines.append("- %s (%s, expires: %s)"
                     % (esc(rec["username"]), esc(rec.get("protocol", "")),
                        esc(rec.get("expiry", "-"))))
    kb = keyboard([
        [("Create V2Ray User", "v2ray:create_proto")],
        [("Delete User", "v2ray:del_list"), ("Renew User", "v2ray:renew_list")],
        [("Edit UUID", "v2ray:uuid_list")],
        [("Back", "menu:main")],
    ])
    edit_message(chat_id, message_id, "\n".join(lines), kb)


def services_menu(chat_id, message_id):
    lines = ["<b>Services</b>", ""]
    rows = []
    for unit in SERVICES:
        state = service_status(unit)
        icon = "ON" if state == "active" else "OFF"
        lines.append("%s %s: %s" % (icon, esc(unit), esc(state)))
        rows.append([(unit, "svc:pick:%s" % unit)])
    rows.append([("Back", "menu:main")])
    edit_message(chat_id, message_id, "\n".join(lines), keyboard(rows))


def service_detail(chat_id, message_id, unit):
    state = service_status(unit)
    text = ("<b>Service: %s</b>\n\nStatus: %s\n\n%s"
            % (esc(unit), esc(state), esc(COPYRIGHT)))
    kb = keyboard([
        [("Start", "svc:start:%s" % unit), ("Stop", "svc:stop:%s" % unit)],
        [("Restart", "svc:restart:%s" % unit)],
        [("Enable", "svc:enable:%s" % unit), ("Disable", "svc:disable:%s" % unit)],
        [("Back", "menu:services")],
    ])
    edit_message(chat_id, message_id, text, kb)


def online_menu(chat_id, message_id):
    edit_message(chat_id, message_id, online_text(), keyboard([
        [("Refresh", "menu:online")],
        [("Back", "menu:main")],
    ]))


def tools_menu(chat_id, message_id):
    domain = "-"
    try:
        with open(DOMAIN_FILE, "r", encoding="utf-8") as fh:
            domain = fh.read().strip() or "-"
    except FileNotFoundError:
        pass
    banner = ""
    try:
        with open(BANNER_FILE, "r", encoding="utf-8") as fh:
            banner = fh.read().strip()
    except FileNotFoundError:
        pass
    text = ("<b>Tools</b>\n\nDomain: %s\n\nSSH banner:\n%s"
            % (esc(domain), esc(banner) if banner else "(empty)"))
    kb = keyboard([
        [("Change Domain", "tool:domain"), ("Backup", "tool:backup")],
        [("View Banner", "tool:banner")],
        [("Back", "menu:main")],
    ])
    edit_message(chat_id, message_id, text, kb)


def user_pick_list(chat_id, message_id, title, action_prefix, records):
    """Show a list of users as buttons for a follow-up action."""
    if not records:
        edit_message(chat_id, message_id,
                     "<b>%s</b>\n\nNo users found." % esc(title),
                     BACK_KEYBOARD)
        return
    rows = []
    for rec in sorted(records, key=lambda r: r["username"]):
        rows.append([(rec["username"],
                      "%s:%s" % (action_prefix, rec["username"]))])
    rows.append([("Back", "menu:main")])
    edit_message(chat_id, message_id, "<b>%s</b>\n\nPick a user:"
                 % esc(title), keyboard(rows))


def ask_confirm(chat_id, message_id, text, confirm_data):
    kb = keyboard([
        [("Confirm", confirm_data), ("Cancel", "menu:main")],
    ])
    edit_message(chat_id, message_id, text, kb)


# ------------------------------------------------------- create-user flow

def start_create(chat_id, message_id, kind):
    """kind: 'ssh' or 'v2ray'. For v2ray, first pick the protocol."""
    STATES[chat_id] = {"step": "protocol" if kind == "v2ray" else "username",
                       "data": {"kind": kind}, "message_id": message_id}
    if kind == "v2ray":
        kb = keyboard([
            [("VMess", "create:proto:vmess"), ("VLESS", "create:proto:vless")],
            [("Trojan", "create:proto:trojan"), ("Shadowsocks", "create:proto:ssws")],
            [("Cancel", "menu:main")],
        ])
        edit_message(chat_id, message_id, "<b>Create V2Ray User</b>\n\nPick a protocol:", kb)
    else:
        edit_message(chat_id, message_id,
                     "<b>Create SSH User</b>\n\nSend the username (3-32 letters, digits, _ or -):",
                     keyboard([[("Cancel", "menu:main")]]))


def handle_create_step(chat_id, message_id, text):
    """Advance the multi-step create flow with a free-text reply."""
    state = STATES.get(chat_id)
    if not state:
        return False
    step = state["step"]
    data = state["data"]
    text = text.strip()

    if step == "username":
        if not USERNAME_RE.match(text):
            edit_message(chat_id, message_id,
                         "Invalid username. Use 3-32 letters, digits, _ or -. Send it again:",
                         keyboard([[("Cancel", "menu:main")]]))
            return True
        if text in load_user_records():
            edit_message(chat_id, message_id,
                         "User %s already exists. Send a different username:"
                         % esc(text), keyboard([[("Cancel", "menu:main")]]))
            return True
        data["username"] = text
        state["step"] = "days"
        edit_message(chat_id, message_id,
                     "Username: %s\n\nSend the validity in days (0 = unlimited):"
                     % esc(text), keyboard([[("Cancel", "menu:main")]]))
        return True

    if step == "days":
        try:
            days = int(text)
            if days < 0 or days > 3650:
                raise ValueError
        except ValueError:
            edit_message(chat_id, message_id,
                         "Days must be a number from 0 to 3650. Send it again:",
                         keyboard([[("Cancel", "menu:main")]]))
            return True
        data["days"] = days
        state["step"] = "data_gb"
        edit_message(chat_id, message_id,
                     "Send the data limit in GB (0 = Unlimited):",
                     keyboard([[("Cancel", "menu:main")]]))
        return True

    if step == "data_gb":
        try:
            data_gb = int(text)
            if data_gb < 0:
                raise ValueError
        except ValueError:
            edit_message(chat_id, message_id,
                         "Data limit must be a number of GB, or 0 for Unlimited. Send it again:",
                         keyboard([[("Cancel", "menu:main")]]))
            return True
        data["data_gb"] = data_gb
        state["step"] = "conn_limit"
        edit_message(chat_id, message_id,
                     "Send the max connections (0 = Unlimited):",
                     keyboard([[("Cancel", "menu:main")]]))
        return True

    if step == "conn_limit":
        try:
            conn_limit = int(text)
            if conn_limit < 0:
                raise ValueError
        except ValueError:
            edit_message(chat_id, message_id,
                         "Max connections must be a number, or 0 for Unlimited. Send it again:",
                         keyboard([[("Cancel", "menu:main")]]))
            return True
        data["conn_limit"] = conn_limit
        state["step"] = "confirm"
        summary = ("<b>Confirm new user</b>\n\n"
                   "Protocol: %s\nUsername: %s\nDays: %s\n"
                   "Data limit: %s GB\nMax connections: %s"
                   % (esc(data.get("protocol", "ssh")),
                      esc(data["username"]),
                      esc(data["days"] if data["days"] else "Unlimited"),
                      esc(data["data_gb"] if data["data_gb"] else "Unlimited"),
                      esc(data["conn_limit"] if data["conn_limit"] else "Unlimited")))
        kb = keyboard([
            [("Confirm", "create:confirm"), ("Cancel", "menu:main")],
        ])
        edit_message(chat_id, message_id, summary, kb)
        return True

    if step == "new_uuid":
        if not UUID_RE.match(text):
            edit_message(chat_id, message_id,
                         "Invalid UUID format. Expected xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx. Send it again:",
                         keyboard([[("Cancel", "menu:main")]]))
            return True
        data["new_uuid"] = text
        state["step"] = "uuid_confirm"
        kb = keyboard([
            [("Confirm", "uuid:confirm"), ("Cancel", "menu:main")],
        ])
        edit_message(chat_id, message_id,
                     "<b>Confirm UUID change</b>\n\nUser: %s\nOld UUID: %s\nNew UUID: %s"
                     % (esc(data["username"]), esc(data.get("old_uuid") or "-"),
                        esc(text)), kb)
        return True

    if step == "renew_days":
        try:
            days = int(text)
            if days <= 0 or days > 3650:
                raise ValueError
        except ValueError:
            edit_message(chat_id, message_id,
                         "Days must be a number from 1 to 3650. Send it again:",
                         keyboard([[("Cancel", "menu:main")]]))
            return True
        data["days"] = days
        records = load_user_records()
        rec = records.get(data["username"])
        if not rec:
            show_error(chat_id, message_id, "User not found.", "menu:main")
            STATES.pop(chat_id, None)
            return True
        if rec.get("expiry") == "unlimited":
            rec["expiry"] = expiry_from_days(days)
        else:
            # v2.48: a malformed expiry in the record used to crash
            # the renew flow (strptime ValueError) — fall back to
            # today, exactly like the panel's renew_user().
            try:
                base = datetime.strptime(rec["expiry"], "%Y-%m-%d").date()
            except (ValueError, TypeError):
                base = date.today()
            rec["expiry"] = (max(base, date.today())
                             + timedelta(days=days)).isoformat()
        save_user_record(rec)
        STATES.pop(chat_id, None)
        edit_message(chat_id, message_id,
                     "User %s renewed. New expiry: %s."
                     % (esc(data["username"]), esc(rec["expiry"])),
                     BACK_KEYBOARD)
        return True

    if step == "domain":
        if not re.match(r"^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$",
                        text.lower()):
            edit_message(chat_id, message_id,
                         "Invalid domain name. Send it again:",
                         keyboard([[("Cancel", "menu:main")]]))
            return True
        domain = text.lower()
        try:
            with open(DOMAIN_FILE, "w", encoding="utf-8") as fh:
                fh.write(domain + "\n")
            # v2.48: keep /root/domain in sync (installers read it)
            with open("/root/domain", "w", encoding="utf-8") as fh:
                fh.write(domain + "\n")
        except OSError as exc:
            show_error(chat_id, message_id, "Could not write the domain file: %s" % exc,
                       "menu:tools")
            STATES.pop(chat_id, None)
            return True
        # v2.48: trigger a certificate renewal for the new domain.
        _found, _ok, _out = run_cli_tool("cert-renew.sh", [domain])
        service_action("xray", "restart")
        service_action("nginx", "restart")
        STATES.pop(chat_id, None)
        if _found and _ok:
            note = "Domain changed to %s. Certificate renewed; Xray and Nginx restarted."
        elif _found:
            note = ("Domain changed to %s, but the certificate renewal failed. "
                    "Run Tools > Renew Certificate.")
        else:
            note = "Domain changed to %s. Xray and Nginx restarted (cert-renew.sh not found)."
        edit_message(chat_id, message_id, note % esc(domain), BACK_KEYBOARD)
        return True

    return False


def finish_create(chat_id, message_id):
    """Run the confirmed create action."""
    state = STATES.pop(chat_id, None)
    if not state:
        return
    data = state["data"]
    working(chat_id, message_id)
    username = data["username"]
    days = data.get("days", 0)
    data_gb = data.get("data_gb", 0)
    conn_limit = data.get("conn_limit", 0)

    # One username, one protocol (v2.47): refuse a name already used
    # by another protocol's record.
    _records = load_user_records()
    if username in _records and _records[username].get("protocol") not in (None, data.get("protocol", data["kind"])):
        show_error(chat_id, message_id,
                   "User %s already exists as a %s user." % (username, _records[username].get("protocol")),
                   "menu:main")
        return
    if data["kind"] == "ssh":
        password = str(uuid.uuid4())[:12]
        found, ok, out = run_cli_tool("add-ssh.sh",
                                      [username, password, days, data_gb, conn_limit])
        if found and not ok:
            show_error(chat_id, message_id,
                       "Could not create SSH user %s: %s" % (username, out),
                       "menu:ssh")
            return
        if not found:
            ok, err = create_ssh_fallback(username, password, days)
            if not ok:
                show_error(chat_id, message_id,
                           "Could not create SSH user %s: %s" % (username, err),
                           "menu:ssh")
                return
        save_user_record({
            "username": username, "protocol": "ssh", "uuid": "",
            "expiry": expiry_from_days(days),
            "data_limit_gb": data_gb, "conn_limit": conn_limit,
            "created": date.today().isoformat(),
        })
        edit_message(chat_id, message_id,
                     "<b>SSH user created</b>\n\nUsername: %s\nPassword: %s\n"
                     "Expires: %s\nData limit: %s GB\nMax connections: %s"
                     % (esc(username), esc(password),
                        esc(expiry_from_days(days)),
                        esc(data_gb if data_gb else "Unlimited"),
                        esc(conn_limit if conn_limit else "Unlimited")),
                     BACK_KEYBOARD)
        return

    # V2Ray user
    protocol = data["protocol"]
    new_uuid = str(uuid.uuid4())
    try:
        cfg = load_xray_config()
    except (OSError, ValueError) as exc:
        show_error(chat_id, message_id, "Could not read Xray config: %s" % exc,
                   "menu:v2ray")
        return
    for tag in XRAY_PROTOCOLS[protocol]:
        for inbound in cfg.get("inbounds", []):
            if inbound.get("tag") == tag:
                settings = inbound.setdefault("settings", {})
                clients = settings.setdefault("clients", [])
                field = "id" if protocol in ("vmess", "vless", "reality") else "password"
                # Shadowsocks clients must carry their own "method":
                # Xray does not inherit the inbound-level method for
                # clients in the array, so a client without one makes
                # `xray -test` fail with "unsupported cipher method: ".
                if protocol == "ssws":
                    clients.append({"password": new_uuid, "email": username,
                                    "method": settings.get("method", "aes-128-gcm")})
                else:
                    clients.append({field: new_uuid, "email": username})
    ok, msg = save_xray_config(cfg)
    if not ok:
        show_error(chat_id, message_id, msg, "menu:v2ray")
        return
    save_user_record({
        "username": username, "protocol": protocol, "uuid": new_uuid,
        "expiry": expiry_from_days(days),
        "data_limit_gb": data_gb, "conn_limit": conn_limit,
        "created": date.today().isoformat(),
    })
    edit_message(chat_id, message_id,
                 "<b>V2Ray user created</b>\n\nProtocol: %s\nUsername: %s\n"
                 "UUID: %s\nExpires: %s"
                 % (esc(protocol), esc(username), esc(new_uuid),
                    esc(expiry_from_days(days))),
                 BACK_KEYBOARD)


# ------------------------------------------------------------ user actions

def delete_user(chat_id, message_id, username):
    records = load_user_records()
    rec = records.get(username)
    if not rec:
        show_error(chat_id, message_id, "User %s not found." % username, "menu:main")
        return
    working(chat_id, message_id)
    if rec.get("protocol") == "ssh":
        found, ok, out = run_cli_tool("del-ssh.sh", [username])
        if found and not ok:
            show_error(chat_id, message_id,
                       "Could not delete SSH user %s: %s" % (username, out),
                       "menu:ssh")
            return
        if not found:
            if not delete_ssh_fallback(username):
                show_error(chat_id, message_id,
                           "Could not delete SSH user %s: userdel failed." % username,
                           "menu:ssh")
                return
        delete_user_record(username)
        edit_message(chat_id, message_id, "SSH user %s deleted." % esc(username),
                     BACK_KEYBOARD)
        return
    try:
        cfg = load_xray_config()
    except (OSError, ValueError) as exc:
        show_error(chat_id, message_id, "Could not read Xray config: %s" % exc,
                   "menu:v2ray")
        return
    removed = False
    for inbound in cfg.get("inbounds", []):
        clients = inbound.get("settings", {}).get("clients", [])
        kept = [c for c in clients if c.get("email") != username]
        if len(kept) != len(clients):
            inbound["settings"]["clients"] = kept
            removed = True
    if not removed:
        show_error(chat_id, message_id,
                   "User %s was not found in the Xray config." % username,
                   "menu:v2ray")
        return
    ok, msg = save_xray_config(cfg)
    if not ok:
        show_error(chat_id, message_id, msg, "menu:v2ray")
        return
    delete_user_record(username)
    edit_message(chat_id, message_id, "User %s deleted." % esc(username),
                 BACK_KEYBOARD)


def finish_uuid_edit(chat_id, message_id):
    state = STATES.pop(chat_id, None)
    if not state:
        return
    data = state["data"]
    username = data["username"]
    protocol = data["protocol"]
    new_uuid = data["new_uuid"]
    working(chat_id, message_id)
    try:
        cfg = load_xray_config()
    except (OSError, ValueError) as exc:
        show_error(chat_id, message_id, "Could not read Xray config: %s" % exc,
                   "menu:v2ray")
        return
    updated = 0
    for inbound in cfg.get("inbounds", []):
        if inbound.get("tag") not in XRAY_PROTOCOLS[protocol]:
            continue
        for client in inbound.get("settings", {}).get("clients", []):
            if client.get("email") == username:
                field = "id" if protocol in ("vmess", "vless", "reality") else "password"
                client[field] = new_uuid
                updated += 1
    if updated == 0:
        show_error(chat_id, message_id,
                   "User %s was not found in any %s inbound." % (username, protocol),
                   "menu:v2ray")
        return
    ok, msg = save_xray_config(cfg)
    if not ok:
        show_error(chat_id, message_id, msg, "menu:v2ray")
        return
    records = load_user_records()
    rec = records.get(username)
    if rec:
        rec["uuid"] = new_uuid
        save_user_record(rec)
    edit_message(chat_id, message_id,
                 "UUID for %s updated in %d inbound(s).\nOld: %s\nNew: %s"
                 % (esc(username), updated, esc(data.get("old_uuid") or "-"),
                    esc(new_uuid)),
                 BACK_KEYBOARD)


def do_backup(chat_id, message_id):
    working(chat_id, message_id)
    # v2.48: verify the source dirs first, like the panel's backup()
    # does — the old version zipped silently past a missing dir.
    for target in ("/etc/xray", "/etc/vpn", "/etc/wireguard"):
        if not os.path.exists(target):
            show_error(chat_id, message_id,
                       "Backup failed: %s does not exist." % target,
                       "menu:tools")
            return
    try:
        import zipfile
        if os.path.exists(BACKUP_ZIP):
            os.remove(BACKUP_ZIP)
        with zipfile.ZipFile(BACKUP_ZIP, "w", zipfile.ZIP_DEFLATED) as zf:
            for target in ("/etc/xray", "/etc/vpn", "/etc/wireguard"):
                for root, _dirs, files in os.walk(target):
                    for fname in files:
                        fpath = os.path.join(root, fname)
                        zf.write(fpath, os.path.relpath(fpath, "/"))
    except Exception as exc:  # noqa: BLE001 - report any archive failure
        show_error(chat_id, message_id, "Backup failed: %s" % exc, "menu:tools")
        return
    edit_message(chat_id, message_id, "Backup created: %s" % esc(BACKUP_ZIP),
                 BACK_KEYBOARD)


# ------------------------------------------------------------ update loop

def handle_callback(query):
    chat_id = str(query["message"]["chat"]["id"])
    message_id = query["message"]["message_id"]
    data = query.get("data", "")
    answer_callback(query["id"])
    parts = data.split(":")
    action = parts[0]

    if action == "menu":
        target = parts[1] if len(parts) > 1 else "main"
        if target == "main":
            show_main(chat_id, message_id)
        elif target == "ssh":
            ssh_menu(chat_id, message_id)
        elif target == "v2ray":
            v2ray_menu(chat_id, message_id)
        elif target == "services":
            services_menu(chat_id, message_id)
        elif target == "online":
            online_menu(chat_id, message_id)
        elif target == "usage":
            usage_menu(chat_id, message_id)
        elif target == "tools":
            tools_menu(chat_id, message_id)
        return

    if action == "ssh" and len(parts) > 1:
        sub = parts[1]
        records = load_user_records()
        ssh_users = [r for r in records.values() if r.get("protocol") == "ssh"]
        if sub == "create":
            start_create(chat_id, message_id, "ssh")
        elif sub == "del_list":
            user_pick_list(chat_id, message_id, "Delete SSH User",
                           "ssh:del_pick", ssh_users)
        elif sub == "renew_list":
            user_pick_list(chat_id, message_id, "Renew SSH User",
                           "ssh:renew_pick", ssh_users)
        elif sub == "del_pick" and len(parts) > 2:
            username = parts[2]
            ask_confirm(chat_id, message_id,
                        "Delete SSH user <b>%s</b>? This cannot be undone."
                        % esc(username), "ssh:del_confirm:%s" % username)
        elif sub == "del_confirm" and len(parts) > 2:
            delete_user(chat_id, message_id, parts[2])
        elif sub == "renew_pick" and len(parts) > 2:
            STATES[chat_id] = {"step": "renew_days",
                               "data": {"username": parts[2]},
                               "message_id": message_id}
            edit_message(chat_id, message_id,
                         "Send the number of days to add for <b>%s</b>:"
                         % esc(parts[2]), keyboard([[("Cancel", "menu:main")]]))
        return

    if action == "v2ray" and len(parts) > 1:
        sub = parts[1]
        records = load_user_records()
        v2ray = [r for r in records.values()
                 if r.get("protocol") in XRAY_PROTOCOLS]
        if sub == "create_proto":
            start_create(chat_id, message_id, "v2ray")
        elif sub == "del_list":
            user_pick_list(chat_id, message_id, "Delete V2Ray User",
                           "v2ray:del_pick", v2ray)
        elif sub == "renew_list":
            user_pick_list(chat_id, message_id, "Renew V2Ray User",
                           "v2ray:renew_pick", v2ray)
        elif sub == "uuid_list":
            user_pick_list(chat_id, message_id, "Edit UUID",
                           "v2ray:uuid_pick", v2ray)
        elif sub == "del_pick" and len(parts) > 2:
            username = parts[2]
            ask_confirm(chat_id, message_id,
                        "Delete V2Ray user <b>%s</b>? This cannot be undone."
                        % esc(username), "v2ray:del_confirm:%s" % username)
        elif sub == "del_confirm" and len(parts) > 2:
            delete_user(chat_id, message_id, parts[2])
        elif sub == "renew_pick" and len(parts) > 2:
            STATES[chat_id] = {"step": "renew_days",
                               "data": {"username": parts[2]},
                               "message_id": message_id}
            edit_message(chat_id, message_id,
                         "Send the number of days to add for <b>%s</b>:"
                         % esc(parts[2]), keyboard([[("Cancel", "menu:main")]]))
        elif sub == "uuid_pick" and len(parts) > 2:
            username = parts[2]
            rec = records.get(username)
            STATES[chat_id] = {"step": "new_uuid",
                               "data": {"username": username,
                                        "protocol": rec.get("protocol", "vmess") if rec else "vmess",
                                        "old_uuid": rec.get("uuid", "") if rec else ""},
                               "message_id": message_id}
            edit_message(chat_id, message_id,
                         "Current UUID for <b>%s</b>: %s\n\nSend the new UUID:"
                         % (esc(username), esc(rec.get("uuid", "-") if rec else "-")),
                         keyboard([[("Cancel", "menu:main")]]))
        return

    if action == "create" and len(parts) > 1:
        sub = parts[1]
        state = STATES.get(chat_id)
        if sub == "proto" and len(parts) > 2 and state:
            state["data"]["protocol"] = parts[2]
            state["step"] = "username"
            edit_message(chat_id, message_id,
                         "Protocol: %s\n\nSend the username (3-32 letters, digits, _ or -):"
                         % esc(parts[2]), keyboard([[("Cancel", "menu:main")]]))
        elif sub == "confirm":
            finish_create(chat_id, message_id)
        return

    if action == "uuid" and len(parts) > 1 and parts[1] == "confirm":
        finish_uuid_edit(chat_id, message_id)
        return

    if action == "svc" and len(parts) > 2:
        sub, unit = parts[1], parts[2]
        if sub == "pick":
            service_detail(chat_id, message_id, unit)
        elif sub in ("start", "stop", "restart"):
            ask_confirm(chat_id, message_id,
                        "%s service <b>%s</b>?"
                        % (sub.capitalize(), esc(unit)),
                        "svc:do:%s:%s" % (sub, unit))
        elif sub in ("enable", "disable"):
            ask_confirm(chat_id, message_id,
                        "%s service <b>%s</b>?"
                        % (sub.capitalize(), esc(unit)),
                        "svc:do:%s:%s" % (sub, unit))
        elif sub == "do" and len(parts) > 3:
            act, unit = parts[2], parts[3]
            working(chat_id, message_id)
            ok, msg = service_action(unit, act)
            if ok:
                edit_message(chat_id, message_id, esc(msg), BACK_KEYBOARD)
            else:
                show_error(chat_id, message_id, msg, "menu:services")
        return

    if action == "tool" and len(parts) > 1:
        sub = parts[1]
        if sub == "backup":
            ask_confirm(chat_id, message_id,
                        "Create a backup of /etc/xray, /etc/vpn and /etc/wireguard "
                        "to %s?" % esc(BACKUP_ZIP), "tool:backup_confirm")
        elif sub == "backup_confirm":
            do_backup(chat_id, message_id)
        elif sub == "banner":
            banner = ""
            try:
                with open(BANNER_FILE, "r", encoding="utf-8") as fh:
                    banner = fh.read().strip()
            except FileNotFoundError:
                pass
            edit_message(chat_id, message_id,
                         "<b>SSH Banner</b>\n\n%s" % esc(banner) if banner else "<b>SSH Banner</b>\n\n(empty)",
                         BACK_KEYBOARD)
        elif sub == "domain":
            STATES[chat_id] = {"step": "domain", "data": {},
                               "message_id": message_id}
            edit_message(chat_id, message_id,
                         "Send the new domain name:",
                         keyboard([[("Cancel", "menu:main")]]))
        return


def handle_message(message):
    chat_id = str(message["chat"]["id"])
    text = (message.get("text") or "").strip()
    if text == "/start":
        # v2.48: clear any stale conversation state — a half-finished
        # create/renew flow used to swallow the next message.
        STATES.pop(chat_id, None)
        send_message(chat_id,
                     "<b>Welcome to %s</b>\n\n%s"
                     % (esc(PRODUCT), esc(COPYRIGHT)), MAIN_KEYBOARD)
        return
    state = STATES.get(chat_id)
    if state and state.get("message_id"):
        try:
            if handle_create_step(chat_id, state["message_id"], text):
                return
        except RuntimeError as exc:
            show_error(chat_id, state["message_id"], str(exc), "menu:main")
            STATES.pop(chat_id, None)
            return
    # Any other text: show the main menu (the bot is inline-keyboard only).
    send_message(chat_id, main_menu_text(), MAIN_KEYBOARD)


def main():
    print("AutoVPN-Pro Telegram bot started. Polling for updates...")
    sys.stdout.flush()
    offset = 0
    backoff = 1
    while True:
        try:
            result = api_call("getUpdates", {
                "offset": offset, "timeout": POLL_TIMEOUT,
                "allowed_updates": ["message", "callback_query"],
            })
            backoff = 1
        except RuntimeError as exc:
            sys.stderr.write("Poll error: %s. Retrying in %ds.\n" % (exc, backoff))
            time.sleep(backoff)
            backoff = min(backoff * 2, MAX_BACKOFF)
            continue
        for update in result or []:
            offset = max(offset, update.get("update_id", 0) + 1)
            try:
                if "callback_query" in update:
                    query = update["callback_query"]
                    # Restricted to the configured chat; ignore others silently.
                    if str(query["message"]["chat"]["id"]) != CHAT_ID:
                        continue
                    handle_callback(query)
                elif "message" in update:
                    message = update["message"]
                    if str(message["chat"]["id"]) != CHAT_ID:
                        continue
                    handle_message(message)
            except RuntimeError as exc:
                sys.stderr.write("Update handling error: %s\n" % exc)
            except Exception as exc:  # noqa: BLE001 - keep polling alive
                sys.stderr.write("Unexpected error: %s\n" % exc)


if __name__ == "__main__":
    main()
