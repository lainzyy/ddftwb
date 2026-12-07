# AutoVPN-Pro - Web UI
# 2026//ddftwb
#
# Flask web UI for AutoVPN-Pro. Flask + Python standard library only.
# Reads all secrets from /etc/vpn/webui.conf and /etc/vpn/webui-secret.
# Never invents a default password: if the config files are missing the
# application refuses to start with a clear English error.

import json
import os
import re
import secrets
import shutil
import subprocess
import tempfile
import time
import uuid
from datetime import date, datetime, timedelta

from flask import (Flask, flash, redirect, render_template, request,
                   session, url_for)
from werkzeug.middleware.proxy_fix import ProxyFix
from werkzeug.security import check_password_hash, generate_password_hash

COPYRIGHT = "2026//ddftwb"
PRODUCT = "AutoVPN-Pro"

# v2.50: Dark / Light theme. The choice is stored in a cookie
# ("autovpn_theme", "dark" or "light", 1 year) so it survives
# reloads; the server reads it and sets data-theme on the <html>
# tag in base.html. Dark is the default. No route, API or
# functionality is involved — the toggle is a button in base.html
# (and on the login page) that writes the cookie and reloads.
THEME_COOKIE = "autovpn_theme"
VALID_THEMES = ("dark", "light")
DEFAULT_THEME = "dark"


def current_theme():
    """Theme for this request, from the autovpn_theme cookie.
    Anything unexpected falls back to the dark default."""
    theme = request.cookies.get(THEME_COOKIE, DEFAULT_THEME)
    return theme if theme in VALID_THEMES else DEFAULT_THEME

WEBUI_CONF = "/etc/vpn/webui.conf"
WEBUI_SECRET = "/etc/vpn/webui-secret"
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
# Directories a backup covers (v2.52): the same set as the CLI
# backup.sh — the panel/bot used to cover only xray/vpn/wireguard,
# so OpenVPN PKI, ZiVPN users and the nginx config had no backup.
BACKUP_DIRS = ("/etc/xray", "/etc/vpn", "/etc/wireguard",
               "/etc/zivpn", "/etc/openvpn", "/etc/nginx/conf.d")
# Upload size limit for backup restore (100 MB). A backup of
# /etc/xray + /etc/vpn + /etc/wireguard is far smaller; anything
# bigger is rejected before it is written to disk.
RESTORE_MAX_BYTES = 100 * 1024 * 1024
IP_CACHE = "/etc/autoscriptvpn/cache/ip"
SLOWDNS_CONF = "/etc/vpn/slowdns.conf"
DNSTT_PUBKEY = "/etc/vpn/dnstt.pub"
DNSBOOST_CONF = "/etc/vpn/dnsboost.conf"
DNSTT2_PUBKEY = "/etc/vpn/dnstt2.pub"
SLIPSTREAM_CONF = "/etc/vpn/slipstream.conf"

USERNAME_RE = re.compile(r"^[a-zA-Z0-9][a-zA-Z0-9_-]{2,31}$")
UUID_RE = re.compile(
    r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$",
    re.IGNORECASE)

# systemd unit names, exact, from CONTRACT.md
# NOTE (v2.51): ws-dropbear / ws-stunnel are NOT listed — they are the
# Python fallback services, installed but deliberately NOT started by
# default (the Go dropbear-ws / stunnel-ws already listen on 2082/2096).
# Listing them made the panel show "Offline" for services that are
# meant to be off. The fallback files/units stay on disk for manual use.
SERVICES = [
    "xray", "nginx", "ssh", "dropbear", "dropbear-ws", "stunnel-ws",
    "stunnel4",
    "udpgw", "udp-custom", "wg-quick@wg0", "zivpn",
    "hysteria-server", "hysteria1-server", "sing-box", "juicity-server", "mita",
    "strongswan-starter",
    "openvpn-server@server", "slowdns", "slowdns2", "dns-router", "slipstream", "haproxy",
    "autovpn-webui", "autovpn-telegram",
]

# Xray inbound tags, exact, from CONTRACT.md
XRAY_PROTOCOLS = {
    "vmess": ["vmess-ws-tls", "vmess-ws-nontls", "vmess-grpc", "vmess-mkcp"],
    "vless": ["vless-ws-tls", "vless-ws-nontls", "vless-grpc", "vless-mkcp", "vless-xhttp-h3", "vless-reality"],
    # Reality is a VLESS user: the same UUID works on every VLESS
    # inbound (WS, gRPC, mKCP, XHTTP-H3 and Reality, TCP 8443).
    "reality": ["vless-ws-tls", "vless-ws-nontls", "vless-grpc", "vless-mkcp", "vless-xhttp-h3", "vless-reality"],
    "trojan": ["trojan-ws-tls", "trojan-grpc"],
    "ssws": ["ssws-ws-tls", "ssws-ws-nontls", "ssws-grpc"],
}

def read_kv_file(path):
    """Read a KEY=VALUE file into a dict. Missing file -> empty dict."""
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


def write_kv_file(path, values):
    """Write a KEY=VALUE file (mode 600)."""
    with open(path, "w", encoding="utf-8") as fh:
        for key, value in values.items():
            fh.write("%s=%s\n" % (key, value))
    os.chmod(path, 0o600)


def load_webui_config():
    """Load /etc/vpn/webui.conf. Raises RuntimeError if unusable."""
    if not os.path.exists(WEBUI_CONF):
        raise RuntimeError(
            "Web UI config file is missing: %s. "
            "Run the AutoVPN-Pro setup to create it. No default "
            "password is used." % WEBUI_CONF)
    cfg = read_kv_file(WEBUI_CONF)
    if not cfg.get("WEBUI_USER") or not cfg.get("WEBUI_PASS_HASH"):
        raise RuntimeError(
            "Web UI config %s is incomplete: WEBUI_USER and "
            "WEBUI_PASS_HASH are required. No default password is used."
            % WEBUI_CONF)
    # v2.48: a blank value in webui.conf is missing, not a value —
    # setdefault() only fills absent keys, so a blank WEBUI_PORT used
    # to reach int() and crash the panel at startup.
    if not str(cfg.get("WEBUI_PORT") or "").strip():
        cfg["WEBUI_PORT"] = "18080"
    if not str(cfg.get("WEBUI_BIND") or "").strip():
        cfg["WEBUI_BIND"] = "127.0.0.1"
    return cfg


def load_secret_key():
    """Load the Flask secret key from /etc/vpn/webui-secret (600)."""
    if not os.path.exists(WEBUI_SECRET):
        raise RuntimeError(
            "Web UI secret file is missing: %s. "
            "Run the AutoVPN-Pro setup to create it." % WEBUI_SECRET)
    with open(WEBUI_SECRET, "r", encoding="utf-8") as fh:
        secret = fh.read().strip()
    if not secret:
        raise RuntimeError(
            "Web UI secret file %s is empty." % WEBUI_SECRET)
    return secret


def rotate_secret_key():
    """Generate a fresh Flask secret key, persist it to
    /etc/vpn/webui-secret (mode 600) and apply it in memory.
    Flask verifies the session cookie signature against the
    current secret on every request, so every session signed
    with the old key stops verifying at once — all other
    sessions are invalidated. The caller must re-issue its own
    session afterwards. Raises OSError if the file cannot be
    written."""
    new_secret = secrets.token_hex(32)
    with open(WEBUI_SECRET, "w", encoding="utf-8") as fh:
        fh.write(new_secret + "\n")
    os.chmod(WEBUI_SECRET, 0o600)
    app.secret_key = new_secret
    return new_secret


