#!/usr/bin/env python3
# 2026//ddftwb
"""Shared CLI/bot account operations for the existing sing-box inbounds.

The JSON mode reads one request from stdin. Passwords never belong in argv.
Only sing-box files are mutated; Xray and third-party panels are independent.
"""
import argparse
import copy
from datetime import date, timedelta
import fcntl
import ipaddress
import json
import os
from pathlib import Path
import pwd
import re
import secrets
import string
import subprocess
import sys
import tempfile
import time
from urllib.parse import quote
import uuid

PROTOCOLS = {"anytls": ("users.db", "anytls-in", 3),
             "tuic": ("tuic-users.db", "tuic-in", 4)}
USERNAME = re.compile(r"[A-Za-z0-9_-]{3,32}")


class AccountError(Exception):
    """An account operation failed without a success claim."""


class Manager:
    def __init__(self, root=Path("/"), runner=subprocess.run):
        self.root = Path(root)
        self.directory = self.root / "etc/sing-box"
        self.config = self.directory / "config.json"
        self.records = self.root / "etc/vpn/users"
        self.runner = runner

    def command(self, args):
        try:
            result = self.runner(args, capture_output=True, text=True, timeout=45)
        except (OSError, subprocess.TimeoutExpired) as exc:
            raise AccountError("Could not run %s: %s" % (args[0], type(exc).__name__)) from exc
        return result.returncode == 0

    def database(self, protocol, locked=False):
        name = PROTOCOLS[protocol][0] + (".locked" if locked else "")
        path = self.directory / name
        rows = []
        if path.exists():
            for line in path.read_text().splitlines():
                if not line.strip():
                    continue
                row = line.split()
                if len(row) != PROTOCOLS[protocol][2] or not USERNAME.fullmatch(row[0]):
                    raise AccountError("Malformed account database: %s" % path)
                if row[-1] != "unlimited":
                    date.fromisoformat(row[-1])
                if protocol == "tuic":
                    uuid.UUID(row[1])
                if any(previous[0] == row[0] for previous in rows):
                    raise AccountError("Duplicate username in %s" % path)
                rows.append(row)
        return path, rows

    def record(self, username, protocol, row):
        path = self.records / (username + ".json")
        if path.exists():
            rec = json.loads(path.read_text())
            if not isinstance(rec, dict) or rec.get("username") != username or rec.get("protocol") != protocol:
                raise AccountError("The user record belongs to another account or protocol.")
        else:
            rec = {"username": username, "protocol": protocol,
                   "uuid": row[1] if protocol == "tuic" else "",
                   "expiry": row[-1], "data_limit_gb": 0, "conn_limit": 0,
                   "created": date.today().isoformat()}
        return path, rec

    def details(self, protocol, row):
        username = row[0]
        password = row[-2]
        host = ""
        if protocol == "anytls":
            settings = self.root / "etc/vpn/anytls.conf"
            if settings.exists():
                for line in settings.read_text().splitlines():
                    key, sep, value = line.partition("=")
                    if sep and key.strip() == "ANYTLS_DOMAIN":
                        host = value.strip().strip("\"'")
        domain = self.root / "etc/xray/domain"
        main = domain.read_text().strip() if domain.exists() else ""
        if protocol == "anytls" and host.lower().rstrip(".") == main.lower().rstrip("."):
            host = ""
        if not host and protocol != "anytls":
            host = main
        try:
            ipaddress.ip_address(host)
            valid_host = True
        except ValueError:
            valid_host = bool(re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?", host))
        result = {"core": "sing-box", "protocol": protocol, "username": username,
                  "password": password, "expiry": row[-1], "link": ""}
        if protocol == "tuic":
            result["uuid"] = row[1]
        if valid_host:
            address = "[" + host + "]" if ":" in host else host
            if protocol == "anytls":
                result["link"] = "anytls://%s@%s:443/?sni=%s#%s" % (
                    quote(password, safe=""), address, quote(host, safe=""), quote(username, safe=""))
            else:
                result["link"] = "tuic://%s:%s@%s:9443?congestion_control=bbr&alpn=h3&sni=%s&udp_relay_mode=native&allow_insecure=0#%s" % (
                    row[1], quote(password, safe=""), address, quote(host, safe=""), quote(username, safe=""))
        else:
            result["warning"] = ("A distinct AnyTLS domain must be configured; no import link was generated."
                                 if protocol == "anytls" else "Domain is not configured; no import link was generated.")
        return result

    @staticmethod
    def encoded(value):
        return (json.dumps(value, indent=2) + "\n").encode()

    @staticmethod
    def write_private(path, data, suffix=".tmp"):
        fd, name = tempfile.mkstemp(prefix=".autovpn-", suffix=suffix, dir=path.parent)
        try:
            with os.fdopen(fd, "wb") as handle:
                handle.write(data)
            return Path(name)
        except BaseException:
            Path(name).unlink(missing_ok=True)
            raise

    def apply(self, changes, restart):
        """Stage all files, validate, commit and restore every changed file on failure."""
        stages, backups, committed, keep = {}, {}, [], set()
        restart_attempted = False
        try:
            for path, data in changes.items():
                path.parent.mkdir(parents=True, exist_ok=True)
                if data is not None:
                    stages[path] = self.write_private(path, data, ".json" if path == self.config else ".tmp")
                backups[path] = self.write_private(path, path.read_bytes()) if path.exists() else None
            if self.config in stages:
                if not self.command(["sing-box", "check", "-c", str(stages[self.config])]):
                    raise AccountError("sing-box rejected the candidate configuration; live files are unchanged.")
                if self.config.exists():
                    backup = self.config.with_suffix(".json.bak")
                    saved = self.write_private(backup, self.config.read_bytes())
                    try:
                        os.replace(saved, backup)
                    finally:
                        saved.unlink(missing_ok=True)
            for path, data in changes.items():
                if data is None:
                    path.unlink(missing_ok=True)
                else:
                    os.replace(stages[path], path)
                committed.append(path)
            if restart:
                restart_attempted = True
                if not self.command(["systemctl", "restart", "sing-box"]) or not self.command(["systemctl", "is-active", "--quiet", "sing-box"]):
                    raise AccountError("sing-box failed to restart.")
        except (OSError, AccountError) as exc:
            problems = []
            for path in reversed(committed):
                backup = backups[path]
                try:
                    if backup is None:
                        path.unlink(missing_ok=True)
                    else:
                        os.replace(backup, path)
                except OSError:
                    if backup:
                        keep.add(backup)
                    problems.append("Restore failed for %s; recovery file: %s" % (path, backup or "none (new file)"))
            if restart_attempted:
                try:
                    if not self.command(["systemctl", "restart", "sing-box"]) or not self.command(["systemctl", "is-active", "--quiet", "sing-box"]):
                        problems.append("sing-box is still unavailable; check systemctl status sing-box.")
                except AccountError as recovery_error:
                    problems.append(str(recovery_error))
            message = str(exc)
            if committed and not problems:
                message += " The previous files were restored."
            raise AccountError(" ".join([message] + problems)) from exc
        finally:
            for path in list(stages.values()) + [p for p in backups.values() if p]:
                if path not in keep:
                    path.unlink(missing_ok=True)

    def execute(self, request):
        action = request.get("action")
        protocol = request.get("protocol")
        if action not in ("list", "show", "create", "trial", "renew", "delete", "expire", "rebuild"):
            raise AccountError("Unknown account action.")
        if action != "expire" and protocol not in PROTOCOLS:
            raise AccountError("Unknown sing-box protocol.")
        if type(request.get("no_restart", False)) is not bool or (request.get("no_restart") and action != "rebuild"):
            raise AccountError("Only a rebuild may defer the service restart.")
        if action == "rebuild":
            self.directory.mkdir(parents=True, exist_ok=True)
        elif not self.config.is_file():
            if action == "expire":
                managed = [json.loads(p.read_text()) for p in self.records.glob("*.json")]
                if not any(isinstance(r, dict) and r.get("protocol") in PROTOCOLS for r in managed):
                    return {"ok": True, "expired": 0}
            raise AccountError("sing-box is not configured. Install the protocol first.")
        # A stable lock inode coordinates the CLI, bot and account expiry sweep.
        with (self.directory / ".users.lock").open("a") as lock:
            os.chmod(lock.name, 0o600)
            deadline = time.monotonic() + 15
            while True:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    if time.monotonic() >= deadline:
                        raise AccountError("Another sing-box account operation is running. Try again shortly.")
                    time.sleep(0.1)
            return self._execute(request)

    @staticmethod
    def clients(protocol, rows):
        return [{"name": r[0], "password": r[-2],
                 **({"uuid": r[1]} if protocol == "tuic" else {})} for r in rows]

    @staticmethod
    def default_inbound(protocol):
        inbound = {"type": protocol, "tag": PROTOCOLS[protocol][1],
                   "listen": "127.0.0.1" if protocol == "anytls" else "0.0.0.0",
                   "listen_port": 14443 if protocol == "anytls" else 9443,
                   "users": [], "tls": {"enabled": True,
                   "certificate_path": "/etc/xray/cert.crt",
                   "key_path": "/etc/xray/private.key"}}
        if protocol == "tuic":
            inbound.update(congestion_control="bbr", auth_timeout="3s",
                           zero_rtt_handshake=False, heartbeat="10s")
            inbound["tls"]["alpn"] = ["h3"]
        return inbound

    def rebuild(self, cfg, databases, requested, no_restart):
        """Rebuild managed user arrays while retaining other sing-box settings."""
        for protocol in PROTOCOLS:
            inbounds = [i for i in cfg["inbounds"] if i.get("tag") == PROTOCOLS[protocol][1]]
            if len(inbounds) > 1 or (inbounds and inbounds[0].get("type") != protocol):
                raise AccountError("Invalid or duplicate %s inbound tag." % protocol)
            marker = self.root / ("etc/vpn/anytls.conf" if protocol == "anytls" else "etc/vpn/tuic-installed")
            installed = (requested == protocol or inbounds or marker.exists()
                         or any(databases[protocol, locked][1] for locked in (False, True)))
            if not installed:
                continue
            if not inbounds:
                inbounds = [self.default_inbound(protocol)]
                cfg["inbounds"].append(inbounds[0])
            inbounds[0]["users"] = self.clients(protocol, databases[protocol, False][1])
        self.apply({self.config: self.encoded(cfg)}, restart=not no_restart)
        return {"ok": True, "message": "sing-box configuration rebuilt and validated.%s" % (
            " Service restart deferred to the installer." if no_restart else "")}

    def _execute(self, request):
        action, protocol = request["action"], request.get("protocol")
        cfg = json.loads(self.config.read_text()) if self.config.exists() else {"inbounds": []}
        if not isinstance(cfg, dict) or not isinstance(cfg.get("inbounds"), list) or not all(isinstance(i, dict) for i in cfg["inbounds"]):
            raise AccountError("Malformed sing-box configuration.")
        cfg = copy.deepcopy(cfg)
        databases = {(p, locked): self.database(p, locked) for p in PROTOCOLS for locked in (False, True)}
        names = [r[0] for _, rows in databases.values() for r in rows]
        if len(names) != len(set(names)):
            raise AccountError("A username occurs in multiple active, locked or protocol databases. Repair the duplicate first.")
        if action == "rebuild":
            return self.rebuild(cfg, databases, protocol, request.get("no_restart", False))
        if action == "list":
            return {"ok": True, "users": [{"username": r[0], "protocol": protocol, "expiry": r[-1], "locked": locked}
                    for locked in (False, True) for r in databases[protocol, locked][1]]}
        username = request.get("username", "")
        if action not in ("trial", "expire") and (not isinstance(username, str) or not USERNAME.fullmatch(username)):
            raise AccountError("Use a username of 3-32 letters, digits, _ or -.")
        changes, result = {}, {"ok": True, "core": "sing-box"}
        targets = []
        if action == "expire":
            for path in sorted(self.records.glob("*.json")):
                rec = json.loads(path.read_text())
                if isinstance(rec, dict) and rec.get("protocol") in PROTOCOLS and rec.get("expiry") not in (None, "", "unlimited"):
                    if date.fromisoformat(rec["expiry"]) < date.today():
                        if not USERNAME.fullmatch(path.stem) or rec.get("username") != path.stem:
                            raise AccountError("Malformed user record: %s" % path)
                        targets.append((rec["protocol"], path.stem))
            if not targets:
                return {"ok": True, "expired": 0}
        elif action in ("create", "trial"):
            days = request.get("days", 1 if action == "trial" else 0)
            if type(days) is not int or not 0 <= days <= 3650:
                raise AccountError("Days must be an integer from 0 to 3650.")
            if action == "trial":
                days = 1
                username = "trial" + secrets.token_hex(4)
            if (self.records / (username + ".json")).exists() or any(r[0] == username for _, rows in databases.values() for r in rows):
                raise AccountError("Username already exists.")
            try:
                pwd.getpwnam(username)
            except KeyError:
                pass
            else:
                raise AccountError("Username already exists as a system account.")
            password = request.get("password", "") or "".join(secrets.choice(string.ascii_letters + string.digits) for _ in range(24))
            if not isinstance(password, str) or not re.fullmatch(r"[A-Za-z0-9]{1,64}", password):
                raise AccountError("Password must contain 1-64 letters or digits.")
            expiry = (date.today() + timedelta(days=days)).isoformat() if days else "unlimited"
            row = [username, password, expiry] if protocol == "anytls" else [username, str(uuid.uuid4()), password, expiry]
            databases[protocol, False][1].append(row)
            path, rec = self.record(username, protocol, row)
            changes[path] = self.encoded(rec)
            result["user"] = self.details(protocol, row)
        else:
            rows = [r for locked in (False, True) for r in databases[protocol, locked][1] if r[0] == username]
            if len(rows) != 1:
                raise AccountError("User not found, or present in both active and locked databases.")
            row = rows[0]
            path, rec = self.record(username, protocol, row)
            if action == "show":
                return {"ok": True, "user": self.details(protocol, row)}
            if action == "renew":
                days = request.get("days")
                if type(days) is not int or not 1 <= days <= 3650:
                    raise AccountError("Renewal days must be an integer from 1 to 3650.")
                previous = rec.get("expiry") or row[-1]
                base = date.today() if previous == "unlimited" else max(date.today(), date.fromisoformat(previous))
                row[-1] = (base + timedelta(days=days)).isoformat()
                rec["expiry"] = row[-1]
                changes[path] = self.encoded(rec)
                result["user"] = self.details(protocol, row)
            elif action == "delete":
                targets.append((protocol, username))
        for proto, user in targets:
            for locked in (False, True):
                path, rows = databases[proto, locked]
                databases[proto, locked] = path, [r for r in rows if r[0] != user]
            record = self.records / (user + ".json")
            if record.exists():
                rec = json.loads(record.read_text())
                if not isinstance(rec, dict) or rec.get("protocol") != proto or rec.get("username") != user:
                    raise AccountError("The user record belongs to another account or protocol.")
            for path in (record, self.records / (user + ".locked"), self.root / "etc/vpn/usage" / (user + ".json")):
                if path.exists():
                    changes[path] = None
        affected = {p for p, _ in targets} or {protocol}
        for (proto, locked), (path, rows) in databases.items():
            if proto in affected and (rows or path.exists()):
                data = "".join(" ".join(r) + "\n" for r in rows).encode()
                if not path.exists() or path.read_bytes() != data:
                    changes[path] = data
        restart = action != "renew"
        if restart:
            for proto in affected:
                tag = PROTOCOLS[proto][1]
                inbounds = [i for i in cfg["inbounds"] if i.get("tag") == tag]
                if len(inbounds) != 1 or inbounds[0].get("type") != proto:
                    raise AccountError("Expected one %s inbound. Install or repair the protocol first." % proto)
                inbounds[0]["users"] = self.clients(proto, databases[proto, False][1])
            # Install config last. No Xray, Nginx or 3x-ui files are touched.
            changes[self.config] = self.encoded(cfg)
        self.apply(changes, restart)
        if action == "expire":
            result["expired"] = len(targets)
        result["message"] = "sing-box account operation completed: %s." % action
        return result


def main():
    json_mode = "--json" in sys.argv[1:]
    try:
        if sys.argv[1:] == ["--json"]:
            req = json.load(sys.stdin)
            if not isinstance(req, dict):
                raise AccountError("The request must be a JSON object.")
        else:
            parser = argparse.ArgumentParser(description=__doc__)
            parser.add_argument("action", choices=("list", "show", "create", "trial", "renew", "delete", "expire", "rebuild"))
            parser.add_argument("protocol", nargs="?", choices=tuple(PROTOCOLS))
            parser.add_argument("username", nargs="?", default="")
            parser.add_argument("days", nargs="?", type=int)
            parser.add_argument("--json", action="store_true")
            parser.add_argument("--no-restart", action="store_true", help="Validate and install a rebuild before the installer starts the service")
            req = vars(parser.parse_args())
            if req["days"] is None:
                req.pop("days")
            req["password"] = os.environ.get("AUTOVPN_SINGBOX_PASSWORD", "")
        result = Manager().execute(req)
    except (AccountError, OSError, ValueError, TypeError) as exc:
        result = {"ok": False, "message": str(exc)}
    if json_mode:
        print(json.dumps(result))
    elif not result["ok"]:
        print("ERROR: " + result["message"], file=sys.stderr)
    else:
        print(result.get("message", "sing-box accounts"))
        for user in result.get("users", []):
            print("%s | %s%s" % (user["username"], user["expiry"], " (locked)" if user["locked"] else ""))
        for key, value in result.get("user", {}).items():
            print("%-12s : %s" % (key.replace("_", " ").title(), value))
        if "expired" in result:
            print("Expired accounts removed: %d" % result["expired"])
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
