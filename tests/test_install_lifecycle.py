# 2026//ddftwb
"""Failure injection against real Bash lifecycle helpers and config builders."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SERVICE = r'''#!/usr/bin/env python3
# 2026//ddftwb
import json, os, sys
from pathlib import Path
path = Path(os.environ["LIFECYCLE_STATE"])
states = json.loads(path.read_text())
action = sys.argv[1]
args = [x for x in sys.argv[2:] if not x.startswith("--")]
unit = args[0].removesuffix(".service") if args else ""
state = states.setdefault(unit, dict(active=False, enabled="disabled"))
if action == "is-active": sys.exit(0 if state["active"] else 3)
if action == "is-enabled":
    print(state["enabled"])
    sys.exit(0 if state["enabled"].startswith("enabled") else 1)
if action == "cat": sys.exit(0 if unit in states else 1)
if action in ("start", "restart"):
    fail = os.environ.get("LIFECYCLE_FAIL_UNIT") == unit
    config = os.environ.get("LIFECYCLE_CONFIG")
    if config and Path(config).is_file() and Path(config).read_text() == "old-config\n": fail = False
    state["active"] = not fail
elif action == "stop": state["active"] = False
elif action == "enable": state["enabled"] = "enabled-runtime" if "--runtime" in sys.argv else "enabled"
elif action == "disable": state["enabled"] = "disabled"
path.write_text(json.dumps(states))
sys.exit(1 if action in ("start", "restart") and not state["active"] else 0)
'''


class LifecycleSandbox(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="autovpn-lifecycle-")
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.system = self.work / "system"
        self.project = self.work / "project"
        self.bin = self.work / "bin"
        self.bin.mkdir()
        self.state = self.work / "state.json"
        self.initial = {"fixture": dict(active=True, enabled="enabled")}
        self.state.write_text(json.dumps(self.initial))
        self.env = dict(os.environ, PATH=str(self.bin) + os.pathsep + os.environ["PATH"],
                        LIFECYCLE_STATE=str(self.state),
                        AUTOVPN_INSTALL_LOCK_FILE=str(self.work / "install.lock"),
                        AUTOVPN_INSTALL_BACKUP_ROOT=str(self.work / "backups"))
        self.tool("systemctl", SERVICE)
        self.tool("sleep", "#!/usr/bin/env bash\n# 2026//ddftwb\nexit 0\n")
        self.tool("ss", '#!/usr/bin/env bash\n# 2026//ddftwb\nprintf "%s\\n" "$LIFECYCLE_LISTENERS"\n')
        self.env["LIFECYCLE_LISTENERS"] = "\n".join(
            "UNCONN 0 0 0.0.0.0:" + str(p) + " 0.0.0.0:*" for p in (443, 2005, 8443, 5667, 14016))

    def tool(self, name, text):
        path = self.bin / name
        path.write_text(text)
        path.chmod(0o755)

    def scoped(self, text):
        return re.sub(r"/(?:etc|usr/local|usr/bin|usr/sbin|root|tmp|var/lib)(?=/|[\s\"'])", lambda m: str(self.system) + m[0], text)

    def copy(self, relative, scoped=True):
        path = self.project / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        text = (ROOT / relative).read_text()
        if scoped: text = self.scoped(text)
        text = text.replace('[[ $EUID -eq 0 ]]', 'true')
        path.write_text(text)
        return path

    def run_bash(self, text, timeout=10):
        result = subprocess.run(["bash", "-uc", text], cwd=self.work, env=self.env,
                                capture_output=True, text=True, timeout=timeout)
        return result


class InstallerTransactionTests(LifecycleSandbox):
    def begin(self, paths, units="fixture"):
        helper = self.copy("install/transaction.sh")
        return ('err() { echo "$*" >&2; }; warn() { echo "$*" >&2; }; '
                'source "' + str(helper) + '"; installer_begin "' + units + '" '
                + " ".join('"' + str(p) + '"' for p in paths) + ' || exit 1; ')

    def test_failed_reinstall_restores_content_permissions_and_service(self):
        live = self.work / "config"
        live.write_text("old-config\n")
        live.chmod(0o600)
        result = self.run_bash(self.begin([live]) + 'echo replacement > "' + str(live) + '"; chmod 644 "' + str(live)
                               + '"; systemctl disable fixture; systemctl stop fixture; exit 7')
        self.assertEqual(result.returncode, 7, result.stderr)
        self.assertEqual(live.read_text(), "old-config\n")
        self.assertEqual(live.stat().st_mode & 0o777, 0o600)
        self.assertEqual(json.loads(self.state.read_text())["fixture"], self.initial["fixture"])

    def test_failed_first_install_removes_new_files_and_disables_service(self):
        live = self.work / "config"
        self.initial["fixture"] = dict(active=False, enabled="disabled")
        self.state.write_text(json.dumps(self.initial))
        result = self.run_bash(self.begin([live]) + 'echo new > "' + str(live)
                               + '"; systemctl enable fixture; systemctl start fixture; exit 2')
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertFalse(live.exists())
        self.assertEqual(json.loads(self.state.read_text())["fixture"], self.initial["fixture"])

    def test_failed_install_restores_symlink_target_even_with_identical_bytes(self):
        a, b, live = (self.work / x for x in ("a", "b", "config"))
        a.write_text("same\n")
        b.write_text("same\n")
        live.symlink_to(a)
        result = self.run_bash(self.begin([live]) + 'ln -sfn "' + str(b) + '" "' + str(live) + '"; exit 1')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(live.readlink(), a, result.stderr)

    def test_failed_install_restores_nested_private_file_permissions(self):
        folder = self.work / "pki"
        folder.mkdir()
        key = folder / "private.key"
        key.write_text("fixture-key\n")
        key.chmod(0o600)
        result = self.run_bash(self.begin([folder]) + 'chmod 644 "' + str(key) + '"; exit 1')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(key.stat().st_mode & 0o777, 0o600, result.stderr)

    def test_success_keeps_new_content_and_removes_snapshot(self):
        live = self.work / "config"
        live.write_text("old\n")
        result = self.run_bash(self.begin([live]) + 'echo new > "' + str(live) + '"; exit 0')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(live.read_text(), "new\n")
        self.assertEqual(list((self.work / "backups").iterdir()), [])

    def test_inherited_install_lock_allows_child_and_blocks_independent_process(self):
        helper = self.copy("install/transaction.sh")
        script = ('err() { echo "$*" >&2; }; source "' + str(helper) + '"; installer_lock || exit 1; '
                  'bash -c \'source "' + str(helper) + '"; installer_lock\' || exit 2; '
                  '(unset AUTOVPN_INSTALL_LOCK_HELD; exec 9>&-; '
                  'bash -c \'err() { echo "$*" >&2; }; source "' + str(helper) + '"; installer_lock\') && exit 3; exit 0')
        result = self.run_bash(script)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Another install", result.stderr)


class ScriptDeploymentTests(LifecycleSandbox):
    def prepare(self):
        helper = self.copy("install/deploy.sh")
        source = self.work / "source"
        for name in ("ssh", "xray", "wg", "udp", "openvpn", "hysteria", "hysteria1", "anytls", "juicity", "mieru", "tuic", "ikev2", "dnsboost", "dnstt", "reality", "slipstream", "tools", "webui", "install", "config", "internal/go", "sshws"):
            (source / name).mkdir(parents=True, exist_ok=True)
            (source / name / "fixture.sh").write_text("#!/bin/bash\n# 2026//ddftwb\nexit 0\n")
        for name in ("theme.sh", "lib.sh", "menu.sh", "uninstall.sh"):
            (source / name).write_text("#!/bin/bash\n# 2026//ddftwb\nexit 0\n")
        (source / "VERSION").write_text("next")
        target = self.system / "etc/autoscriptvpn"
        target.mkdir(parents=True)
        (target / "VERSION").write_text("previous")
        (target / "cache").mkdir()
        (target / "cache/ip").write_text("192.0.2.1\n")
        script = 'err() { echo "$*" >&2; }; source "' + str(helper) + '"; deploy_script_tree "' + str(source) + '"'
        return source, target, script

    def test_failed_source_copy_leaves_script_tree_and_version_unchanged(self):
        source, target, script = self.prepare()
        shutil.rmtree(source / "config")
        result = self.run_bash(script)
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertEqual((target / "VERSION").read_text(), "previous")
        self.assertFalse((target / "menu.sh").exists())
        self.assertEqual((target / "cache/ip").read_text(), "192.0.2.1\n")

    def test_success_deploys_templates_and_defers_version(self):
        _, target, script = self.prepare()
        result = self.run_bash(script + ' --defer-version')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((target / "VERSION").read_text(), "previous")
        self.assertTrue((target / "config/fixture.sh").is_file())
        self.assertTrue((target / "internal/go/fixture.sh").is_file())
        self.assertEqual((target / "menu.sh").stat().st_mode & 0o777, 0o755)
        self.assertEqual((target / "cache/ip").read_text(), "192.0.2.1\n")


class ProtocolRebuildTests(LifecycleSandbox):
    protocols = {
        "hysteria": ("hysteria-server", "config.yaml", "alice Password123 2099-01-01\n"),
        "hysteria1": ("hysteria1-server", "config.json", "alice Password123 2099-01-01\n"),
        "juicity": ("juicity-server", "server.json", "alice 00000000-0000-0000-0000-000000000001 Password123 2099-01-01\n"),
        "udp": ("zivpn", "config.json", "alice 2099-01-01\n"),
    }

    def prepare(self, protocol, records=None):
        unit, filename, default_records = self.protocols[protocol]
        directory = "zivpn" if protocol == "udp" else protocol
        folder = self.system / "etc" / directory
        folder.mkdir(parents=True, exist_ok=True)
        db = folder / "users.db"
        db.write_text(default_records if records is None else records)
        live = folder / filename
        live.write_text("old-config\n")
        live.chmod(0o600)
        (folder / "obfs.secret").write_text("fixtureObfsPassword\n")
        (folder / "traffic-stats.secret").write_text("fixtureStatsPassword\n")
        self.copy("tools/config-rebuild.sh")
        script = self.copy(protocol + "/rebuild-config.sh")
        self.initial = {unit: dict(active=True, enabled="enabled")}
        self.state.write_text(json.dumps(self.initial))
        self.env["LIFECYCLE_CONFIG"] = str(live)
        return script, live, db, unit

    def test_failed_restart_recovers_previous_config_for_every_protocol(self):
        for protocol in self.protocols:
            with self.subTest(protocol=protocol):
                script, live, db, unit = self.prepare(protocol)
                records = db.read_bytes()
                self.env["LIFECYCLE_FAIL_UNIT"] = unit
                result = self.run_bash('bash "' + str(script) + '"')
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(live.read_text(), "old-config\n", result.stderr)
                self.assertEqual(live.stat().st_mode & 0o777, 0o600)
                self.assertEqual(db.read_bytes(), records)
                self.assertEqual(json.loads(self.state.read_text())[unit], self.initial[unit])

    def test_staging_config_does_not_restart_service_and_preserves_whitespace_records(self):
        for protocol, (_, _, record) in self.protocols.items():
            with self.subTest(protocol=protocol):
                records = "  " + record.replace(" ", "\t") + "\n"
                script, live, db, unit = self.prepare(protocol, records)
                result = self.run_bash('bash "' + str(script) + '" --no-restart')
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(db.read_text(), records)
                value = live.read_text()
                if protocol == "hysteria": self.assertIn('"alice": "Password123"\n', value)
                elif protocol == "hysteria1": self.assertEqual(json.loads(value)["auth"]["config"], ["Password123"])
                elif protocol == "juicity": self.assertEqual(list(json.loads(value)["users"].values()), ["Password123"])
                else: self.assertEqual(json.loads(value)["auth"]["config"], ["alice"])
                self.assertEqual(json.loads(self.state.read_text())[unit], self.initial[unit])

    def test_malformed_database_does_not_replace_live_config(self):
        for protocol in self.protocols:
            with self.subTest(protocol=protocol):
                script, live, _, _ = self.prepare(protocol, "alice\n")
                result = self.run_bash('bash "' + str(script) + '" --no-restart')
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(live.read_text(), "old-config\n")



class UpdateLifecycleTests(LifecycleSandbox):
    def prepare(self, fail=False, active=True):
        stage = self.work / "update"
        source = stage / "source"
        # A complete source tree with the real updater and deployment/rollback
        # helpers. External network, certificate and firewall effects are stubs.
        for name in ("ssh", "xray", "wg", "udp", "openvpn", "hysteria", "hysteria1", "anytls", "juicity", "mieru", "tuic", "ikev2", "dnsboost", "dnstt", "reality", "slipstream", "tools", "webui", "install", "config", "internal/go", "sshws"):
            (source / name).mkdir(parents=True, exist_ok=True)
        for name in ("theme.sh", "lib.sh", "menu.sh", "uninstall.sh"):
            (source / name).write_text("# 2026//ddftwb\n# new tree\n")
        (source / "VERSION").write_text("same-version")
        for name in ("m-ssh", "m-vmess", "m-vless", "m-trojan", "m-ssws", "m-wg", "m-zivpn", "m-openvpn", "m-hysteria", "m-hysteria1", "m-anytls", "m-juicity", "m-mieru", "m-tuic", "m-ikev2", "m-dnsboost", "m-dnstt", "m-reality", "m-slipstream", "tools-menu"):
            (source / "tools" / name).write_text("# 2026//ddftwb\n")
        for name in ("backup.sh", "speedtest.sh", "domain.sh", "running.sh", "list-users.sh", "online.sh"):
            (source / "tools" / name).write_text("# 2026//ddftwb\n")
        for name in ("install/transaction.sh", "install/deploy.sh", "tools/update.sh"):
            text = self.scoped((ROOT / name).read_text()).replace('[[ $EUID -eq 0 ]]', 'true')
            (source / name).write_text(text)
        (source / "install/common.sh").write_text('''# 2026//ddftwb
source "$SCRIPT_DIR/install/transaction.sh"
source "$SCRIPT_DIR/install/deploy.sh"
err() { echo "$*" >&2; }; warn() { echo "$*" >&2; }; ok() { echo "$*"; }
open_firewall_ports() { :; }
configure_udp_gate() { [[ "$UPDATE_FAIL" != udp ]]; }

''')
        common = (ROOT / "install/common.sh").read_text()
        listener = common[common.index("verify_listener() {"):].split("\n}\n", 1)[0] + "\n}\n"
        with (source / "install/common.sh").open("a") as handle:
            handle.write(listener)
        target = self.system / "etc/autoscriptvpn"
        target.mkdir(parents=True)
        (target / "VERSION").write_text("same-version")
        (target / "menu.sh").write_text("# previous tree\n")
        (target / "theme.sh").write_text('theme_banner() { :; }\n')
        (self.system / "usr/bin").mkdir(parents=True)
        (self.system / "usr/local/bin").mkdir(parents=True)
        self.tool("haproxy", "#!/usr/bin/env bash\nexit 1\n")
        # Mask any native Mieru binary on the test machine without invoking it.
        self.env["AUTOVPN_UPDATE_STAGE"] = str(stage)
        self.env["UPDATE_FAIL"] = "udp" if fail else ""
        self.state.write_text(json.dumps({"xray": dict(active=active, enabled="enabled"),
                                         "ws-dropbear": dict(active=False, enabled="disabled")}))
        # Real updater uses stdin for its ordinary confirmation.
        return source / "tools/update.sh", target

    def run_update(self, script):
        return subprocess.run(["bash", str(script)], input="YES\n", cwd=self.work,
                              env=self.env, capture_output=True, text=True, timeout=60)

    def test_failed_migration_restores_tree_version_and_prior_service_state(self):
        script, target = self.prepare(fail=True)
        result = self.run_update(script)
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("UDP gate migration failed", result.stderr)
        self.assertEqual((target / "menu.sh").read_text(), "# previous tree\n")
        self.assertEqual((target / "VERSION").read_text(), "same-version")
        states = json.loads(self.state.read_text())
        self.assertTrue(states["xray"]["active"])
        self.assertFalse(states["ws-dropbear"]["active"])
        self.assertTrue(list((self.system / "root/autovpn-update-backups").glob("*/paths")))

    def test_same_version_update_applies_and_keeps_stopped_service_stopped(self):
        script, target = self.prepare(active=False)
        result = self.run_update(script)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("new tree", (target / "menu.sh").read_text())
        self.assertEqual((target / "VERSION").read_text(), "same-version")
        self.assertFalse(json.loads(self.state.read_text())["xray"]["active"])

    def check_nginx_listener(self, gated):
        script, _ = self.prepare(active=False)
        source = script.parents[1]
        gateway = source / "tools/haproxy.sh"
        gateway.write_text('#!/usr/bin/env bash\n# 2026//ddftwb\n[[ "$1" == regen-config ]]\n')
        site = self.system / "etc/nginx/conf.d/xray.conf"
        site.parent.mkdir(parents=True)
        site.write_text("listen 127.0.0.1:10080 proxy_protocol;\n" if gated else "listen 443 ssl;\n")
        self.state.write_text(json.dumps({"nginx": dict(active=True, enabled="enabled")}))
        self.env["LIFECYCLE_LISTENERS"] = "LISTEN 0 0 0.0.0.0:" + str(10443 if gated else 443) + " 0.0.0.0:*"
        result = self.run_update(script)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_nginx_listener_uses_direct_topology(self):
        self.check_nginx_listener(gated=False)

    def test_nginx_listener_uses_gated_topology(self):
        self.check_nginx_listener(gated=True)

    def test_service_restart_failure_restores_previous_install(self):
        script, target = self.prepare()
        # The fake service accepts a restart after rollback restores old menu.
        fake = (self.bin / "systemctl").read_text()
        fake = fake.replace('fail = os.environ.get("LIFECYCLE_FAIL_UNIT") == unit',
                            'fail = unit == "xray" and "new tree" in Path(os.environ["UPDATE_MENU"]).read_text()')
        self.tool("systemctl", fake)
        self.env["UPDATE_MENU"] = str(target / "menu.sh")
        result = self.run_update(script)
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Restart failed: xray", result.stderr)
        self.assertEqual((target / "menu.sh").read_text(), "# previous tree\n")
        self.assertTrue(json.loads(self.state.read_text())["xray"]["active"])


class MieruRebuildTests(LifecycleSandbox):
    def prepare(self, malformed=False, fail=False):
        self.copy("tools/config-rebuild.sh")
        script = self.copy("mieru/rebuild-config.sh")
        folder = self.system / "etc/mieru"
        folder.mkdir(parents=True)
        db = folder / "users.db"
        db.write_text("alice\n" if malformed else "  alice\tPassword123\t2099-01-01\n")
        live = self.system / "etc/mita/server.conf.pb"
        live.parent.mkdir(parents=True)
        original = {"portBindings": [{"port": 9443, "protocol": "TCP"}],
                    "users": [{"name": "olduser", "password": "oldpass"}], "loggingLevel": "DEBUG"}
        live.write_text(json.dumps(original))
        live.chmod(0o600)
        self.env["MI_CONFIG"] = str(live)
        self.env["MI_FAIL"] = "1" if fail else "0"
        self.tool("chown", "#!/usr/bin/env bash\n# 2026//ddftwb\nexit 0\n")
        self.tool("mita", r'''#!/usr/bin/env python3
# 2026//ddftwb
import os, sys
from pathlib import Path
live = Path(os.environ["MI_CONFIG"])
if sys.argv[1:3] == ["describe", "config"]: print(live.read_text())
elif sys.argv[1:3] == ["replace", "config"]: live.write_text(Path(sys.argv[3]).read_text())
elif sys.argv[1] in ("reload", "start"):
    if os.environ["MI_FAIL"] == "1" and 'olduser' not in live.read_text(): sys.exit(1)
''')
        self.state.write_text(json.dumps({"mita": dict(active=True, enabled="enabled")}))
        self.env["LIFECYCLE_LISTENERS"] += "\nLISTEN 0 0 0.0.0.0:9443 0.0.0.0:*"
        return script, live, db, original

    def test_staged_rebuild_keeps_other_settings_and_whitespace_records(self):
        script, live, db, _ = self.prepare()
        result = self.run_bash('bash "' + str(script) + '" --no-restart')
        self.assertEqual(result.returncode, 0, result.stderr)
        value = json.loads(live.read_text())
        self.assertEqual(value["users"], [{"name": "alice", "password": "Password123"}])
        self.assertEqual(value["loggingLevel"], "DEBUG")
        self.assertIn("\t", db.read_text())

    def test_failed_reload_recovers_previous_config(self):
        script, live, db, original = self.prepare(fail=True)
        records = db.read_bytes()
        result = self.run_bash('bash "' + str(script) + '"')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(json.loads(live.read_text()), original, result.stderr)
        self.assertEqual(live.stat().st_mode & 0o777, 0o600)
        self.assertEqual(db.read_bytes(), records)

    def test_malformed_input_keeps_previous_config(self):
        script, live, _, original = self.prepare(malformed=True)
        result = self.run_bash('bash "' + str(script) + '" --no-restart')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(json.loads(live.read_text()), original)


class LegacyAccountRemovalTests(LifecycleSandbox):
    def prepare_accounts(self, protocol):
        library = self.copy("lib.sh")
        installed = self.system / "etc/autoscriptvpn"
        installed.mkdir(parents=True, exist_ok=True)
        (installed / "lib.sh").write_text('source "' + str(library) + '"\n')
        records = self.system / "etc/vpn/users"
        records.mkdir(parents=True, exist_ok=True)
        usage = self.system / "etc/vpn/usage"
        usage.mkdir(parents=True, exist_ok=True)
        for user in ("alice", "alicia", "bravo"):
            (records / (user + ".json")).write_text(json.dumps(
                dict(username=user, protocol=protocol, expiry="2099-01-01" if user == "alicia" else "2000-01-01",
                     created="2020-01-01", custom="retain-exactly")))
            (usage / (user + ".json")).write_text('{"used_bytes":123}\n')
        folder = self.system / "etc" / protocol
        folder.mkdir(parents=True, exist_ok=True)
        db = folder / "users.db"
        db.write_text("  alice\tSecret123\t2000-01-01\nalicia Secret456 2099-01-01\nbravo Secret789 2000-01-01\n")
        db.chmod(0o600)
        locked = folder / "users.db.locked"
        locked.write_text("alice Parked123 2000-01-01\nalicia Keep123 2099-01-01\n")
        locked.chmod(0o600)
        rebuild = self.project / ("udp" if protocol == "zivpn" else protocol) / "rebuild-config.sh"
        rebuild.parent.mkdir(parents=True, exist_ok=True)
        rebuild.write_text('#!/usr/bin/env bash\n# 2026//ddftwb\necho rebuild >> "$DB_REBUILD_LOG"\n[[ "$DB_FAIL" != 1 ]]\n')
        self.env.update(DB_REBUILD_LOG=str(self.work / "rebuild.log"), DB_FAIL="0")
        return library, db, locked, records

    def test_generic_delete_failure_keeps_exact_databases_and_metadata(self):
        for protocol in ("zivpn", "hysteria", "hysteria1", "juicity", "mieru", "ikev2"):
            with self.subTest(protocol=protocol):
                _, db, locked, records = self.prepare_accounts(protocol)
                old = [p.read_bytes() for p in (db, locked, records / "alice.json")]
                script = self.copy("tools/delete-user.sh")
                self.env["DB_FAIL"] = "1"
                result = self.run_bash('bash "' + str(script) + '" ' + protocol + ' alice')
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual([p.read_bytes() for p in (db, locked, records / "alice.json")], old)
                self.assertEqual(db.stat().st_mode & 0o777, 0o600)
                self.assertFalse(list(db.parent.glob(".delete.*")))

    def test_generic_delete_success_removes_active_and_parked_user_only(self):
        _, db, locked, records = self.prepare_accounts("hysteria")
        script = self.copy("tools/delete-user.sh")
        result = self.run_bash('bash "' + str(script) + '" hysteria alice')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("alice", db.read_text().split())
        self.assertNotIn("alice", locked.read_text().split())
        self.assertIn("alicia", db.read_text())
        self.assertFalse((records / "alice.json").exists())
        self.assertTrue((records / "alicia.json").exists())

    def test_expiry_failure_retries_batch_without_losing_credentials(self):
        _, db, locked, records = self.prepare_accounts("hysteria")
        script = self.copy("tools/expire-accounts.sh")
        (script.parent / "singbox-users.sh").write_text("#!/bin/bash\n# 2026//ddftwb\nexit 0\n")
        old = [p.read_bytes() for p in (db, locked, records / "alice.json")]
        self.env["DB_FAIL"] = "1"
        result = self.run_bash('bash "' + str(script) + '"')
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual([p.read_bytes() for p in (db, locked, records / "alice.json")], old)
        self.env["DB_FAIL"] = "0"
        result = self.run_bash('bash "' + str(script) + '"')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(sorted(p.stem for p in records.glob("*.json")), ["alicia"])
        self.assertEqual((self.work / "rebuild.log").read_text().splitlines(), ["rebuild", "rebuild"])
        self.assertEqual(db.read_text().splitlines(), ["alicia Secret456 2099-01-01"])


    def test_wireguard_expiry_failure_keeps_peers_and_client_files_for_retry(self):
        _, _, _, records = self.prepare_accounts("wireguard")
        script = self.copy("tools/expire-accounts.sh")
        (script.parent / "singbox-users.sh").write_text("#!/bin/bash\n# 2026//ddftwb\nexit 0\n")
        folder = self.system / "etc/wireguard"
        (folder / "clients").mkdir(parents=True)
        config = folder / "wg0.conf"
        previous = "[Interface]\nPrivateKey = fixture\n"
        for user in ("alice", "alicia", "bravo"):
            previous += "\n# " + user + "\n[Peer]\nPublicKey = " + user + "\nPresharedKey = fixture\nAllowedIPs = 10.66.66.2/32\n"
            (folder / "clients" / (user + ".conf")).write_text("retain client\n")
        config.write_text(previous)
        config.chmod(0o600)
        service = SERVICE.replace('fail = os.environ.get("LIFECYCLE_FAIL_UNIT") == unit',
                                  'fail = os.environ.get("LIFECYCLE_FAIL_UNIT") == unit and "# alice\\n" not in Path(os.environ["WG_CONFIG"]).read_text()')
        self.tool("systemctl", service)
        self.env.update(WG_CONFIG=str(config), LIFECYCLE_FAIL_UNIT="wg-quick@wg0")
        self.state.write_text(json.dumps({"wg-quick@wg0": dict(active=True, enabled="enabled")}))
        result = self.run_bash('bash "' + str(script) + '"')
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(config.read_text(), previous)
        self.assertTrue((records / "alice.json").exists())
        self.assertTrue((folder / "clients/alice.conf").exists())
        self.env["LIFECYCLE_FAIL_UNIT"] = ""
        result = self.run_bash('bash "' + str(script) + '"')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("# alice\n", config.read_text())
        self.assertIn("# alicia\n", config.read_text())
        self.assertFalse((records / "alice.json").exists())
        self.assertFalse((folder / "clients/alice.conf").exists())


    def test_wireguard_generic_delete_failure_keeps_config_and_metadata(self):
        _, _, _, records = self.prepare_accounts("wireguard")
        script = self.copy("tools/delete-user.sh")
        folder = self.system / "etc/wireguard"
        (folder / "clients").mkdir(parents=True)
        config = folder / "wg0.conf"
        previous = "[Interface]\nPrivateKey = fixture\n\n# alice\n[Peer]\nPublicKey = alice\nAllowedIPs = 10.66.66.2/32\nPersistentKeepalive = 25\n"
        config.write_text(previous)
        (folder / "clients/alice.conf").write_text("client bundle\n")
        self.env["LIFECYCLE_FAIL_UNIT"] = "wg-quick@wg0"
        result = self.run_bash('bash "' + str(script) + '" wireguard alice')
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(config.read_text(), previous)
        self.assertTrue((records / "alice.json").exists())
        self.assertTrue((folder / "clients/alice.conf").exists())
        self.env["LIFECYCLE_FAIL_UNIT"] = ""
        result = self.run_bash('bash "' + str(script) + '" wireguard alice')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("[Peer]", config.read_text())
        self.assertFalse((records / "alice.json").exists())
        self.assertFalse((folder / "clients/alice.conf").exists())

    def test_wireguard_unnamed_peer_removal_keeps_other_sections(self):
        library, _, _, _ = self.prepare_accounts("wireguard")
        folder = self.system / "etc/wireguard"
        folder.mkdir(parents=True, exist_ok=True)
        config = folder / "wg0.conf"
        public = "A" * 43 + "="
        retained = "# alicia\n[Peer]\nPublicKey = keep\nAllowedIPs = 10.66.66.3/32\n"
        config.write_text("[Interface]\nPrivateKey = keep\n[Peer]\nPublicKey = " + public +
                          "\nAllowedIPs = 10.66.66.2/32\nPersistentKeepalive = 25\n" + retained)
        result = self.run_bash('source "' + str(library) + '"; wg_remove_peers "' + public + '"')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(config.read_text(), "[Interface]\nPrivateKey = keep\n" + retained)


class UninstallFailureTests(LifecycleSandbox):
    def prepare(self):
        self.copy("install/transaction.sh")
        script = self.copy("uninstall.sh")
        script.write_text(script.read_text().replace('[[ $EUID -ne 0 ]]', 'false'))
        theme = self.system / "etc/autoscriptvpn/theme.sh"
        theme.parent.mkdir(parents=True)
        theme.write_text("# 2026//ddftwb\ntheme_banner() { :; }\n")
        self.tool("clear", "#!/usr/bin/env bash\nexit 0\n")
        marker = self.system / "etc/systemd/system/xray.service"
        marker.parent.mkdir(parents=True)
        marker.write_text("previous unit\n")
        config = self.system / "etc/xray/config.json"
        config.parent.mkdir(parents=True)
        config.write_text('{"retained":true}\n')
        helper = self.project / "tools/firewall-cleanup.py"
        helper.parent.mkdir(parents=True)
        helper.write_text("# 2026//ddftwb\nraise SystemExit(1)\n")
        return script, marker, config

    def test_firewall_failure_retains_units_and_configuration(self):
        script, marker, config = self.prepare()
        result = subprocess.run(["bash", str(script)], input="y\n", cwd=self.work,
                                env=self.env, capture_output=True, text=True, timeout=30)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Firewall cleanup failed", result.stdout)
        self.assertEqual(marker.read_text(), "previous unit\n")
        self.assertEqual(config.read_text(), '{"retained":true}\n')

    def test_unstoppable_service_retains_configuration(self):
        script, marker, config = self.prepare()
        service = SERVICE.replace('elif action == "stop": state["active"] = False',
                                  'elif action == "stop": pass')
        self.tool("systemctl", service)
        self.state.write_text(json.dumps({"xray": dict(active=True, enabled="enabled")}))
        result = subprocess.run(["bash", str(script)], input="y\n", cwd=self.work,
                                env=self.env, capture_output=True, text=True, timeout=30)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Cannot stop xray", result.stdout)
        self.assertTrue(marker.exists())
        self.assertTrue(config.exists())


class IKEv2RebuildTests(LifecycleSandbox):
    def prepare(self, malformed=False):
        self.copy("tools/config-rebuild.sh")
        script = self.copy("ikev2/rebuild-config.sh")
        folder = self.system / "etc/ikev2"
        folder.mkdir(parents=True)
        (folder / "users.db").write_text("alice\n" if malformed else "alice Secret123 2099-01-01\n")
        secrets = self.system / "etc/ipsec.secrets"
        secrets.write_text("old-config\n")
        secrets.chmod(0o600)
        self.tool("ipsec", '#!/usr/bin/env bash\n# 2026//ddftwb\n[[ "$IKE_FAIL" != 1 ]]\n')
        self.env.update(IKE_FAIL="0", LIFECYCLE_CONFIG=str(secrets))
        self.state.write_text(json.dumps({"strongswan-starter": dict(active=True, enabled="enabled")}))
        return script, secrets

    def test_reload_failure_restores_previous_secrets(self):
        script, secrets = self.prepare()
        self.env["IKE_FAIL"] = "1"
        result = self.run_bash('bash "' + str(script) + '"')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(secrets.read_text(), "old-config\n")
        self.assertEqual(secrets.stat().st_mode & 0o777, 0o600)

    def test_installer_staging_defers_reload(self):
        script, secrets = self.prepare()
        self.env["IKE_FAIL"] = "1"
        result = self.run_bash('bash "' + str(script) + '" --no-restart')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(secrets.read_text(), ': RSA "privkey.pem"\nalice : EAP "Secret123"\n')

    def test_malformed_database_keeps_previous_secrets(self):
        script, secrets = self.prepare(malformed=True)
        result = self.run_bash('bash "' + str(script) + '" --no-restart')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(secrets.read_text(), "old-config\n")


class OpenVPNRevocationTests(LifecycleSandbox):
    def prepare(self):
        library = self.copy("openvpn/ovpn-lib.sh")
        pki = self.system / "etc/openvpn/easy-rsa/pki"
        (pki / "issued").mkdir(parents=True)
        (pki / "issued/alice.crt").write_text("fixture certificate\n")
        (pki / "index.txt").write_text("V\t300101000000Z\t\t01\tunknown\t/CN=alice\n")
        server = self.system / "etc/openvpn/server"
        server.mkdir(parents=True)
        (server / "server.conf").write_text("port 1194\n")
        easy = pki.parent / "easyrsa"
        easy.write_text(r'''#!/usr/bin/env python3
# 2026//ddftwb
import os, sys
from pathlib import Path
pki = Path(__file__).parent / "pki"
action = sys.argv[2]
with (pki / "commands").open("a") as log: log.write(action + "\n")
if action == "revoke":
    if os.environ.get("OVPN_FAIL") == "revoke": sys.exit(1)
    index = pki / "index.txt"
    text = index.read_text()
    if text.startswith("R"): sys.exit(1)
    index.write_text("R" + text[1:])
elif action == "gen-crl":
    if os.environ.get("OVPN_FAIL") == "crl": sys.exit(1)
    (pki / "crl.pem").write_text("published CRL\n")
''')
        easy.chmod(0o755)
        self.env["OVPN_FAIL"] = ""
        self.env["LIFECYCLE_LISTENERS"] += "\nUNCONN 0 0 0.0.0.0:1194 0.0.0.0:*"
        prelude = ('source "' + str(library) + '"; valid_username() { [[ "$1" =~ ^[a-zA-Z0-9_-]{3,32}$ ]]; }; ')
        return prelude, pki, server

    def test_reinstall_keeps_revocation_enforced_and_propagates_crl_failure(self):
        _, pki, server = self.prepare()
        (pki / "index.txt").write_text("R\t300101000000Z\t\t01\tunknown\t/CN=alice\n")
        source = self.copy("install/openvpn.sh").read_text()
        start = source.index("# Reinstall must keep revoked clients blocked")
        end = source.index("\n# ---------- forwarding", start)
        command = 'cd "' + str(pki.parent) + '"; err() { echo "$*" >&2; }; ' + source[start:end]
        result = self.run_bash(command)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("crl-verify crl.pem", (server / "server.conf").read_text())
        self.assertEqual((server / "crl.pem").read_text(), "published CRL\n")
        self.env["OVPN_FAIL"] = "crl"
        result = self.run_bash(command)
        self.assertNotEqual(result.returncode, 0)

    def test_crl_failure_retries_already_revoked_certificate(self):
        prelude, pki, server = self.prepare()
        self.env["OVPN_FAIL"] = "crl"
        result = self.run_bash(prelude + 'ovpn_revoke_batch alice')
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertTrue((pki / "index.txt").read_text().startswith("R"))
        self.assertFalse((server / "crl.pem").exists())
        self.env["OVPN_FAIL"] = ""
        result = self.run_bash(prelude + 'ovpn_revoke_batch alice')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((server / "crl.pem").read_text(), "published CRL\n")
        self.assertEqual((pki / "commands").read_text().splitlines(), ["revoke", "gen-crl", "gen-crl"])

    def test_revoke_failure_propagates_without_false_success(self):
        prelude, pki, server = self.prepare()
        self.env["OVPN_FAIL"] = "revoke"
        result = self.run_bash(prelude + 'ovpn_revoke alice')
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertTrue((pki / "index.txt").read_text().startswith("V"))
        self.assertFalse((server / "crl.pem").exists())

    def test_failed_restart_reports_published_revocation(self):
        prelude, _, server = self.prepare()
        self.env["LIFECYCLE_FAIL_UNIT"] = "openvpn-server@server"
        result = self.run_bash(prelude + 'ovpn_revoke_batch alice')
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertTrue((server / "crl.pem").exists())


class OptionalAddonTests(LifecycleSandbox):
    def prepare(self, protocol, fail=False, installed=False):
        library = self.copy("lib.sh")
        self.copy("install/common.sh")
        script = self.copy(protocol + "/m-" + protocol)
        if protocol == "openvpn": self.copy("openvpn/ovpn-lib.sh")
        directory = self.system / "etc/autoscriptvpn"
        directory.mkdir(parents=True)
        (directory / "lib.sh").write_text('source "' + str(library) + '"\n')
        (directory / "theme.sh").write_text('''# 2026//ddftwb
GOLD=; NC=; AQUA=; MAGENTA=; GREEN=; RED=
theme_banner() { echo "$*"; }
theme_section() { :; }; theme_end() { :; }; theme_footer() { :; }
theme_item() { echo "$1 $2"; }
theme_ok() { echo "$*"; }; theme_err() { echo "$*"; }
''')
        self.tool("clear", "#!/bin/bash\n# 2026//ddftwb\nexit 0\n")
        self.tool("menu", "#!/bin/bash\n# 2026//ddftwb\nexit 0\n")
        config = self.system / ("etc/openvpn/server/server.conf" if protocol == "openvpn" else "etc/ipsec.conf")
        database = self.system / "etc/ikev2/users.db"
        installer = self.project / "install" / (protocol + ".sh")
        self.env["ADDON_LOG"] = str(self.work / "addon.log")
        installer.write_text('#!/bin/bash\n# 2026//ddftwb\necho install >> "$ADDON_LOG"\n' +
                             ('exit 1\n' if fail else
                              'mkdir -p "' + str(config.parent) + '" "' + str(database.parent) + '"\n' +
                              'echo installed > "' + str(config) + '"\ntouch "' + str(database) + '"\n'))
        if installed:
            config.parent.mkdir(parents=True, exist_ok=True)
            config.write_text("existing config\n")
            database.parent.mkdir(parents=True, exist_ok=True)
            database.write_text("alice Secret123 2099-01-01\n")
        self.env["TERM"] = "xterm"
        return script, config

    def run_menu(self, script, data):
        return subprocess.run(["bash", str(script)], input=data, cwd=self.work,
                              env=self.env, capture_output=True, text=True, timeout=15)

    def check_fresh_menu(self, protocol):
        script, config = self.prepare(protocol)
        result = self.run_menu(script, "x\n")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("NOT INSTALLED", result.stdout)
        self.assertIn("Install / Reinstall", result.stdout)
        self.assertNotIn("Add User", result.stdout)
        self.assertNotIn("Add OpenVPN Account", result.stdout)
        self.assertFalse(config.exists())
        self.assertFalse((self.work / "addon.log").exists())
        result = self.run_menu(script, "1\n\nx\n")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("addon first", result.stdout)
        self.assertFalse((self.work / "addon.log").exists())

    def test_fresh_openvpn_requires_explicit_install(self):
        self.check_fresh_menu("openvpn")

    def test_fresh_ikev2_requires_explicit_install(self):
        self.check_fresh_menu("ikev2")

    def check_install(self, protocol):
        script, config = self.prepare(protocol)
        result = self.run_menu(script, "i\n\nx\n")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.work / "addon.log").read_text(), "install\n")
        self.assertTrue(config.exists())
        self.assertIn("addon installed", result.stdout)
        self.assertIn("Add OpenVPN Account" if protocol == "openvpn" else "Add User", result.stdout)
        # The installer fixture has no executable bit: menus must invoke Bash.
        self.assertEqual((self.project / "install" / (protocol + ".sh")).stat().st_mode & 0o111, 0)

    def test_openvpn_install_returns_to_account_menu(self):
        self.check_install("openvpn")

    def test_ikev2_install_returns_to_account_menu(self):
        self.check_install("ikev2")

    def check_failure(self, protocol):
        script, config = self.prepare(protocol, fail=True)
        result = self.run_menu(script, "i\n\nx\n")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("installation failed", result.stdout)
        self.assertNotIn("addon installed.", result.stdout)
        self.assertFalse(config.exists())
        self.assertIn("NOT INSTALLED", result.stdout)

    def test_failed_openvpn_install_remains_optional(self):
        self.check_failure("openvpn")

    def test_failed_ikev2_install_remains_optional(self):
        self.check_failure("ikev2")

    def test_existing_addon_menu_keeps_accounts_without_reinstall(self):
        script, config = self.prepare("ikev2", installed=True)
        result = self.run_menu(script, "x\n")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("OFFLINE", result.stdout)
        self.assertIn("Add User", result.stdout)
        self.assertEqual(config.read_text(), "existing config\n")
        self.assertFalse((self.work / "addon.log").exists())

    def test_default_module_flow_excludes_addons_and_has_correct_total(self):
        source = (ROOT / "setup.sh").read_text()
        start = source.index("MODULE_TOTAL=")
        end = source.index("# ---------- install menu", start)
        flow = source[start:end]
        command = 'SCRIPT_DIR="' + str(self.project) + '''"
INSTALL_WEBUI=n; INSTALL_TELEGRAM=n
run_module() { printf '%s\n' "$2"; }
''' + flow + '\nprintf "total=%s\\n" "$MODULE_TOTAL"\n'
        result = self.run_bash(command)
        self.assertEqual(result.returncode, 0, result.stderr)
        modules = result.stdout.splitlines()
        self.assertEqual(modules[-1], "total=20")
        self.assertEqual(len(modules[:-1]), 20)
        self.assertFalse(any(p.endswith(("/openvpn.sh", "/ikev2.sh")) for p in modules[:-1]))

    def test_heal_does_not_install_missing_addons_from_enabled_package_units(self):
        self.prepare("ikev2")
        common = (ROOT / "install/common.sh").read_text()
        heal = common[common.index("heal_services() {"):].split("\n}\n", 1)[0] + "\n}\n"
        command = '''
step() { :; }; warn() { :; }; ok() { :; }; err() { :; }
HEAL_MAP=("openvpn-server@server:openvpn" "strongswan-starter:ikev2")
HEALED_REPORT=()
SCRIPT_DIR="''' + str(self.project) + '''"
''' + self.scoped(heal) + "\nheal_services\n"
        self.state.write_text(json.dumps({"openvpn-server@server": dict(active=False, enabled="enabled"),
                                         "strongswan-starter": dict(active=False, enabled="enabled")}))
        result = self.run_bash(command)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.work / "addon.log").exists())
        self.assertFalse(json.loads(self.state.read_text())["strongswan-starter"]["active"])

if __name__ == "__main__":
    unittest.main()