WEBUI_CFG = load_webui_config()

app = Flask(__name__)
app.secret_key = load_secret_key()

# v2.47: the panel is served over HTTPS only (see config/xray.conf),
# so the session cookie can — and must — be Secure + HttpOnly +
# SameSite. Without these the cookie was sent over plain HTTP and
# readable to page JavaScript.
app.config["SESSION_COOKIE_SECURE"] = True
app.config["SESSION_COOKIE_HTTPONLY"] = True
app.config["SESSION_COOKIE_SAMESITE"] = "Lax"

# Login rate limiting (v2.47): per-IP failed attempts, no new
# dependency. After LOGIN_MAX_ATTEMPTS failures inside
# LOGIN_WINDOW_SECONDS the IP is locked out for
# LOGIN_LOCKOUT_SECONDS. Failed logins are logged.
LOGIN_MAX_ATTEMPTS = 5
LOGIN_WINDOW_SECONDS = 900
LOGIN_LOCKOUT_SECONDS = 900
_FAILED_LOGINS = {}  # ip -> [first_attempt_epoch, count, locked_until_epoch]
# Bound on the table: without a cap one entry per probing IP grows
# the dict without limit. Entries older than the window + lockout
# are stale, and the table never needs more than this many IPs.
_MAX_FAILED_LOGIN_IPS = 1000


def _prune_failed_logins(now=None):
    """Drop stale entries (older than window + lockout) and, if the
    table is still over the cap, drop the oldest first-attempt IPs."""
    now = time.time() if now is None else now
    stale = [ip for ip, entry in _FAILED_LOGINS.items()
             if now - entry[0] > LOGIN_WINDOW_SECONDS + LOGIN_LOCKOUT_SECONDS]
    for ip in stale:
        _FAILED_LOGINS.pop(ip, None)
    if len(_FAILED_LOGINS) > _MAX_FAILED_LOGIN_IPS:
        oldest = sorted(_FAILED_LOGINS.items(), key=lambda kv: kv[1][0])
        for ip, _entry in oldest[:len(_FAILED_LOGINS) - _MAX_FAILED_LOGIN_IPS]:
            _FAILED_LOGINS.pop(ip, None)


def _login_allowed(ip):
    entry = _FAILED_LOGINS.get(ip)
    if not entry:
        return True
    if entry[2] and time.time() < entry[2]:
        return False
    if time.time() - entry[0] > LOGIN_WINDOW_SECONDS:
        _FAILED_LOGINS.pop(ip, None)
        return True
    return True


def _login_failed(ip):
    now = time.time()
    _prune_failed_logins(now)
    entry = _FAILED_LOGINS.get(ip)
    if not entry or now - entry[0] > LOGIN_WINDOW_SECONDS:
        entry = [now, 0, 0]
    entry[1] += 1
    if entry[1] >= LOGIN_MAX_ATTEMPTS:
        entry[2] = now + LOGIN_LOCKOUT_SECONDS
        app.logger.warning("Panel login locked out for %s after %d failed attempts.", ip, entry[1])
    _FAILED_LOGINS[ip] = entry


def _login_succeeded(ip):
    _FAILED_LOGINS.pop(ip, None)

# The panel is served behind nginx under /panel/ (the proxy strips the
# prefix before the request reaches Flask). ProxyFix reads the
# X-Forwarded-Prefix header nginx sends, so url_for() generates
# /panel/... links and redirects. Without it every redirect points at
# /login, /dashboard, ... which nginx routes to the WebSocket proxy and
# answers with 404 — the panel login page never loads.
app.wsgi_app = ProxyFix(app.wsgi_app, x_for=1, x_proto=1, x_prefix=1)


@app.context_processor
def inject_globals():
    return {"COPYRIGHT": COPYRIGHT, "PRODUCT": PRODUCT,
            "THEME": current_theme()}


# ---------------------------------------------------------------- helpers

def run_cmd(args, timeout=30, env=None):
    """Run a command, return (returncode, stdout, stderr). `env`
    (v2.52) adds variables to the child's environment — used for
    secrets, which must never travel in argv (visible in `ps`)."""
    try:
        child_env = dict(os.environ)
        if env:
            child_env.update(env)
        proc = subprocess.run(args, capture_output=True, text=True,
                              timeout=timeout, env=child_env)
        return proc.returncode, proc.stdout, proc.stderr
    except (subprocess.TimeoutExpired, FileNotFoundError, OSError) as exc:
        return 1, "", str(exc)


def service_status(unit):
    rc, out, _ = run_cmd(["systemctl", "is-active", unit])
    state = out.strip()
    return state if state else "unknown"


def slowdns_info():
    """NS domain + public key a SlowDNS client needs, for the
    dashboard card. The menu and the dashboard never showed these,
    so users had no way to connect a client from the panel."""
    cfg = read_kv_file(SLOWDNS_CONF)
    pubkey = ""
    try:
        with open(DNSTT_PUBKEY, "r", encoding="utf-8") as fh:
            pubkey = fh.read().strip()
    except OSError:
        pubkey = ""
    return {
        "ns_domain": cfg.get("NS_DOMAIN", ""),
        "pubkey": pubkey,
        "status": service_status("slowdns"),
    }


def dnsboost_info():
    """DNS Boost tunnel (v2dns domain + second keypair) for the
    dashboard card, mirroring slowdns_info()."""
    cfg = read_kv_file(DNSBOOST_CONF)
    pubkey = ""
    try:
        with open(DNSTT2_PUBKEY, "r", encoding="utf-8") as fh:
            pubkey = fh.read().strip()
    except OSError:
        pubkey = ""
    return {
        "ns_domain": cfg.get("DNSBOOST_NS_DOMAIN", ""),
        "pubkey": pubkey,
        "status": service_status("slowdns2"),
        "router": service_status("dns-router"),
    }


def slipstream_info():
    """Slipstream tunnel (QUIC over DNS, slip domain) for the
    dashboard card, mirroring dnsboost_info(). No keypair — the
    client only needs the tunnel domain (QUIC/TLS 1.3)."""
    cfg = read_kv_file(SLIPSTREAM_CONF)
    return {
        "ns_domain": cfg.get("SLIPSTREAM_NS_DOMAIN", ""),
        "status": service_status("slipstream"),
        "router": service_status("dns-router"),
    }


def service_enabled(unit):
    rc, out, _ = run_cmd(["systemctl", "is-enabled", unit])
    return out.strip() == "enabled"


def service_action(unit, action):
    """systemctl start/stop/restart/enable/disable. Returns (ok, message)."""
    if unit not in SERVICES:
        return False, "Unknown service: %s" % unit
    if action not in ("start", "stop", "restart", "enable", "disable"):
        return False, "Unknown action: %s" % action
    rc, out, err = run_cmd(["systemctl", action, unit], timeout=60)
    if rc == 0:
        # v2.52: `mita start` is runtime-only state — a daemon
        # (re)start wipes it, so the Mieru server stays down until
        # it is re-run.
        if unit == "mita" and action in ("start", "restart"):
            run_cmd(["mita", "start"], timeout=30)
        return True, "Service %s: %s succeeded." % (unit, action)
    return False, "Service %s: %s failed: %s" % (unit, action, (err or out).strip())


def load_xray_config():
    with open(XRAY_CONFIG, "r", encoding="utf-8") as fh:
        return json.load(fh)


