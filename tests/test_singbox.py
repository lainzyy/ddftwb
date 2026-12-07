# 2026//ddftwb
"""Sandbox CLI/bot regressions; no real config, service or Telegram call is used."""
import ast
from concurrent.futures import ThreadPoolExecutor
from datetime import date, datetime, timedelta
import fcntl
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("singbox_users", ROOT / "tools/singbox-users.py")
sb = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(sb)


def bot_functions():
    """Load production functions without reading Telegram secrets or polling."""
    tree = ast.parse((ROOT / "webui/telegram_bot.py").read_text())
    namespace = dict(json=json, os=os, re=re, subprocess=subprocess,
                     date=date, datetime=datetime, timedelta=timedelta,
                     COPYRIGHT="2026//ddftwb", STATES={}, USERNAME_RE=re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{2,31}"),
                     SINGBOX_USERNAME_RE=sb.USERNAME)
    for node in tree.body:
        if isinstance(node, ast.FunctionDef):
            exec(compile(ast.Module(body=[node], type_ignores=[]), "telegram_bot.py", "exec"), namespace)
    namespace["BACK_KEYBOARD"] = namespace["keyboard"]([[("Back", "menu:main")]])
    return namespace


class Sandbox(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="autovpn-singbox-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.directory = self.root / "etc/sing-box"
        self.directory.mkdir(parents=True)
        self.records = self.root / "etc/vpn/users"
        self.records.mkdir(parents=True)
        self.config = self.directory / "config.json"
        self.config.write_text(json.dumps({
            "log": {"level": "warn"},
            "route": {"final": "direct"},
            "outbounds": [{"type": "direct", "tag": "direct"}],
            "inbounds": [sb.Manager.default_inbound(p) for p in sb.PROTOCOLS]
                        + [{"tag": "custom", "type": "mixed", "listen_port": 1234}],
        }))
        xray = self.root / "etc/xray"
        xray.mkdir()
        (xray / "domain").write_text("review.invalid\n")
        (xray / "config.json").write_text('{"untouched": "xray"}\n')
        (self.root / "etc/vpn/anytls.conf").write_text('ANYTLS_DOMAIN="anytls.review.invalid"\n')
        self.calls = []
        self.fail_check = False
        self.fail_restart = 0
        self.fail_active = 0
        self.manager = sb.Manager(self.root, self.runner)
        lookup = patch.object(sb.pwd, "getpwnam", side_effect=KeyError)
        lookup.start()
        self.addCleanup(lookup.stop)

    def runner(self, args, **kwargs):
        self.calls.append(args)
        rc = 0
        if args[:2] == ["sing-box", "check"]:
            candidate = Path(args[-1])
            self.assertEqual(candidate.stat().st_mode & 0o777, 0o600)
            json.loads(candidate.read_text())
            rc = int(self.fail_check)
        elif args[:2] == ["systemctl", "restart"]:
            if self.fail_restart:
                self.fail_restart -= 1
                rc = 1
        elif args[:2] == ["systemctl", "is-active"]:
            if self.fail_active:
                self.fail_active -= 1
                rc = 1
        else:
            self.fail("Unexpected command: %s" % args)
        return subprocess.CompletedProcess(args, rc, "", "")

    def request(self, action, protocol="anytls", username="alice", **kwargs):
        return self.manager.execute(dict(action=action, protocol=protocol,
                                         username=username, **kwargs))

    def user_record(self, username):
        return json.loads((self.records / (username + ".json")).read_text())

    def clients(self, protocol):
        return next(i["users"] for i in json.loads(self.config.read_text())["inbounds"]
                    if i["tag"] == sb.PROTOCOLS[protocol][1])

    def snapshot(self):
        return {str(p.relative_to(self.root)): p.read_bytes() for p in self.root.rglob("*")
                if p.is_file() and p.name != ".users.lock" and p.name != "config.json.bak"}

    def no_stages(self):
        self.assertFalse(list(self.root.rglob(".autovpn-*")))

    def parked(self, protocol, username):
        self.request("create", protocol, username, days=30)
        path = self.directory / sb.PROTOCOLS[protocol][0]
        lines = path.read_text().splitlines(True)
        line = next(s for s in lines if s.split()[0] == username)
        path.write_text("".join(s for s in lines if s != line))
        with path.with_name(path.name + ".locked").open("a") as handle:
            handle.write(line)
        cfg = json.loads(self.config.read_text())
        for inbound in cfg["inbounds"]:
            if inbound["tag"] == sb.PROTOCOLS[protocol][1]:
                inbound["users"] = [u for u in inbound["users"] if u["name"] != username]
        self.config.write_text(json.dumps(cfg))
        (self.records / (username + ".locked")).touch()


class AccountTests(Sandbox):
    def test_create_both_protocols_preserves_unrelated_configuration(self):
        original = json.loads(self.config.read_text())
        for protocol, username in (("anytls", "alice"), ("tuic", "bravo")):
            result = self.request("create", protocol, username, days=7)
            user = result["user"]
            self.assertEqual(user["core"], "sing-box")
            self.assertEqual(len(user["password"]), 24)
            self.assertEqual(user["expiry"], (date.today() + timedelta(days=7)).isoformat())
            self.assertNotIn("password", self.user_record(username))
            self.assertNotIn(user["password"], json.dumps(self.calls))
            for path in (self.config, self.records / (username + ".json"),
                         self.directory / sb.PROTOCOLS[protocol][0]):
                self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        current = json.loads(self.config.read_text())
        for key in ("log", "route", "outbounds"):
            self.assertEqual(current[key], original[key])
        self.assertEqual(current["inbounds"][-1], original["inbounds"][-1])
        self.assertEqual(self.clients("anytls")[0]["name"], "alice")
        self.assertEqual(self.clients("tuic")[0]["name"], "bravo")
        self.assertEqual((self.root / "etc/xray/config.json").read_text(), '{"untouched": "xray"}\n')
        self.no_stages()

    def test_trial_generates_credentials_and_one_day(self):
        user = self.request("trial", "tuic")["user"]
        self.assertRegex(user["username"], r"^trial[0-9a-f]{8}$")
        self.assertEqual(user["expiry"], (date.today() + timedelta(days=1)).isoformat())
        self.assertEqual(str(sb.uuid.UUID(user["uuid"])), user["uuid"])

    def test_username_uniqueness_is_exact_and_cross_protocol(self):
        self.request("create", username="alice-other")
        self.request("create", username="alice")
        before = self.snapshot()
        with self.assertRaisesRegex(sb.AccountError, "already exists"):
            self.request("create", "tuic", "alice")
        self.assertEqual(before, self.snapshot())
        self.assertEqual({u["name"] for u in self.clients("anytls")}, {"alice", "alice-other"})

    def test_system_account_collision_fails(self):
        before = self.snapshot()
        with patch.object(sb.pwd, "getpwnam", return_value=object()):
            with self.assertRaisesRegex(sb.AccountError, "system account"):
                self.request("create")
        self.assertEqual(before, self.snapshot())

    def test_invalid_input_does_not_change_files(self):
        before = self.snapshot()
        requests = [dict(action="create", protocol="xray", username="alice"),
                    dict(action="create", protocol="anytls", username="../alice"),
                    dict(action="create", protocol="anytls", username="alice", days=-1),
                    dict(action="create", protocol="anytls", username="alice", days=True),
                    dict(action="create", protocol="anytls", username="alice", days=3651),
                    dict(action="create", protocol="anytls", username="alice", password="two words"),
                    dict(action="create", protocol="anytls", username="alice", no_restart=True)]
        for req in requests:
            with self.subTest(req=req):
                with self.assertRaises(sb.AccountError):
                    self.manager.execute(req)
                self.assertEqual(before, self.snapshot())

    def test_show_encodes_existing_credentials_and_quoted_domain(self):
        self.request("create", password="MiXeD123")
        db = self.directory / "users.db"
        db.write_text(db.read_text().replace("MiXeD123", "MiXeD?@:/#%"))
        before = self.snapshot()
        user = self.request("show")["user"]
        link = urlsplit(user["link"])
        self.assertEqual(unquote(link.username), "MiXeD?@:/#%")
        self.assertEqual(link.hostname, "anytls.review.invalid")
        self.assertEqual(before, self.snapshot())

    def test_anytls_link_requires_a_distinct_configured_sni(self):
        self.request("create")
        settings = self.root / "etc/vpn/anytls.conf"
        for value in (None, "ANYTLS_DOMAIN=review.invalid\n"):
            with self.subTest(settings=value):
                if value is None:
                    settings.unlink()
                else:
                    settings.write_text(value)
                user = self.request("show")["user"]
                self.assertEqual(user["link"], "")
                self.assertIn("distinct AnyTLS domain", user["warning"])

    def test_renew_synchronizes_db_and_record_without_restart(self):
        self.request("create", days=30)
        path = self.records / "alice.json"
        record = self.user_record("alice")
        record["created"] = "2020-01-02"
        record["custom"] = "retained"
        path.write_text(json.dumps(record))
        old_cfg = self.config.read_bytes()
        self.calls.clear()
        user = self.request("renew", days=7)["user"]
        self.assertEqual(user["expiry"], (date.today() + timedelta(days=37)).isoformat())
        self.assertEqual(self.user_record("alice")["expiry"], user["expiry"])
        self.assertTrue((self.directory / "users.db").read_text().rstrip().endswith(user["expiry"]))
        self.assertEqual(self.user_record("alice")["custom"], "retained")
        self.assertEqual(self.user_record("alice")["created"], "2020-01-02")
        self.assertEqual(self.config.read_bytes(), old_cfg)
        self.assertFalse(self.calls)

    def test_renew_unlimited_legacy_row_creates_missing_record(self):
        self.request("create")
        (self.records / "alice.json").unlink()
        result = self.request("renew", days=7)
        self.assertEqual(result["user"]["expiry"], (date.today() + timedelta(days=7)).isoformat())

    def test_renew_and_delete_parked_user(self):
        self.parked("tuic", "alice")
        self.request("renew", "tuic", days=7)
        self.assertTrue(self.request("list", "tuic")["users"][0]["locked"])
        usage = self.root / "etc/vpn/usage/alice.json"
        usage.parent.mkdir()
        usage.write_text("{}")
        self.request("delete", "tuic")
        self.assertFalse(self.request("list", "tuic")["users"])
        self.assertFalse((self.records / "alice.json").exists())
        self.assertFalse((self.records / "alice.locked").exists())
        self.assertFalse(usage.exists())
        self.assertFalse(self.clients("tuic"))

    def test_missing_inbound_fails_before_any_write(self):
        self.config.write_text('{"inbounds": []}')
        before = self.snapshot()
        with self.assertRaisesRegex(sb.AccountError, "Install or repair"):
            self.request("create")
        self.assertEqual(before, self.snapshot())

    def test_malformed_database_and_duplicate_fail_closed(self):
        self.request("create")
        db = self.directory / "users.db"
        original = db.read_text()
        for value in ("alice missing\n", original + original):
            db.write_text(value)
            before = self.snapshot()
            with self.assertRaises(sb.AccountError):
                self.request("delete")
            self.assertEqual(before, self.snapshot())
        db.write_text(original)
        (self.directory / "tuic-users.db.locked").write_text(
            "alice 01234567-89ab-4cde-8fab-0123456789ab example unlimited\n")
        with self.assertRaisesRegex(sb.AccountError, "multiple"):
            self.request("delete")


class ApplyTests(Sandbox):
    def test_validation_failure_retains_every_file(self):
        self.request("create")
        self.fail_check = True
        before = self.snapshot()
        calls = len(self.calls)
        with self.assertRaisesRegex(sb.AccountError, "rejected"):
            self.request("delete")
        self.assertEqual(before, self.snapshot())
        self.assertEqual(len(self.calls), calls + 1)
        self.no_stages()

    def test_restart_and_inactive_failures_restore_every_file(self):
        self.request("create")
        for failure in ("fail_restart", "fail_active"):
            with self.subTest(failure=failure):
                setattr(self, failure, 1)
                before = self.snapshot()
                with self.assertRaisesRegex(sb.AccountError, "previous files were restored"):
                    self.request("delete")
                self.assertEqual(before, self.snapshot())
                self.no_stages()

    def test_partial_file_commit_is_rolled_back(self):
        before = self.snapshot()
        replace = os.replace
        failed = False

        def fail_config(source, destination):
            nonlocal failed
            if destination == self.config and not failed:
                failed = True
                raise OSError("simulated file replacement failure")
            return replace(source, destination)

        with patch.object(sb.os, "replace", side_effect=fail_config):
            with self.assertRaisesRegex(sb.AccountError, "previous files were restored"):
                self.request("create")
        self.assertEqual(before, self.snapshot())
        self.no_stages()

    def test_failed_recovery_retains_private_recovery_file(self):
        self.request("create")
        self.fail_restart = 1
        replace = os.replace
        applied = False

        def fail_restore(source, destination):
            nonlocal applied
            if destination == self.config:
                if applied:
                    raise OSError("simulated rollback failure")
                applied = True
            return replace(source, destination)

        with patch.object(sb.os, "replace", side_effect=fail_restore):
            with self.assertRaisesRegex(sb.AccountError, "Restore failed.*recovery file"):
                self.request("delete")
        files = list(self.directory.glob(".autovpn-*"))
        self.assertEqual(len(files), 1)
        self.assertEqual(files[0].stat().st_mode & 0o777, 0o600)
        self.assertIn('"alice"', files[0].read_text())

    def test_missing_validator_does_not_apply(self):
        before = self.snapshot()
        self.manager.runner = Mock(side_effect=FileNotFoundError)
        with self.assertRaisesRegex(sb.AccountError, "Could not run sing-box"):
            self.request("create")
        self.assertEqual(before, self.snapshot())
        self.no_stages()

    def test_renew_partial_failure_restores_record(self):
        self.request("create", days=7)
        before = self.snapshot()
        replace = os.replace
        db = self.directory / "users.db"
        failed = False

        def fail_db(source, destination):
            nonlocal failed
            if destination == db and not failed:
                failed = True
                raise OSError("simulated DB failure")
            return replace(source, destination)

        with patch.object(sb.os, "replace", side_effect=fail_db):
            with self.assertRaises(sb.AccountError):
                self.request("renew", days=7)
        self.assertEqual(before, self.snapshot())
        self.no_stages()


class ExpiryTests(Sandbox):
    def test_batch_expires_both_protocols_and_preserves_today(self):
        self.request("create", "anytls", "alice", days=7)
        self.parked("tuic", "bravo")
        self.request("create", "tuic", "today")
        for user in ("alice", "bravo", "today"):
            rec = self.user_record(user)
            rec["expiry"] = (date.today() - timedelta(days=int(user != "today"))).isoformat()
            (self.records / (user + ".json")).write_text(json.dumps(rec))
        self.calls.clear()
        self.assertEqual(self.request("expire")["expired"], 2)
        self.assertFalse((self.records / "alice.json").exists())
        self.assertFalse((self.records / "bravo.json").exists())
        self.assertTrue((self.records / "today.json").exists())
        self.assertFalse(self.clients("anytls"))
        self.assertEqual(self.clients("tuic")[0]["name"], "today")
        self.assertEqual(self.calls.count(["systemctl", "restart", "sing-box"]), 1)

    def test_failed_expiry_retains_records_for_retry(self):
        self.request("create")
        rec = self.user_record("alice")
        rec["expiry"] = "2000-01-01"
        (self.records / "alice.json").write_text(json.dumps(rec))
        self.fail_restart = 1
        before = self.snapshot()
        with self.assertRaises(sb.AccountError):
            self.request("expire")
        self.assertEqual(before, self.snapshot())
        self.assertEqual(self.request("expire")["expired"], 1)

    def test_expiry_without_singbox_is_noop_only_without_managed_accounts(self):
        self.config.unlink()
        (self.records / "ssh-user.json").write_text('{"protocol": "ssh"}')
        self.assertEqual(self.request("expire")["expired"], 0)
        (self.records / "alice.json").write_text('{"protocol": "anytls"}')
        with self.assertRaisesRegex(sb.AccountError, "not configured"):
            self.request("expire")


class RebuildTests(Sandbox):
    def test_fresh_rebuild_validates_and_defers_installer_restart(self):
        self.config.unlink()
        result = self.request("rebuild", no_restart=True)
        cfg = json.loads(self.config.read_text())
        self.assertEqual([i["tag"] for i in cfg["inbounds"]], ["anytls-in"])
        self.assertEqual(cfg["inbounds"][0]["users"], [])
        self.assertIn("deferred", result["message"])
        self.assertEqual(len(self.calls), 1)
        self.no_stages()

    def test_rebuild_keeps_unrelated_settings_and_both_databases(self):
        self.request("create", "anytls", "alice")
        self.request("create", "tuic", "bravo")
        before = json.loads(self.config.read_text())
        self.request("rebuild", "tuic", no_restart=True)
        self.assertEqual(json.loads(self.config.read_text()), before)

    def test_rebuild_restores_absence_on_first_restart_failure(self):
        self.config.unlink()
        self.fail_restart = 1
        with self.assertRaises(sb.AccountError):
            self.request("rebuild", "tuic")
        self.assertFalse(self.config.exists())
        self.no_stages()

    def test_rebuild_rejects_malformed_existing_config(self):
        self.config.write_text("broken config")
        before = self.snapshot()
        with self.assertRaises(ValueError):
            self.request("rebuild", no_restart=True)
        self.assertEqual(before, self.snapshot())


class ConcurrencyTests(Sandbox):
    def test_parallel_processes_preserve_all_updates(self):
        code = """
import importlib.util, pathlib, subprocess, sys
spec = importlib.util.spec_from_file_location('accounts', sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
def runner(args, **kwargs):
    return subprocess.CompletedProcess(args, 0, '', '')
manager = module.Manager(pathlib.Path(sys.argv[2]), runner)
manager.execute(dict(action='create', protocol=sys.argv[3], username=sys.argv[4]))
"""
        args = [("anytls" if i % 2 else "tuic", "parallel%02d" % i) for i in range(8)]

        def create(item):
            return subprocess.run([sys.executable, "-c", code, str(ROOT / "tools/singbox-users.py"),
                                   str(self.root), *item], capture_output=True, text=True, timeout=25)

        with ThreadPoolExecutor(max_workers=8) as executor:
            results = list(executor.map(create, args))
        for result in results:
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual({u["name"] for p in sb.PROTOCOLS for u in self.clients(p)}, {u for _, u in args})
        self.assertEqual(len(list(self.records.glob("*.json"))), len(args))
        self.no_stages()

    def test_busy_lock_fails_with_bounded_wait(self):
        before = self.snapshot()
        with (self.directory / ".users.lock").open("a") as handle:
            fcntl.flock(handle, fcntl.LOCK_EX)
            with patch.object(sb.time, "monotonic", side_effect=[0, 16]):
                with self.assertRaisesRegex(sb.AccountError, "Another sing-box"):
                    self.request("create")
        self.assertEqual(before, self.snapshot())


class CliTests(Sandbox):
    def test_json_stdin_and_environment_keep_password_out_of_argv(self):
        for argv, data in ((["accounts", "--json"], json.dumps(dict(action="create", protocol="anytls", username="alice"))),
                           (["accounts", "create", "tuic", "bravo", "08", "--json"], "")):
            out = io.StringIO()
            with patch.object(sb, "Manager", return_value=self.manager), patch.object(sb.sys, "argv", argv), \
                    patch.object(sb.sys, "stdin", io.StringIO(data)), patch.object(sb.sys, "stdout", out), \
                    patch.dict(os.environ, AUTOVPN_SINGBOX_PASSWORD="EnvironmentExample123"):
                self.assertEqual(sb.main(), 0)
            result = json.loads(out.getvalue())
            self.assertTrue(result["ok"])
            if "bravo" in argv:
                self.assertEqual(result["user"]["password"], "EnvironmentExample123")
                self.assertEqual(result["user"]["expiry"], (date.today() + timedelta(days=8)).isoformat())

    def test_invalid_json_returns_machine_readable_failure(self):
        for data in ("{", "[]", '{"action":"unsupported"}'):
            out = io.StringIO()
            with patch.object(sb.sys, "argv", ["accounts", "--json"]), \
                    patch.object(sb.sys, "stdin", io.StringIO(data)), patch.object(sb.sys, "stdout", out):
                self.assertEqual(sb.main(), 1)
            self.assertFalse(json.loads(out.getvalue())["ok"])



class ShellTests(Sandbox):
    def setUp(self):
        super().setUp()
        self.app = self.root / "app"
        (self.app / "tools").mkdir(parents=True)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        (self.app / "theme.sh").write_text('# 2026//ddftwb\ntheme_banner() { echo "$*"; }\n')
        (self.app / "lib.sh").write_text('# 2026//ddftwb\npause() { :; }\nvalid_username() { [[ "$1" =~ ^[a-zA-Z0-9_-]{3,32}$ ]]; }\n')
        for name in ("singbox-users.sh", "singbox-users.py", "expire-accounts.sh", "renew.sh", "delete-user.sh"):
            (self.app / "tools" / name).write_bytes((ROOT / "tools" / name).read_bytes())
        launcher = self.bin / "python3"
        launcher.write_text("#!" + sys.executable + '\n# 2026//ddftwb\n' + r'''
import importlib.util, os, pathlib, subprocess, sys
spec = importlib.util.spec_from_file_location("accounts", sys.argv.pop(1))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
manager_type = module.Manager
def runner(args, **kwargs):
    code = int(args[0] == "sing-box" and os.environ.get("AUTOVPN_TEST_FAIL_CHECK") == "1")
    return subprocess.CompletedProcess(args, code, "", "")
module.Manager = lambda: manager_type(pathlib.Path(os.environ["AUTOVPN_TEST_ROOT"]), runner)
sys.exit(module.main())
''')
        launcher.chmod(0o700)
        for protocol in sb.PROTOCOLS:
            path = self.bin / ("m-" + protocol)
            path.write_text("#!" + sys.executable + "\n# 2026//ddftwb\n")
            path.chmod(0o700)
        self.env = dict(os.environ, PATH=str(self.bin) + os.pathsep + os.environ["PATH"],
                        AUTOVPN_TEST_ROOT=str(self.root), TERM="xterm", PYTHONDONTWRITEBYTECODE="1")

    def shell(self, args, data="", check=True):
        result = subprocess.run(["bash", str(self.app / "tools/singbox-users.sh"), *args],
                                cwd=self.app, env=self.env, capture_output=True,
                                text=True, input=data, timeout=15)
        if check:
            self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        return result

    def test_real_shell_entry_point_machine_mode(self):
        result = self.shell(["--json"], json.dumps({"action": "create", "protocol": "tuic", "username": "alice"}))
        self.assertTrue(json.loads(result.stdout)["ok"])
        self.assertEqual(self.clients("tuic")[0]["name"], "alice")

    def test_interactive_create_show_list_renew_delete(self):
        self.shell(["--interactive", "create", "anytls"], "alice\n\n08\n")
        self.assertTrue((self.records / "alice.json").exists())
        result = self.shell(["--interactive", "show", "anytls"], "01\n")
        self.assertIn("anytls://", result.stdout)
        result = self.shell(["--interactive", "list", "anytls"])
        self.assertIn("alice", result.stdout)
        self.shell(["--interactive", "renew", "anytls"], "1\n2\nYES\n")
        self.assertEqual(self.user_record("alice")["expiry"], (date.today() + timedelta(days=38)).isoformat())
        self.shell(["--interactive", "delete", "anytls"], "1\nYES\n")
        self.assertFalse((self.records / "alice.json").exists())

    def test_interactive_eof_and_invalid_selection_do_not_mutate(self):
        self.request("create")
        before = self.snapshot()
        for args, data in ((["--interactive", "delete", "anytls"], "9999\n"),
                           (["--interactive", "create", "tuic"], "")):
            self.assertNotEqual(self.shell(args, data, check=False).returncode, 0)
            self.assertEqual(self.snapshot(), before)

    def test_generic_account_tools_delegate_without_rewriting_metadata(self):
        self.request("create", "tuic", "alice", days=7)
        for tool, args in (("renew.sh", ["tuic", "alice", "08"]),
                           ("delete-user.sh", ["tuic", "alice"])):
            result = subprocess.run(["bash", str(self.app / "tools" / tool), *args],
                                    cwd=self.app, env=self.env, text=True,
                                    capture_output=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
            if tool == "renew.sh":
                self.assertEqual(self.user_record("alice")["expiry"], (date.today() + timedelta(days=15)).isoformat())
        self.assertFalse((self.records / "alice.json").exists())
        self.assertFalse(self.clients("tuic"))

    def test_expiry_wrapper_propagates_failed_apply(self):
        self.request("create")
        rec = self.user_record("alice")
        rec["expiry"] = "2000-01-01"
        (self.records / "alice.json").write_text(json.dumps(rec))
        before = self.snapshot()
        result = subprocess.run(["bash", str(self.app / "tools/expire-accounts.sh"), "singbox"],
                                cwd=self.app, env=dict(self.env, AUTOVPN_TEST_FAIL_CHECK="1"),
                                text=True, capture_output=True, timeout=15)
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(before, self.snapshot())


class BotTests(Sandbox):
    def setUp(self):
        super().setUp()
        self.bot = bot_functions()
        self.messages = []
        self.bot["edit_message"] = lambda chat, message, text, kb=None: self.messages.append((text, kb))
        self.bot["answer_callback"] = lambda ident: None
        self.bot["working"] = lambda *args: None
        self.bot["find_cli_tool"] = lambda name: "/etc/autoscriptvpn/tools/" + name
        self.bot["load_user_records"] = lambda: {p.stem: json.loads(p.read_text()) for p in self.records.glob("*.json")}
        self.bot["load_xray_config"] = Mock(side_effect=AssertionError("Xray must not be called"))
        self.bot["save_xray_config"] = Mock(side_effect=AssertionError("Xray must not be called"))
        self.helper_calls = []

        def command(args, timeout=30, env=None, input_text=None):
            self.helper_calls.append((args, input_text))
            self.assertEqual(args, ["bash", "/etc/autoscriptvpn/tools/singbox-users.sh", "--json"])
            try:
                result = self.manager.execute(json.loads(input_text))
                return 0, json.dumps(result), ""
            except (sb.AccountError, ValueError, OSError) as exc:
                return 1, json.dumps({"ok": False, "message": str(exc)}), ""
        self.bot["run_cmd"] = command

    def click(self, callback, message=9):
        self.bot["handle_callback"]({"id": "fixture", "data": callback,
                                     "message": {"chat": {"id": 1}, "message_id": message}})

    def reply(self, text):
        return self.bot["handle_create_step"]("1", 9, text)

    def test_create_flow_requires_confirmation_and_uses_shared_helper(self):
        self.click("menu:singbox")
        self.assertIn("unavailable", self.messages[-1][0])
        self.click("sg:create:anytls")
        self.reply("_alice")
        self.reply("08")
        self.assertFalse(list(self.records.glob("*.json")))
        self.click("sg:confirm")
        self.assertTrue((self.records / "_alice.json").exists())
        self.assertIn("anytls://", self.messages[-1][0])
        self.assertIn("Password", self.messages[-1][0])
        self.assertEqual(self.helper_calls[-1][0][-1], "--json")
        calls = len(self.helper_calls)
        self.click("sg:confirm")
        self.assertEqual(calls, len(self.helper_calls))
        self.assertIn("no longer active", self.messages[-1][0])

    def test_trial_renew_show_and_delete_flow(self):
        self.click("sg:trial:tuic")
        self.click("sg:confirm")
        user = next(self.records.glob("*.json")).stem
        old = self.user_record(user)["expiry"]
        self.click("sg:renew_list")
        self.click("sg:renew_pick:tuic:" + user)
        self.reply("7")
        self.assertEqual(self.user_record(user)["expiry"], old)
        self.click("sg:confirm")
        self.assertEqual(self.user_record(user)["expiry"], (date.today() + timedelta(days=8)).isoformat())
        self.click("sg:show_pick:tuic:" + user)
        self.assertIn("tuic://", self.messages[-1][0])
        self.assertIn("&amp;", self.messages[-1][0])
        self.click("sg:delete_pick:tuic:" + user)
        self.assertTrue((self.records / (user + ".json")).exists())
        self.click("sg:confirm")
        self.assertFalse((self.records / (user + ".json")).exists())
        self.assertFalse(self.clients("tuic"))

    def test_stale_confirmation_cannot_mutate_another_message(self):
        self.click("sg:trial:anytls")
        self.click("sg:confirm", message=10)
        self.assertFalse(list(self.records.glob("*.json")))
        self.click("menu:singbox")
        self.assertNotIn("1", self.bot["STATES"])

    def test_failure_reports_error_and_retains_accounts(self):
        self.request("create")
        self.fail_check = True
        self.click("sg:delete_pick:anytls:alice")
        self.click("sg:confirm")
        self.assertTrue((self.records / "alice.json").exists())
        self.assertIn("rejected", self.messages[-1][0])

    def test_missing_or_invalid_helper_never_falls_back_to_xray(self):
        self.bot["find_cli_tool"] = lambda name: None
        self.assertFalse(self.bot["singbox_request"]("trial", "anytls")["ok"])
        self.bot["find_cli_tool"] = lambda name: "helper"
        for response in ((0, "[]", ""), (0, "invalid", ""), (1, '{"ok": true}', "")):
            self.bot["run_cmd"] = lambda *args, response=response, **kwargs: response
            self.assertFalse(self.bot["singbox_request"]("trial", "tuic")["ok"])
        self.bot["load_xray_config"].assert_not_called()
        self.bot["save_xray_config"].assert_not_called()

    def test_run_cmd_sends_input_and_preserves_other_environment(self):
        function = bot_functions()["run_cmd"]
        rc, out, err = function([sys.executable, "-c", "import os,sys; print(os.environ['AUTOVPN_TEST']); print(sys.stdin.read())"],
                                env={"AUTOVPN_TEST": "example"}, input_text="request")
        self.assertEqual(rc, 0, err)
        self.assertEqual(out, "example\nrequest\n")


if __name__ == "__main__":
    unittest.main()