def validate_xray_config(path=None):
    """Validate a staged JSON file, or the current config when omitted."""
    rc, out, err = run_cmd(
        ["xray", "-test", "-config", path or XRAY_CONFIG], timeout=30)
    if rc == 0:
        return True, "Xray config is valid."
    return False, "Xray config test failed: %s" % (err or out).strip()


def save_xray_config(cfg):
    """Validate a private candidate before replacing the live config."""
    candidate = rollback = None
    installed = False
    try:
        directory = os.path.dirname(XRAY_CONFIG)
        fd, candidate = tempfile.mkstemp(prefix=".xray-", suffix=".json", dir=directory)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(cfg, fh, indent=2)
            fh.write("\n")
        ok, msg = validate_xray_config(candidate)
        if not ok:
            return False, "%s The previous config is unchanged." % msg
        fd, rollback = tempfile.mkstemp(prefix=".xray-rollback-", dir=directory)
        os.close(fd)
        shutil.copyfile(XRAY_CONFIG, rollback)
        shutil.copyfile(rollback, XRAY_CONFIG_BAK)
        os.chmod(XRAY_CONFIG_BAK, 0o600)
        os.replace(candidate, XRAY_CONFIG)
        candidate = None
        installed = True
        rc, out, err = run_cmd(["systemctl", "restart", "xray"], timeout=60)
        if rc != 0 or service_status("xray") != "active":
            raise RuntimeError("Xray failed to restart: %s" % (err or out).strip())
        return True, "Xray config updated and xray restarted."
    except (OSError, ValueError, TypeError, RuntimeError) as exc:
        message = "Could not apply Xray config: %s" % exc
        if installed and rollback:
            recovery, rollback = rollback, None
            try:
                os.replace(recovery, XRAY_CONFIG)
                rc, _, _ = run_cmd(["systemctl", "restart", "xray"], timeout=60)
                message += " The previous config was restored."
                if rc != 0 or service_status("xray") != "active":
                    message += " Xray is still unavailable; check systemctl status xray."
            except OSError:
                message += " Restore failed; the previous config is preserved at %s." % recovery
        return False, message
    finally:
        for path in (candidate, rollback):
            if path:
                try:
                    os.remove(path)
                except OSError:
                    pass


def xray_clients(cfg):
    """Return {protocol: [(username, uuid), ...]} from the Xray config.
    Counted by inbound tag: a client on vless-reality belongs to
    "reality" only. The "reality" entry lists the same tags as
    "vless", so without this the same client was counted under
    both protocols."""
    found = {proto: [] for proto in XRAY_PROTOCOLS}
    tag_owner = {}
    for proto, tags in XRAY_PROTOCOLS.items():
        for tag in tags:
            if tag == "vless-reality":
                tag_owner[tag] = "reality"
            else:
                tag_owner.setdefault(tag, proto)
    for inbound in cfg.get("inbounds", []):
        proto = tag_owner.get(inbound.get("tag", ""))
        if proto is None:
            continue
        settings = inbound.get("settings", {})
        for client in settings.get("clients", []):
            email = client.get("email", "")
            ident = client.get("id") or client.get("password") or ""
            if email and (email, ident) not in found[proto]:
                found[proto].append((email, ident))
    return found


def load_user_records():
    """Load all /etc/vpn/users/*.json records. Returns {username: record},
    keyed by the record filename (the username) — not by the
    record's "username" field, which could disagree with the
    filename and shadow or hide another user."""
    records = {}
    if not os.path.isdir(USERS_DIR):
        return records
    for name in sorted(os.listdir(USERS_DIR)):
        if not name.endswith(".json"):
            continue
        path = os.path.join(USERS_DIR, name)
        try:
            with open(path, "r", encoding="utf-8") as fh:
                rec = json.load(fh)
            if isinstance(rec, dict) and rec.get("username"):
                records[os.path.splitext(name)[0]] = rec
        except (OSError, ValueError):
            continue
    return records


def save_user_record(rec):
    """Write /etc/vpn/users/<username>.json (mode 600 — records hold
    UUIDs, like the CLI user_record() in lib.sh)."""
    os.makedirs(USERS_DIR, exist_ok=True)
    path = os.path.join(USERS_DIR, "%s.json" % rec["username"])
    with open(path, "w", encoding="utf-8") as fh:
        json.dump(rec, fh, indent=2)
        fh.write("\n")
    os.chmod(path, 0o600)


def delete_user_record(username):
    path = os.path.join(USERS_DIR, "%s.json" % username)
    if os.path.exists(path):
        os.remove(path)


def delete_user_files(username):
    """Remove the per-user side files on delete (v2.52): the usage
    file and the GB-lock marker. Without this, recreating the same
    username resurrects old GB usage, and a stale .locked marker
    makes check-limits re-add a duplicate Xray client."""
    for path in (os.path.join(USAGE_DIR, "%s.json" % username),
                 os.path.join(USERS_DIR, "%s.locked" % username)):
        try:
            os.remove(path)
        except OSError:
            pass


# ------------------------------------------------------- usage accounting
# Real measured usage only. tools/usage-collect.sh (cron, every 5 min)
# accumulates per-user bytes into /etc/vpn/usage/<user>.json from the
# Xray statistics API (V2Ray users, Reality included — it is a VLESS
# inbound sharing the same per-user counters), iptables owner-match
# counters (SSH users), the Hysteria2 Traffic Stats API, `mita get
# metrics` (Mieru) and `ipsec statusall` CHILD_SA counters (IKEv2).
# Protocols with no per-user counter (anytls, tuic, juicity, zivpn)
# are recorded as "usage_available": false — the panel shows "n/a"
# for them instead of a false 0.00 GB. Nothing here is estimated: a
# user with no usage file yet has used 0.00 GB (collection has not
# run yet) when their protocol has a counter.

def load_usage():
    """Load {username: {"used_bytes": int, "available": bool}} from
    /etc/vpn/usage/*.json. "available" is False when the user's
    protocol has no per-user counter (see tools/usage-collect.sh).
    Files written before v2.49 have no "usage_available" key; they
    are treated as available (SSH/Xray users always had counters)."""
    usage = {}
    if not os.path.isdir(USAGE_DIR):
        return usage
    for name in sorted(os.listdir(USAGE_DIR)):
        if not name.endswith(".json"):
            continue
        path = os.path.join(USAGE_DIR, name)
        try:
            with open(path, "r", encoding="utf-8") as fh:
                data = json.load(fh)
            if isinstance(data, dict) and data.get("username"):
                usage[data["username"]] = {
                    "used_bytes": int(data.get("used_bytes") or 0),
                    "available": data.get("usage_available", True),
                }
        except (OSError, ValueError, TypeError):
            continue
    return usage


def usage_rows():
    """Per-client usage rows: username, protocol, GB limit, GB used,
    GB remaining. GB = 1073741824 bytes. Limit 0 means Unlimited.
    Every protocol gets a row (v2.49 — the old SSH/Xray-only filter
    hid the .db users entirely). Protocols with a real per-user
    counter (ssh, vmess, vless, trojan, ssws, reality, hysteria,
    mieru, ikev2) show measured GB; protocols without one (anytls,
    tuic, juicity, zivpn, hysteria1, wireguard, openvpn) show used_gb None
    ("n/a") and status "n/a" instead of a false 0.00 GB."""
    usage = load_usage()
    records = load_user_records()
    rows = []
    for username in sorted(records):
        rec = records[username]
        proto = rec.get("protocol")
        # v2.48: a non-numeric limit in the record used to crash
        # the whole usage page — treat it as unlimited (0).
        try:
            limit_gb = int(rec.get("data_limit_gb") or 0)
        except (TypeError, ValueError):
            limit_gb = 0
        entry = usage.get(username)
        if proto in ("ssh", "vmess", "vless", "trojan", "ssws", "reality"):
            available = True
        elif entry is not None:
            available = bool(entry.get("available", False))
        else:
            # No usage file yet: the collector has not marked this
            # user, so usage is not (yet) measured for them.
            available = False
        if available:
            used_gb = (entry.get("used_bytes", 0) if entry else 0) / 1073741824.0
            if limit_gb > 0:
                remaining_gb = max(0.0, limit_gb - used_gb)
                status = "LIMIT REACHED" if used_gb >= limit_gb else "OK"
            else:
                remaining_gb = None
                status = "OK"
        else:
            used_gb = None
            remaining_gb = None
            status = "n/a"
        rows.append({
            "username": username,
            "protocol": proto,
            "limit_gb": limit_gb,
            "used_gb": used_gb,
            "remaining_gb": remaining_gb,
            "status": status,
            "usage_available": available,
        })
    return rows


def expiry_from_days(days):
    if days <= 0:
        return "unlimited"
    return (date.today() + timedelta(days=days)).isoformat()


def find_cli_tool(name):
    """Find a shared CLI tool script under /etc/autoscriptvpn/. Returns path or None."""
    for base in ("/etc/autoscriptvpn/ssh", "/etc/autoscriptvpn/tools",
                 "/etc/autoscriptvpn/xray", "/etc/autoscriptvpn/wg",
                 "/etc/autoscriptvpn/udp"):
        path = os.path.join(base, name)
        if os.path.isfile(path):
            return path
    return None


def run_cli_tool(name, args, timeout=60, env=None):
    """Run a shared CLI tool if present. Returns (found, ok, output).
    `env` is passed to the child (see run_cmd) for secrets."""
    path = find_cli_tool(name)
    if not path:
        return False, False, ""
    rc, out, err = run_cmd(["bash", path] + [str(a) for a in args],
                           timeout=timeout, env=env)
    return True, rc == 0, (out + err).strip()


def _ssh_expiry_args(days):
    """useradd -e args for a panel/bot SSH account (mirrors addssh.sh)."""
    expiry = expiry_from_days(days)
    return ["-e", expiry] if expiry != "unlimited" else []


def create_ssh_fallback(username, password, days):
    """Create the system SSH account directly (panel fallback when the
    CLI helper is absent). Mirrors ssh/addssh.sh: /bin/bash shell
    (/bin/false is not in /etc/shells, so Dropbear refuses the login),
    useradd -e expiry, and the VPNACCT iptables accounting rule so
    usage is actually measured (v2.47). Returns (ok, error)."""
    rc, _, err = run_cmd(["useradd", "-m", "-s", "/bin/bash"]
                         + _ssh_expiry_args(days) + [username])
    if rc != 0:
        return False, err.strip()
    proc = subprocess.run(["chpasswd", "-c", "SHA512"], input="%s:%s" % (username, password),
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
    user, the account file and the usage file (v2.47). Returns True
    only when the system user is gone (v2.48)."""
    rc, out, _ = run_cmd(["id", "-u", username])
    uid = out.strip() if rc == 0 else ""
    run_cmd(["pkill", "-u", username])
    if uid.isdigit():
        run_cmd(["iptables", "-D", "VPNACCT", "-m", "owner",
                 "--uid-owner", uid, "-j", "RETURN"])
        run_cmd(["netfilter-persistent", "save"])
    # v2.48: check the result — report success only when the
    # system user is actually gone (or never existed); the caller
    # deletes the record only on success. pkill runs first (above).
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


def valid_username(username):
    return bool(USERNAME_RE.match(username or ""))


def valid_uuid(value):
    return bool(UUID_RE.match(value or ""))


def parse_int(value, default=None):
    try:
        return int(value)
    except (TypeError, ValueError):
        return default


# ------------------------------------------------------- online counting
# Real counting only, per CONTRACT.md. Never invent a number.

def online_ssh():
    """Distinct usernames in `who`; per-user session counts."""
    rc, out, _ = run_cmd(["who"])
    users = {}
    if rc == 0:
        for line in out.splitlines():
            parts = line.split()
            if parts:
                users[parts[0]] = users.get(parts[0], 0) + 1
    return users


def online_xray(minutes=15):
    """Distinct client emails in the Xray access log, last N minutes.
    Reads only the last ~512 KB (v2.52) — the old code scanned the
    whole log on every dashboard load."""
    users = {}
    cutoff = time.time() - minutes * 60
    try:
        size = os.path.getsize(XRAY_ACCESS_LOG)
        with open(XRAY_ACCESS_LOG, "r", encoding="utf-8", errors="ignore") as fh:
            if size > 512 * 1024:
                fh.seek(size - 512 * 1024)
                fh.readline()  # skip the possibly-partial first line
            for line in fh:
                # ... from tcp:1.2.3.4:12345 accepted ... [inbound >> direct] email: user
                match = re.match(r"^(\d{4})/(\d{2})/(\d{2}) (\d{2}):(\d{2}):(\d{2})", line)
                if not match:
                    continue
                try:
                    ts = datetime(*[int(g) for g in match.groups()]).timestamp()
                except ValueError:
                    continue
                if ts < cutoff:
                    continue
                if " accepted " not in line:
                    continue
                email_match = re.search(r" email: ([A-Za-z0-9_-]+)\s*$", line)
                if email_match:
                    email = email_match.group(1)
                    users[email] = users.get(email, 0) + 1
    except OSError:
        pass
    return users


def online_wireguard():
    """Peers with a handshake in the last 180 seconds, mapped by # comment."""
    key_to_user = {}
    try:
        with open(WG_CONF, "r", encoding="utf-8") as fh:
            # v2.48: the "# name" comment comes BEFORE its [Peer]
            # block, so it is the NEXT PublicKey's name — the old
            # code attached it to the PREVIOUS peer's key (off by
            # one: every peer was reported as the one above it).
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
            key, ts = parts[0], parse_int(parts[1], 0)
            if ts and now - ts < 180:
                users[key_to_user.get(key, key)] = 1
    return users


def online_openvpn():
    """CLIENT_LIST lines in the OpenVPN status file; username is field 2."""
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


def collect_online():
    """Return per-protocol online dicts plus a total of distinct users."""
    data = {
        "ssh": online_ssh(),
        "xray": online_xray(),
        "wireguard": online_wireguard(),
        "openvpn": online_openvpn(),
    }
    total = len(set().union(*[set(v) for v in data.values()])) if data else 0
    return data, total


def server_info():
    info = {"ip": "-", "domain": "-", "os": "-", "uptime": "-"}
    try:
        with open(IP_CACHE, "r", encoding="utf-8") as fh:
            info["ip"] = fh.read().strip() or "-"
    except FileNotFoundError:
        rc, out, _ = run_cmd(["hostname", "-I"])
        if rc == 0 and out.strip():
            info["ip"] = out.strip().split()[0]
    try:
        with open(DOMAIN_FILE, "r", encoding="utf-8") as fh:
            info["domain"] = fh.read().strip() or "-"
    except FileNotFoundError:
        pass
    try:
        with open("/etc/os-release", "r", encoding="utf-8") as fh:
            for line in fh:
                if line.startswith("PRETTY_NAME="):
                    info["os"] = line.split("=", 1)[1].strip().strip('"')
    except FileNotFoundError:
        pass
    rc, out, _ = run_cmd(["uptime", "-p"])
    if rc == 0 and out.strip():
        info["uptime"] = out.strip()
    return info


# ------------------------------------------------------------------ auth

def login_required(view):
    from functools import wraps

    @wraps(view)
    def wrapped(*args, **kwargs):
        if not session.get("logged_in"):
            flash("Please log in first.", "error")
            return redirect(url_for("login"))
        return view(*args, **kwargs)

    return wrapped


@app.route("/login", methods=["GET", "POST"])
def login():
    if request.method == "POST":
        client_ip = request.remote_addr or "unknown"
        if not _login_allowed(client_ip):
            app.logger.warning("Blocked panel login attempt from locked-out IP %s.", client_ip)
            flash("Too many failed login attempts. Try again later.", "error")
            return render_template("login.html")
        username = request.form.get("username", "").strip()
        password = request.form.get("password", "")
        if (username == WEBUI_CFG["WEBUI_USER"]
                and check_password_hash(WEBUI_CFG["WEBUI_PASS_HASH"], password)):
            _login_succeeded(client_ip)
            # Session regeneration (fixation defence): discard any
            # pre-login session data before issuing the authed one.
            session.clear()
            session["logged_in"] = True
            session["username"] = username
            flash("Welcome, %s." % username, "success")
            return redirect(url_for("dashboard"))
        _login_failed(client_ip)
        app.logger.warning("Failed panel login for user %s from %s.", username, client_ip)
        flash("Invalid username or password.", "error")
    return render_template("login.html")


@app.route("/logout")
def logout():
    session.clear()
    flash("Logged out.", "success")
    return redirect(url_for("login"))


@app.route("/")
@login_required
def dashboard():
    statuses = {unit: service_status(unit) for unit in SERVICES}
    records = load_user_records()
    counts = {}
    for rec in records.values():
        proto = rec.get("protocol", "unknown")
        counts[proto] = counts.get(proto, 0) + 1
    try:
        cfg = load_xray_config()
        xray_counts = {p: len(v) for p, v in xray_clients(cfg).items()}
    except (OSError, ValueError):
        xray_counts = {}
    online, total_online = collect_online()
    return render_template(
        "dashboard.html",
        statuses=statuses, counts=counts, xray_counts=xray_counts,
        online=online, total_online=total_online,
        info=server_info(), slowdns=slowdns_info(),
        dnsboost=dnsboost_info(), slipstream=slipstream_info())


# ------------------------------------------------------------------ users

@app.route("/users")
@login_required
def users_page():
    records = load_user_records()
    xray = {}
    try:
        xray = xray_clients(load_xray_config())
    except (OSError, ValueError):
        flash("Could not read Xray config.", "error")
    return render_template("users.html", records=records, xray=xray,
                           usage=usage_rows())


@app.route("/usage")
@login_required
def usage_page():
    """Dedicated Usage / Consumption Monitoring section: per client,
    for every protocol — GB limit, GB used, GB remaining — with
    GB-limit mode (set/edit the limit per user). GB limits are
    enforced only where usage is actually measured (SSH, Xray
    including Reality, Hysteria2, Mieru, IKEv2); the protocols
    with no per-user counter (anytls, tuic, juicity, zivpn) show
    "n/a" and no GB limit is enforced for them (v2.47, v2.49)."""
    return render_template("usage.html", rows=usage_rows())


@app.route("/usage/set-limit", methods=["POST"])
@login_required
def usage_set_limit():
    """GB-limit mode: set or edit the data limit (GB) for one user.
    0 = Unlimited. The limit is stored in the user record and
    enforced by tools/check-limits.sh."""
    username = request.form.get("username", "").strip()
    limit_gb = parse_int(request.form.get("limit_gb"), None)
    if not valid_username(username):
        flash("Invalid username.", "error")
    elif limit_gb is None or limit_gb < 0 or limit_gb > 100000:
        flash("Limit must be a number from 0 (Unlimited) to 100000 GB.", "error")
    else:
        records = load_user_records()
        rec = records.get(username)
        if not rec:
            flash("User %s not found." % username, "error")
        else:
            rec["data_limit_gb"] = limit_gb
            save_user_record(rec)
            if limit_gb == 0:
                flash("Data limit for %s set to Unlimited." % username, "success")
            else:
                flash("Data limit for %s set to %d GB." % (username, limit_gb), "success")
    return redirect(url_for("usage_page"))


@app.route("/users/create-xray", methods=["POST"])
@login_required
def create_xray_user():
    protocol = request.form.get("protocol", "").strip()
    username = request.form.get("username", "").strip()
    days = parse_int(request.form.get("days"), None)
    if protocol not in XRAY_PROTOCOLS:
        flash("Invalid protocol.", "error")
    elif not valid_username(username):
        flash("Invalid username. Use 3-32 letters, digits, _ or -.", "error")
    elif days is None or days < 0 or days > 3650:
        flash("Days must be a number from 0 (unlimited) to 3650.", "error")
    else:
        records = load_user_records()
        if username in records:
            flash("User %s already exists." % username, "error")
            return redirect(url_for("users_page"))
        new_uuid = str(uuid.uuid4())
        try:
            cfg = load_xray_config()
        except (OSError, ValueError) as exc:
            flash("Could not read Xray config: %s" % exc, "error")
            return redirect(url_for("users_page"))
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
        if ok:
            save_user_record({
                "username": username, "protocol": protocol,
                "uuid": new_uuid, "expiry": expiry_from_days(days),
                "data_limit_gb": 0, "conn_limit": 0,
                "created": date.today().isoformat(),
            })
            flash("User %s created (%s). UUID: %s" % (username, protocol, new_uuid), "success")
        else:
            flash(msg, "error")
    return redirect(url_for("users_page"))


@app.route("/users/delete", methods=["POST"])
@login_required
def delete_user():
    username = request.form.get("username", "").strip()
    protocol = request.form.get("protocol", "").strip()
    if not valid_username(username):
        flash("Invalid username.", "error")
        return redirect(url_for("users_page"))
    records = load_user_records()
    rec = records.get(username)
    if protocol == "ssh" or (rec and rec.get("protocol") == "ssh"):
        found, ok, out = run_cli_tool("delssh.sh", [username])
        if not found:
            if delete_ssh_fallback(username):
                delete_user_record(username)
                delete_user_files(username)
                flash("SSH user %s deleted." % username, "success")
            else:
                flash("Could not delete SSH user %s: userdel failed." % username, "error")
        elif ok:
            delete_user_record(username)
            delete_user_files(username)
            flash("SSH user %s deleted." % username, "success")
        else:
            flash("Could not delete SSH user %s: %s" % (username, out), "error")
        return redirect(url_for("users_page"))
    # v2.52: non-Xray protocols have their own deleters — route them
    # to tools/delete-user.sh instead of the Xray config, where they
    # were never found ("not found in the Xray config") and nothing
    # was removed.
    proto = protocol or (rec.get("protocol") if rec else "")
    if proto in ("zivpn", "wireguard", "hysteria", "hysteria1", "anytls", "juicity",
                 "mieru", "tuic", "ikev2", "openvpn"):
        found, ok, out = run_cli_tool("delete-user.sh", [proto, username])
        if found and ok:
            delete_user_record(username)
            delete_user_files(username)
            flash("User %s deleted." % username, "success")
        elif found:
            flash("Could not delete %s user %s: %s" % (proto, username, out), "error")
        else:
            flash("Delete tool not found for protocol %s." % proto, "error")
        return redirect(url_for("users_page"))
    # Xray user: remove the client from every inbound of its protocol.
    try:
        cfg = load_xray_config()
    except (OSError, ValueError) as exc:
        flash("Could not read Xray config: %s" % exc, "error")
        return redirect(url_for("users_page"))
    removed = False
    for inbound in cfg.get("inbounds", []):
        clients = inbound.get("settings", {}).get("clients", [])
        kept = [c for c in clients if c.get("email") != username]
        if len(kept) != len(clients):
            inbound["settings"]["clients"] = kept
            removed = True
    if not removed:
        flash("User %s was not found in the Xray config." % username, "error")
        return redirect(url_for("users_page"))
    ok, msg = save_xray_config(cfg)
    if ok:
        delete_user_record(username)
        delete_user_files(username)
        flash("User %s deleted." % username, "success")
    else:
        flash(msg, "error")
    return redirect(url_for("users_page"))


@app.route("/users/renew", methods=["POST"])
@login_required
def renew_user():
    username = request.form.get("username", "").strip()
    days = parse_int(request.form.get("days"), None)
    if not valid_username(username):
        flash("Invalid username.", "error")
    elif days is None or days <= 0 or days > 3650:
        flash("Days must be a number from 1 to 3650.", "error")
    else:
        records = load_user_records()
        rec = records.get(username)
        if not rec:
            flash("User %s not found." % username, "error")
        else:
            old = rec.get("expiry", "unlimited")
            if old == "unlimited":
                new_expiry = expiry_from_days(days)
            else:
                try:
                    base = datetime.strptime(old, "%Y-%m-%d").date()
                except ValueError:
                    base = date.today()
                new_expiry = (max(base, date.today()) + timedelta(days=days)).isoformat()
            if rec.get("protocol") == "ssh":
                # v2.52: the system account expiry must move too, or
                # the user still cannot log in while the panel shows
                # a new expiry. tools/renew.sh owns both the record
                # and the system expiry (chage -E) with the same
                # expiry math — but it recomputes the expiry from
                # the record, so call it BEFORE saving the new
                # expiry here.
                found, ok, out = run_cli_tool("renew.sh", ["ssh", username, days])
                if found:
                    if not ok:
                        flash("Could not renew SSH user %s: %s" % (username, out), "error")
                    else:
                        rec = load_user_records().get(username) or rec
                        new_expiry = rec.get("expiry", new_expiry)
                        flash("User %s renewed: %s -> %s." % (username, old, new_expiry), "success")
                    return redirect(url_for("users_page"))
                # CLI tool absent: update the record and the system
                # expiry directly.
                rec["expiry"] = new_expiry
                save_user_record(rec)
                rc, _, _ = run_cmd(["chage", "-E", new_expiry, username])
                if rc != 0:
                    rc, _, _ = run_cmd(["usermod", "-e", new_expiry, username])
                if rc != 0:
                    flash("User %s renewed in the record, but the system expiry could not be updated." % username, "error")
                else:
                    flash("User %s renewed: %s -> %s." % (username, old, new_expiry), "success")
            else:
                rec["expiry"] = new_expiry
                save_user_record(rec)
                flash("User %s renewed: %s -> %s." % (username, old, new_expiry), "success")
    return redirect(url_for("users_page"))


@app.route("/users/edit-uuid", methods=["POST"])
@login_required
def edit_uuid():
    username = request.form.get("username", "").strip()
    protocol = request.form.get("protocol", "").strip()
    new_uuid = request.form.get("new_uuid", "").strip()
    if not valid_username(username):
        flash("Invalid username.", "error")
    elif protocol not in XRAY_PROTOCOLS:
        flash("Invalid protocol.", "error")
    elif not valid_uuid(new_uuid):
        flash("Invalid UUID format. Expected xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx.", "error")
    else:
        records = load_user_records()
        rec = records.get(username)
        old_uuid = (rec or {}).get("uuid", "")
        try:
            cfg = load_xray_config()
        except (OSError, ValueError) as exc:
            flash("Could not read Xray config: %s" % exc, "error")
            return redirect(url_for("users_page"))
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
            flash("User %s was not found in any %s inbound." % (username, protocol), "error")
            return redirect(url_for("users_page"))
        ok, msg = save_xray_config(cfg)
        if ok:
            if rec:
                rec["uuid"] = new_uuid
                save_user_record(rec)
            flash("UUID for %s updated in %d inbound(s). Old: %s New: %s"
                  % (username, updated, old_uuid or "-", new_uuid), "success")
        else:
            flash(msg, "error")
    return redirect(url_for("users_page"))


@app.route("/users/create-ssh", methods=["POST"])
@login_required
def create_ssh_user():
    username = request.form.get("username", "").strip()
    password = request.form.get("password", "")
    days = parse_int(request.form.get("days"), None)
    data_gb = parse_int(request.form.get("data_gb"), None)
    conn_limit = parse_int(request.form.get("conn_limit"), None)
    if not valid_username(username):
        flash("Invalid username. Use 3-32 letters, digits, _ or -.", "error")
    elif not password or len(password) < 4:
        flash("Password must be at least 4 characters.", "error")
    elif days is None or days < 0 or days > 3650:
        flash("Days must be a number from 0 (unlimited) to 3650.", "error")
    elif data_gb is None or data_gb < 0:
        flash("Data limit must be a number of GB, or 0 for Unlimited.", "error")
    elif conn_limit is None or conn_limit < 0:
        flash("Max connections must be a number, or 0 for Unlimited.", "error")
    else:
        # v2.52: refuse a name already used by another protocol's
        # record — the old code overwrote that record silently (the
        # bot's finish_create and CLI addssh.sh both check already).
        records = load_user_records()
        if username in records:
            flash("User %s already exists." % username, "error")
            return redirect(url_for("users_page"))
        # v2.52: the password travels in the environment, not argv —
        # argv is visible in `ps` to local users. addssh.sh reads
        # AUTOVPN_SSH_PASSWORD when the password argument is "-".
        found, ok, out = run_cli_tool(
            "addssh.sh", [username, "-", days, data_gb, conn_limit],
            env={"AUTOVPN_SSH_PASSWORD": password})
        if found and ok:
            save_user_record({
                "username": username, "protocol": "ssh", "uuid": "",
                "expiry": expiry_from_days(days),
                "data_limit_gb": data_gb, "conn_limit": conn_limit,
                "created": date.today().isoformat(),
            })
            flash("SSH user %s created." % username, "success")
        elif found:
            flash("Could not create SSH user %s: %s" % (username, out), "error")
        else:
            # No CLI tool present: create the system account directly
            # (mirrors ssh/addssh.sh — see create_ssh_fallback).
            ok, err = create_ssh_fallback(username, password, days)
            if not ok:
                flash("Could not create SSH user %s: %s" % (username, err), "error")
            else:
                save_user_record({
                    "username": username, "protocol": "ssh", "uuid": "",
                    "expiry": expiry_from_days(days),
                    "data_limit_gb": data_gb, "conn_limit": conn_limit,
                    "created": date.today().isoformat(),
                })
                flash("SSH user %s created." % username, "success")
    return redirect(url_for("users_page"))


# --------------------------------------------------------------- services

@app.route("/services")
@login_required
def services_page():
    statuses = {unit: service_status(unit) for unit in SERVICES}
    enabled = {unit: service_enabled(unit) for unit in SERVICES}
    return render_template("services.html", statuses=statuses, enabled=enabled)


@app.route("/services/action", methods=["POST"])
@login_required
def service_action_route():
    unit = request.form.get("service", "").strip()
    action = request.form.get("action", "").strip()
    # L78: stopping/disabling the panel itself kills the session that
    # issued the request — require an explicit confirmation flag.
    if unit == "autovpn-webui" and action in ("stop", "disable"):
        if request.form.get("confirm_self") != "yes":
            flash("Refusing to %s the web panel itself without "
                  "confirmation." % action, "error")
            return redirect(url_for("services_page"))
    ok, msg = service_action(unit, action)
    flash(msg, "success" if ok else "error")
    return redirect(url_for("services_page"))


# ----------------------------------------------------------------- online

@app.route("/online")
@login_required
def online_page():
    online, total = collect_online()
    return render_template("online.html", online=online, total_online=total)


# ------------------------------------------------------------------ tools

@app.route("/tools")
@login_required
def tools_page():
    banner = ""
    try:
        with open(BANNER_FILE, "r", encoding="utf-8") as fh:
            banner = fh.read()
    except FileNotFoundError:
        pass
    domain = ""
    try:
        with open(DOMAIN_FILE, "r", encoding="utf-8") as fh:
            domain = fh.read().strip()
    except FileNotFoundError:
        pass
    telegram = read_kv_file(TELEGRAM_CONF)
    speedtest_available = shutil.which("speedtest") is not None
    return render_template(
        "tools.html", banner=banner, domain=domain,
        telegram_configured=bool(telegram.get("BOT_TOKEN")),
        speedtest_available=speedtest_available,
        services=SERVICES)


# NOTE (v2.47): the old Tools -> Edit Ports form was a placebo — it
# only rewrote /etc/vpn/ports.conf, which no service reads
# (DROPBEAR_PORT is hardcoded in install/ssh.sh, Xray ports live in
# /etc/xray/config.json). It was removed instead of pretending to
# change ports. Change ports in the service configs directly.


@app.route("/tools/cert", methods=["POST"])
@login_required
def renew_cert():
    domain = ""
    try:
        with open(DOMAIN_FILE, "r", encoding="utf-8") as fh:
            domain = fh.read().strip()
    except FileNotFoundError:
        pass
    if not domain:
        flash("No domain is configured. Set a domain first.", "error")
        return redirect(url_for("tools_page"))
    found, ok, out = run_cli_tool("cert-renew.sh", [domain])
    if not found:
        acme = os.path.expanduser("~/.acme.sh/acme.sh")
        if os.path.isfile(acme):
            rc, out2, err = run_cmd([acme, "--renew", "-d", domain], timeout=300)
            ok = rc == 0
            out = (out2 + err).strip()
        else:
            flash("acme.sh was not found. Certificate renewal is unavailable.", "error")
            return redirect(url_for("tools_page"))
    if ok:
        flash("Certificate renewed for %s. Output: %s" % (domain, out[:2000]), "success")
    else:
        flash("Certificate renewal failed for %s. Output: %s" % (domain, out[:2000]), "error")
    return redirect(url_for("tools_page"))


@app.route("/tools/speedtest", methods=["POST"])
@login_required
def speedtest():
    if shutil.which("speedtest") is None:
        flash("speedtest is not installed. Install it with: "
              "apt install speedtest-cli (or download the official "
              "Speedtest CLI) and try again.", "error")
        return redirect(url_for("tools_page"))
    # v2.52 (L79): two different programs share the `speedtest`
    # name and take different flags — speedtest-cli (apt) accepts
    # --simple, while Ookla's official binary rejects it. Detect
    # which one is installed (same check as tools/speedtest.sh)
    # and use the matching syntax; default to --simple if the
    # version probe fails.
    _rc, _vout, _verr = run_cmd(["speedtest", "--version"], timeout=30)
    _is_ookla = _rc == 0 and "ookla" in (_vout + _verr).lower()
    _args = ["speedtest"] if _is_ookla else ["speedtest", "--simple"]
    rc, out, err = run_cmd(_args, timeout=180)
    if rc == 0:
        flash("Speed test result: %s" % out.strip().replace("\n", " | "), "success")
    else:
        flash("Speed test failed: %s" % (err or out).strip(), "error")
    return redirect(url_for("tools_page"))


@app.route("/tools/banner", methods=["POST"])
@login_required
def edit_banner():
    banner = request.form.get("banner", "")
    try:
        with open(BANNER_FILE, "w", encoding="utf-8") as fh:
            fh.write(banner)
        flash("SSH banner updated.", "success")
    except OSError as exc:
        flash("Could not write the SSH banner: %s" % exc, "error")
    return redirect(url_for("tools_page"))


@app.route("/tools/telegram", methods=["POST"])
@login_required
def edit_telegram():
    token = request.form.get("bot_token", "").strip()
    chat_id = request.form.get("chat_id", "").strip()
    if token and not re.match(r"^\d+:[A-Za-z0-9_-]{20,}$", token):
        flash("The bot token format looks invalid.", "error")
        return redirect(url_for("tools_page"))
    if chat_id and not re.match(r"^-?\d+$", chat_id):
        flash("Chat ID must be a number.", "error")
        return redirect(url_for("tools_page"))
    cfg = read_kv_file(TELEGRAM_CONF)
    if token:
        cfg["BOT_TOKEN"] = token
    if chat_id:
        cfg["CHAT_ID"] = chat_id
    write_kv_file(TELEGRAM_CONF, cfg)
    # v2.48: only restart the bot when a token is configured —
    # restarting a token-less bot just crash-loops it.
    if cfg.get("BOT_TOKEN"):
        service_action("autovpn-telegram", "restart")
        flash("Telegram settings saved and the bot service restarted.", "success")
    else:
        flash("Telegram settings saved (no bot token set — the bot was not started).", "success")
    return redirect(url_for("tools_page"))


@app.route("/tools/change-password", methods=["POST"])
@login_required
def change_webui_password():
    """Change the Web UI admin password from Tools, as the installer
    promises ("Tools > Change Web UI password"). The new hash is
    written to /etc/vpn/webui.conf (mode 600) and applied in memory
    at once, so no panel restart is needed and the session stays
    logged in."""
    current = request.form.get("current_password", "")
    new = request.form.get("new_password", "")
    confirm = request.form.get("confirm_password", "")
    if not check_password_hash(WEBUI_CFG["WEBUI_PASS_HASH"], current):
        flash("Current password is incorrect.", "error")
    elif len(new) < 8:
        flash("New password must be at least 8 characters.", "error")
    elif new != confirm:
        flash("New password and confirmation do not match.", "error")
    else:
        cfg = read_kv_file(WEBUI_CONF)
        cfg["WEBUI_PASS_HASH"] = generate_password_hash(new)
        try:
            write_kv_file(WEBUI_CONF, cfg)
        except OSError as exc:
            flash("Could not save the new password: %s" % exc, "error")
            return redirect(url_for("tools_page"))
        WEBUI_CFG["WEBUI_PASS_HASH"] = cfg["WEBUI_PASS_HASH"]
        # Invalidate every other session: rotate the secret key so
        # cookies signed with the old key stop verifying, then
        # re-issue this session so the admin stays logged in.
        try:
            rotate_secret_key()
        except OSError as exc:
            flash("Password changed, but the session key could not "
                  "be rotated (%s). Other sessions stay valid until "
                  "the panel restarts." % exc, "error")
            return redirect(url_for("tools_page"))
        session.clear()
        session["logged_in"] = True
        session["username"] = WEBUI_CFG["WEBUI_USER"]
        flash("Web UI password changed. It takes effect immediately.",
              "success")
    return redirect(url_for("tools_page"))


@app.route("/tools/domain", methods=["POST"])
@login_required
def edit_domain():
    domain = request.form.get("domain", "").strip().lower()
    if not re.match(r"^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", domain):
        flash("Invalid domain name.", "error")
        return redirect(url_for("tools_page"))
    try:
        with open(DOMAIN_FILE, "w", encoding="utf-8") as fh:
            fh.write(domain + "\n")
        # v2.48: installers read /root/domain, the panel read
        # /etc/xray/domain — changing only one left the two out of
        # sync and the next install re-issued for the old domain.
        with open("/root/domain", "w", encoding="utf-8") as fh:
            fh.write(domain + "\n")
    except OSError as exc:
        flash("Could not write the domain file: %s" % exc, "error")
        return redirect(url_for("tools_page"))
    # v2.52: update nginx server_name too (CLI domain.sh does this;
    # the panel never did, so nginx kept answering the old name).
    try:
        with open("/etc/nginx/conf.d/xray.conf", "r", encoding="utf-8") as fh:
            nginx_conf = fh.read()
        nginx_conf = re.sub(r"server_name [^;]*;",
                            "server_name %s;" % domain, nginx_conf)
        with open("/etc/nginx/conf.d/xray.conf", "w", encoding="utf-8") as fh:
            fh.write(nginx_conf)
    except OSError:
        pass
    # v2.48: offer/trigger a certificate renewal for the new domain
    # — without it Xray keeps serving the old domain's cert.
    # v2.52: renew BEFORE restarting, and restart only on success —
    # the old code restarted unconditionally even when renewal failed.
    _found, _ok, _out = run_cli_tool("cert-renew.sh", [domain])
    if _found and not _ok:
        flash("Domain changed to %s, but the certificate renewal failed (%s). Xray and Nginx were NOT restarted — run Tools > Renew Certificate." % (domain, _out.strip()), "error")
        return redirect(url_for("tools_page"))
    service_action("xray", "restart")
    service_action("nginx", "restart")
    if _found and _ok:
        flash("Domain changed to %s. Certificate renewed; Xray and Nginx restarted." % domain, "success")
    else:
        flash("Domain changed to %s. Xray and Nginx restarted (cert-renew.sh not found — renew the certificate manually)." % domain, "success")
    return redirect(url_for("tools_page"))


@app.route("/tools/backup", methods=["POST"])
@login_required
def backup():
    for target in BACKUP_DIRS:
        if not os.path.exists(target):
            flash("Backup failed: %s does not exist." % target, "error")
            return redirect(url_for("tools_page"))
    try:
        if os.path.exists(BACKUP_ZIP):
            os.remove(BACKUP_ZIP)
        import zipfile
        with zipfile.ZipFile(BACKUP_ZIP, "w", zipfile.ZIP_DEFLATED) as zf:
            for target in BACKUP_DIRS:
                for root, _dirs, files in os.walk(target):
                    for fname in files:
                        fpath = os.path.join(root, fname)
                        zf.write(fpath, os.path.relpath(fpath, "/"))
    except Exception as exc:  # noqa: BLE001 - report any archive failure
        flash("Backup failed: %s" % exc, "error")
        return redirect(url_for("tools_page"))
    flash("Backup created: %s" % BACKUP_ZIP, "success")
    return redirect(url_for("tools_page"))


@app.route("/tools/restore", methods=["POST"])
@login_required
def restore():
    uploaded = request.files.get("backup_file")
    if not uploaded or not uploaded.filename:
        flash("Please choose a backup zip file to upload.", "error")
        return redirect(url_for("tools_page"))
    if not uploaded.filename.lower().endswith(".zip"):
        flash("Only .zip backup files are accepted.", "error")
        return redirect(url_for("tools_page"))
    if request.content_length and request.content_length > RESTORE_MAX_BYTES:
        flash("Backup file is too large (limit %d MB)."
              % (RESTORE_MAX_BYTES // (1024 * 1024)), "error")
        return redirect(url_for("tools_page"))
    # Unique temp path (mkstemp), not a fixed /tmp path — a fixed
    # path lets another local user pre-place or swap the file.
    fd, tmp_path = tempfile.mkstemp(prefix="autovpn-restore-",
                                    suffix=".zip", dir="/tmp")
    os.close(fd)
    try:
        uploaded.save(tmp_path)
        if os.path.getsize(tmp_path) > RESTORE_MAX_BYTES:
            raise ValueError("Backup file is too large (limit %d MB)."
                             % (RESTORE_MAX_BYTES // (1024 * 1024)))
        # v2.47: no shutil.unpack_archive to "/" — a crafted zip could
        # write anywhere (Zip Slip). Validate every member: relative
        # path, no "..", inside the backup dirs, and no symlinks.
        # v2.52: the allowlist follows BACKUP_DIRS (backup now covers
        # zivpn, openvpn and nginx/conf.d too).
        import zipfile
        allowed = tuple(d.lstrip("/") + "/" for d in BACKUP_DIRS)
        with zipfile.ZipFile(tmp_path) as zf:
            for member in zf.infolist():
                name = member.filename
                if os.path.isabs(name) or ".." in name.split("/"):
                    raise ValueError("Unsafe member in backup: %s" % name)
                if not name.startswith(allowed):
                    raise ValueError("Backup member outside allowed paths: %s" % name)
                if (member.external_attr >> 16) & 0o170000 == 0o120000:
                    raise ValueError("Symlink member in backup: %s" % name)
            zf.extractall("/")
    except Exception as exc:  # noqa: BLE001 - report any restore failure
        flash("Restore failed: %s" % exc, "error")
        return redirect(url_for("tools_page"))
    finally:
        if os.path.exists(tmp_path):
            os.remove(tmp_path)
    # v2.52: restart every service whose files a restore touches, not
    # just Xray — restored WireGuard/OpenVPN/panel configs do not take
    # effect until those services restart. The panel (and bot)
    # restart themselves last, delayed, so this HTTP response is
    # sent before the process dies.
    for unit in ("xray", "nginx", "wg-quick@wg0", "openvpn-server@server"):
        service_action(unit, "restart")
    run_cmd(["bash", "-c",
             "nohup bash -c 'sleep 2; systemctl restart autovpn-webui autovpn-telegram' >/dev/null 2>&1 &"])
    flash("Backup restored; Xray, Nginx, WireGuard and OpenVPN restarted (panel and bot will restart in a few seconds).", "success")
    return redirect(url_for("tools_page"))


@app.route("/tools/service-toggle", methods=["POST"])
@login_required
def service_toggle():
    unit = request.form.get("service", "").strip()
    action = request.form.get("action", "").strip()
    ok, msg = service_action(unit, action)
    flash(msg, "success" if ok else "error")
    return redirect(url_for("tools_page"))


# -------------------------------------------------------------------- main

if __name__ == "__main__":
    try:
        port = int(WEBUI_CFG.get("WEBUI_PORT", "18080"))
    except ValueError:
        port = 18080
    bind = WEBUI_CFG.get("WEBUI_BIND", "127.0.0.1")
    app.run(host=bind, port=port)
