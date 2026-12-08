# 2026//ddftwb
"""Sandbox regressions; no system config or service is modified.

Run: python3 -m unittest discover -s tests -p 'test_xray.py' -v
"""
import ast
import base64
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import tempfile
import time
import unittest
from datetime import datetime, timedelta
from urllib.parse import unquote, urlsplit
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
LIB = (ROOT / "lib.sh").read_text().split("# ---------- validation ----------", 1)[1]
USERS = "xray_domain() {" + (ROOT / "xray/xray-users.sh").read_text().split("xray_domain() {", 1)[1]
COMMON = (ROOT / "install/common.sh").read_text()
MERGE = "xray_merge_clients() {" + COMMON.split("xray_merge_clients() {", 1)[1].split("# ---------- architecture ----------", 1)[0]
IDENT = "01234567-89ab-4cde-8fab-0123456789ab"


def web_functions(path):
    """Load production helpers without importing Flask or starting the bot."""
    tree = ast.parse((ROOT / path).read_text())
    namespace = dict(os=os, json=json, shutil=shutil, tempfile=tempfile,
                     re=re, time=time, datetime=datetime)
    for node in tree.body:
        if isinstance(node, ast.FunctionDef) and node.name in (
                "validate_xray_config", "save_xray_config", "online_xray"):
            exec(compile(ast.Module(body=[node], type_ignores=[]), str(path), "exec"), namespace)
    return namespace


class Sandbox(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="autovpn-xray-")
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.records = self.work / "users"
        self.records.mkdir()
        self.config = self.work / "config.json"
        self.config.write_text((ROOT / "config/xray.json").read_text())
        self.log = self.work / "access.log"

    def shell(self, code, data="", check=True):
        env = dict(os.environ, TEST_WORK=str(self.work))
        prelude = LIB + "\n" + USERS + r'''
USERS_DIR="$TEST_WORK/users"
XRAY_CONFIG="$TEST_WORK/config.json"
XRAY_LOG="$TEST_WORK/access.log"
FAIL_RESTART=0
xray_validate() { jq empty "$1"; }
systemctl() { if [[ "$1" == restart ]]; then [[ "$FAIL_RESTART" != 1 ]]; else return 0; fi; }
theme_err() { echo "$*" >&2; }
theme_ok() { :; }
xray_domain() { echo review.invalid; }
xray_show_links() { :; }
'''
        result = subprocess.run(["bash", "-c", prelude + "\n" + code], input=data,
                                text=True, capture_output=True, env=env, cwd=ROOT, timeout=20)
        if check:
            self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        return result

    def record(self, user, proto, ident=IDENT, expiry="unlimited"):
        record = dict(username=user, protocol=proto, uuid=ident, expiry=expiry,
                      data_limit_gb=0, conn_limit=0, created="2020-01-02")
        (self.records / (user + ".json")).write_text(json.dumps(record))
        return record

    def clients(self):
        return {i["tag"]: i.get("settings", {}).get("clients", [])
                for i in json.loads(self.config.read_text())["inbounds"]}

    def collector(self, snapshot):
        fixture = self.work / "stats.json"
        fixture.write_text(snapshot if isinstance(snapshot, str) else json.dumps(snapshot))
        source = (ROOT / "tools/usage-collect.sh").read_text().split("# ---------- SSH:", 1)[0]
        for old, new in (("/etc/vpn/usage", str(self.work / "usage")),
                         ("/etc/vpn/users", str(self.records)),
                         ("/etc/xray/config.json", str(self.config))):
            source = source.replace(old, new)
        return self.shell('xray() { cat "$TEST_WORK/stats.json"; }\n' + source)


class AccountTests(Sandbox):
    def test_all_protocols_add_change_remove(self):
        for proto in ("vmess", "vless", "reality", "trojan", "ssws"):
            with self.subTest(proto=proto):
                self.shell('_jq_add ' + proto + ' ' + IDENT + ' alice "$(xray_client_field ' + proto + ')"')
                populated = {tag for tag, clients in self.clients().items() if clients}
                self.assertEqual(populated, set(self.shell("xray_tags_for " + proto).stdout.split()))
                self.shell('_jq_set_uuid ' + proto + ' alice ' + IDENT.upper() + ' "$(xray_client_field ' + proto + ')"')
                field = "id" if proto in ("vmess", "vless", "reality") else "password"
                for clients in self.clients().values():
                    if clients:
                        self.assertEqual(clients[0][field], IDENT.upper())
                self.shell("_jq_remove " + proto + " alice")
                self.assertFalse(any(self.clients().values()))

    def test_password_record_preserves_case_and_json_escaping(self):
        self.shell('user_record alice trojan \'MiXeD?@:/#%"\' unlimited 0 0')
        self.assertEqual(json.loads((self.records / "alice.json").read_text())["uuid"], 'MiXeD?@:/#%"')

    def test_record_failure_preserves_old_record(self):
        old = self.record("alice", "vless")
        result = self.shell('jq() { return 1; }; user_record alice vless ' + IDENT + ' unlimited 1 1', check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(json.loads((self.records / "alice.json").read_text()), old)
        self.assertFalse(list(self.records.glob(".record.*")))

    def test_record_update_keeps_creation_date(self):
        self.record("alice", "vless")
        self.shell('user_record alice vless ' + IDENT + ' unlimited 1 1')
        self.assertEqual(json.loads((self.records / "alice.json").read_text())["created"], "2020-01-02")

    def test_invalid_uuid_rejected_for_vless(self):
        self.assertNotEqual(self.shell('user_record alice vless not-a-uuid unlimited 0 0', check=False).returncode, 0)
        self.assertFalse((self.records / "alice.json").exists())

    def test_add_record_failure_removes_client(self):
        result = self.shell('user_record() { return 1; }; xray_add_user vless', "alice\n0\n", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any(self.clients().values()))
        self.assertFalse((self.records / "alice.json").exists())

    def test_hyphenated_username_is_not_a_duplicate(self):
        self.shell('_jq_add vless ' + IDENT + ' alice-other id')
        self.shell('xray_add_user vless', "alice\n0\n")
        self.assertEqual({c["email"] for c in self.clients()["vless-ws-tls"]}, {"alice", "alice-other"})

    def test_invalid_expiry_does_not_create_a_client(self):
        for days in ("999999999999999", "3651", "-1"):
            with self.subTest(days=days):
                result = self.shell("xray_add_user vless", "alice\n" + days + "\n", check=False)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(any(self.clients().values()))

    def test_expiry_with_leading_zero_is_decimal(self):
        self.shell("xray_add_user vless", "alice\n08\n")
        expected = (datetime.now() + timedelta(days=8)).strftime("%Y-%m-%d")
        self.assertEqual(json.loads((self.records / "alice.json").read_text())["expiry"], expected)

    def test_trojan_links_percent_encode_password(self):
        output = self.shell(USERS + "\nclear() { :; }\nxray_show_links trojan alice 'MiXeD?@:/#%' review.invalid unlimited").stdout
        links = [line for line in output.splitlines() if line.startswith("trojan://")]
        self.assertEqual(len(links), 2)
        for link in links:
            self.assertEqual(unquote(urlsplit(link).username), "MiXeD?@:/#%")
            self.assertEqual(urlsplit(link).hostname, "review.invalid")

    def test_password_edit_preserves_case_and_record(self):
        for proto in ("trojan", "ssws"):
            with self.subTest(proto=proto):
                self.record("alice", proto)
                self.shell('_jq_add ' + proto + ' ' + IDENT + ' alice password')
                self.shell('_pick_user() { echo alice; }; xray_edit_uuid ' + proto, "MiXeD?@:/#%\nYES\n")
                record = json.loads((self.records / "alice.json").read_text())
                self.assertEqual(record["uuid"], "MiXeD?@:/#%")
                self.assertEqual(record["created"], "2020-01-02")
                for clients in self.clients().values():
                    if clients:
                        self.assertEqual(clients[0]["password"], "MiXeD?@:/#%")
                self.shell('_jq_remove ' + proto + ' alice')

    def test_password_edit_record_failure_restores_credential(self):
        self.record("alice", "trojan")
        self.shell('_jq_add trojan ' + IDENT + ' alice password')
        result = self.shell('_pick_user() { echo alice; }; user_record() { return 1; }; xray_edit_uuid trojan',
                            "NewPassword\nYES\n", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.clients()["trojan-ws-tls"][0]["password"], IDENT)

    def test_apply_checks_restart_return_even_if_active(self):
        old = self.config.read_bytes()
        (self.work / "new.json").write_text('{"inbounds":[]}')
        result = self.shell('FAIL_RESTART=1; xray_apply "$TEST_WORK/new.json"', check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.config.read_bytes(), old)
        self.assertFalse(list(self.work.glob("*.rollback.*")))

    def test_apply_move_failure_keeps_live_config(self):
        old = self.config.read_bytes()
        (self.work / "new.json").write_text('{"inbounds":[]}')
        self.assertNotEqual(self.shell('mv() { return 1; }; xray_apply "$TEST_WORK/new.json"', check=False).returncode, 0)
        self.assertEqual(self.config.read_bytes(), old)

    def test_apply_invalid_candidate_keeps_live_config(self):
        old = self.config.read_bytes()
        (self.work / "new.json").write_text('invalid json')
        self.assertNotEqual(self.shell('xray_apply "$TEST_WORK/new.json"', check=False).returncode, 0)
        self.assertEqual(self.config.read_bytes(), old)

    def test_merge_keeps_empty_inbounds_and_populates_only_missing_ones(self):
        old = json.loads(self.config.read_text())
        for inbound in old["inbounds"]:
            if inbound["tag"] == "vless-ws-tls":
                inbound["settings"]["clients"] = [{"email": "alice", "id": IDENT}]
        old["inbounds"] = [i for i in old["inbounds"] if i["tag"] != "vless-reality"]
        (self.work / "old.json").write_text(json.dumps(old))
        self.shell(MERGE + '\nxray_merge_clients "$XRAY_CONFIG" "$TEST_WORK/old.json" "$TEST_WORK/merged.json"')
        merged = {i["tag"]: i for i in json.loads((self.work / "merged.json").read_text())["inbounds"]}
        self.assertEqual(merged["vless-reality"]["settings"]["clients"][0]["email"], "alice")
        self.assertEqual(merged["vless-mkcp"]["settings"]["clients"], [])
        self.assertEqual(merged["api"]["settings"], {"address": "127.0.0.1"})

    def test_mixed_protocol_expiry_removes_every_expired_client(self):
        self.expiry_case(False)

    def test_installer_stages_and_preserves_live_clients_on_failure(self):
        source = (ROOT / "install/xray.sh").read_text()
        render = source.split("# Back up the live config", 1)[1].split("# ---------- Xray service ----------", 1)[0]
        render = "# Back up the live config" + render
        validate = "nginx -t" + source.split("nginx -t", 1)[1].split("systemctl daemon-reload", 1)[0]
        for name in ("nginx/conf.d", "vpn"):
            (self.work / name).mkdir(parents=True)
        self.shell("_jq_add vless " + IDENT + " alice id")
        old = self.config.read_bytes()
        program = MERGE + '\nBASE_DIR="' + str(ROOT) + '"\n' + r'''
domain=review.invalid
MKCP_SEED=reviewseed
REALITY_PRIVKEY=placeholder
REALITY_SHORTID=1234abcd
REALITY_DEST=www.google.com:443
REALITY_SNI=www.google.com
err() { echo "$*" >&2; }
_INSTALL_CLEANUP_PATHS=()
trap 'for path in "${_INSTALL_CLEANUP_PATHS[@]}"; do rm -rf -- "$path"; done' EXIT
ensure_panel_location() { :; }
nginx_site_compat() { :; }
systemctl() { return 1; }
nginx() { return 0; }
'''
        for mode in ("success", "invalid", "merge", "backup"):
            with self.subTest(mode=mode):
                self.config.write_bytes(old)
                mocked = 'xray() { jq empty "$3"; }\n'
                if mode == "invalid":
                    mocked = 'xray() { return 1; }\n'
                elif mode == "merge":
                    mocked += 'xray_merge_clients() { return 1; }\n'
                elif mode == "backup":
                    mocked += 'cp() { return 1; }\n'
                body = render + validate
                body = body.replace("/etc/xray", str(self.work)).replace("/etc/vpn", str(self.work / "vpn"))
                body = body.replace("/etc/nginx", str(self.work / "nginx"))
                body = body.replace("/usr/local/bin/xray", shutil.which("bash"))
                result = self.shell(program + mocked + body, check=False)
                self.assertEqual(result.returncode == 0, mode == "success", result.stderr)
                if mode != "success":
                    self.assertEqual(self.config.read_bytes(), old)
                self.assertEqual(self.clients()["vless-ws-tls"][0]["email"], "alice")
                self.assertFalse(list(self.work.glob(".install.*")))

    def test_failed_expiry_keeps_records_for_retry(self):
        self.expiry_case(True)

    def expiry_case(self, fail):
        for user, proto in (("alpha", "vmess"), ("bravo", "vless"), ("charlie", "trojan"), ("delta", "ssws")):
            self.record(user, proto, expiry="2000-01-01")
            self.shell('_jq_add ' + proto + ' ' + IDENT + ' ' + user + ' "$(xray_client_field ' + proto + ')"')
        count = sum(len(c) for c in self.clients().values())
        source = "now=$(date" + (ROOT / "tools/expire-accounts.sh").read_text().split("now=$(date", 1)[1]
        source = source.replace('"/etc/vpn/usage/$', '"' + str(self.work / "usage") + '/$')
        result = self.shell('set -u\nSCOPE=xray\nFAIL_RESTART=' + str(int(fail)) + '\n' + source, check=False)
        self.assertEqual(result.returncode, int(fail), result.stderr)
        self.assertEqual(len(list(self.records.glob("*.json"))), 4 if fail else 0)
        self.assertEqual(sum(len(c) for c in self.clients().values()), count if fail else 0)

    def test_json_counters_accumulate_deltas_and_resets(self):
        self.record("alice", "vless")
        def snapshot(up, down):
            return {"stat": [{"name": "user>>>alice>>>traffic>>>uplink", "value": str(up)},
                             {"name": "user>>>alice>>>traffic>>>downlink", "value": down},
                             {"name": "user>>>../outside>>>traffic>>>uplink", "value": "999"}]}
        for up, down, total in ((100, 200, 300), (130, 250, 380), (4, 9, 393), (4, 9, 393)):
            self.collector(snapshot(up, down))
            usage = json.loads((self.work / "usage/alice.json").read_text())
            self.assertEqual(usage["used_bytes"], total)
            self.assertTrue(usage["usage_available"])
        self.collector("invalid json")
        self.assertEqual(json.loads((self.work / "usage/alice.json").read_text())["used_bytes"], 393)



class LinkBuilderTests(Sandbox):
    """lib.sh builds every share link exactly once, for xray/xray-users.sh
    (public endpoint behind nginx) and dnstt/m-dnstt (loopback endpoint
    behind dnstt-client). Both menus must keep handing out the same URIs."""

    def vmess_payload(self, code):
        out = self.shell(code).stdout
        self.assertTrue(out.startswith("vmess://"), out)
        self.assertNotIn("\n", out)
        return json.loads(base64.b64decode(out[len("vmess://"):]))

    def test_vmess_ws_tls_link_is_the_old_json_field_for_field(self):
        payload = self.vmess_payload(
            f"xray_vmess_ws_link alice vpn.example.com 443 {IDENT} ws /vmess tls vpn.example.com vpn.example.com")
        self.assertEqual(payload, {
            "v": "2", "ps": "alice", "add": "vpn.example.com", "port": "443",
            "id": IDENT, "aid": "0", "net": "ws", "type": "none",
            "host": "vpn.example.com", "path": "/vmess", "tls": "tls",
            "sni": "vpn.example.com"})

    def test_vmess_ws_link_without_tls_has_no_sni_field(self):
        payload = self.vmess_payload(
            f"xray_vmess_ws_link alice-dnstt 127.0.0.1 10000 {IDENT} ws /vmess none dnstt.example.com")
        self.assertNotIn("sni", payload)
        self.assertEqual((payload["add"], payload["port"], payload["path"], payload["tls"]),
                         ("127.0.0.1", "10000", "/vmess", "none"))

    def test_vless_uri_keeps_the_query_order_the_menus_print(self):
        tls = self.shell(
            f"xray_vless_uri alice {IDENT} vpn.example.com 443 tls ws %2Fvless vpn.example.com").stdout
        self.assertEqual(tls, f"vless://{IDENT}@vpn.example.com:443?encryption=none&security=tls"
                              f"&sni=vpn.example.com&type=ws&path=%2Fvless#alice")
        plain = self.shell(
            f"xray_vless_uri alice-dnstt {IDENT} 127.0.0.1 10000 none tcp").stdout
        self.assertEqual(plain, f"vless://{IDENT}@127.0.0.1:10000?encryption=none"
                                f"&security=none&type=tcp#alice-dnstt")

    def test_trojan_uri_encodes_the_password_once(self):
        out = self.shell('xray_trojan_uri alice "p@ss:wd/1" vpn.example.com 443 tls ws '
                         '%2Ftrojan-ws vpn.example.com').stdout
        self.assertEqual(out, "trojan://p%40ss%3Awd%2F1@vpn.example.com:443?security=tls"
                              "&sni=vpn.example.com&type=ws&path=%2Ftrojan-ws#alice")

    def test_ss_uri_encodes_the_plugin_flags_like_the_menu_links(self):
        out = self.shell("xray_ss_uri alice aes-128-gcm secret vpn.example.com 443 tls "
                         "vpn.example.com /ss-ws").stdout
        body, plugin = out.split("/?plugin=", 1)
        self.assertEqual(plugin, "v2ray-plugin%3Btls%3Bhost%3Dvpn.example.com"
                                 "%3Bpath%3D%2Fss-ws#alice")
        raw = body[len("ss://"):]
        raw += "=" * (-len(raw) % 4)
        self.assertEqual(base64.urlsafe_b64decode(raw).decode(),
                         "aes-128-gcm:secret@vpn.example.com:443")

    def test_ss_uri_loopback_form_carries_the_path_only(self):
        out = self.shell('xray_ss_uri alice-dnstt aes-128-gcm secret 127.0.0.1 10000 "" "" '
                         "/ss-ws").stdout
        self.assertEqual(out.split("/?plugin=", 1)[1],
                         "v2ray-plugin%3Bpath%3D%2Fss-ws#alice-dnstt")

    def ns_status(self, probe, ns="dnstt.example.com", main="vpn.example.com"):
        code = "AUTOVPN_NS_CHECK_CMD=%s ns_record_status %s %s" % (
            shlex.quote(probe), ns, main)
        return self.shell(code).stdout.strip()

    def test_ns_record_status_classifies_the_delegation(self):
        self.assertEqual(self.ns_status("true"), "missing")
        self.assertEqual(self.ns_status("printf 'vpn.example.com.\\n'"), "ok vpn.example.com")
        self.assertEqual(self.ns_status("printf 'VPN.EXAMPLE.COM.\\n'"), "ok vpn.example.com")
        self.assertEqual(self.ns_status("printf 'ns1.other.net.\\n'"), "mismatch ns1.other.net")
        self.assertEqual(self.ns_status("printf 'a.example.net.\\nb.example.net.\\n'"),
                         "mismatch a.example.net b.example.net")

    def test_ns_record_status_is_unknown_without_a_domain_or_a_probe(self):
        self.assertEqual(self.shell('ns_record_status "" ""').stdout.strip(), "unknown")
        self.assertEqual(self.shell(
            "PATH=/nonexistent ns_record_status dnstt.example.com vpn.example.com"
        ).stdout.strip(), "unknown")


class OnlineTests(Sandbox):
    def test_shell_panel_bot_read_real_email_not_routing_tag(self):
        now = datetime.now().strftime("%Y/%m/%d %H:%M:%S")
        old = (datetime.now() - timedelta(hours=1)).strftime("%Y/%m/%d %H:%M:%S")
        self.log.write_text(
            now + ".123456 from tcp:1.2.3.4:123 accepted tcp:example.test:80 [vless-ws-tls >> direct] email: alice\n" +
            now + " from tcp:[2001:db8::1]:456 accepted tcp:example.test:80 [trojan-grpc >> direct] email: bravo\n" +
            now + " from tcp:1.2.3.4:123 rejected tcp:example.test:80 [vless-ws-tls >> direct] email: denied\n" +
            now + " from tcp:1.2.3.4:123 accepted tcp:example.test:80 [anonymous >> direct]\n" +
            old + " from tcp:1.2.3.4:123 accepted tcp:example.test:80 [vless-ws-tls >> direct] email: expired\n")
        self.assertEqual(self.shell("xray_online_users 15").stdout.splitlines(), ["alice|1.2.3.4", "bravo|2001:db8::1"])
        for path in ("webui/app.py", "webui/telegram_bot.py"):
            env = web_functions(path)
            env["XRAY_ACCESS_LOG"] = str(self.log)
            self.assertEqual(env["online_xray"](), {"alice": 1, "bravo": 1})


class WebApplyTests(Sandbox):
    def test_apply_and_failures_in_panel_and_bot(self):
        for path in ("webui/app.py", "webui/telegram_bot.py"):
            for mode in ("success", "invalid", "restart", "inactive", "backup", "serialization", "restore"):
                with self.subTest(path=path, mode=mode):
                    self.config.write_text('{"inbounds":[],"old":true}')
                    old = self.config.read_bytes()
                    env = web_functions(path)
                    env.update(XRAY_CONFIG=str(self.config), XRAY_CONFIG_BAK=str(self.config) + ".bak")
                    restarts = []
                    def run_cmd(args, timeout):
                        if args[0] == "xray":
                            self.assertEqual(self.config.read_bytes(), old)
                            candidate = Path(args[-1])
                            self.assertTrue(candidate.name.endswith(".json"))
                            self.assertEqual(candidate.stat().st_mode & 0o777, 0o600)
                            return (1 if mode == "invalid" else 0), "", ""
                        restarts.append(args)
                        return (1 if mode in ("restart", "restore") and len(restarts) == 1 else 0), "", ""
                    env["run_cmd"] = run_cmd
                    env["service_status"] = lambda unit: "inactive" if mode == "inactive" and len(restarts) == 1 else "active"
                    replace = os.replace
                    def replace_mock(source, target):
                        if mode == "restore" and "rollback" in str(source):
                            raise OSError("injected restore failure")
                        return replace(source, target)
                    value = {"bad": object()} if mode == "serialization" else {"inbounds": [], "new": True}
                    with patch.object(os, "replace", side_effect=replace_mock):
                        if mode == "backup":
                            with patch.object(shutil, "copyfile", side_effect=OSError("injected backup failure")):
                                ok, message = env["save_xray_config"](value)
                        else:
                            ok, message = env["save_xray_config"](value)
                    self.assertEqual(ok, mode == "success", message)
                    if mode not in ("success", "restore"):
                        self.assertEqual(self.config.read_bytes(), old)
                    if mode == "restore":
                        copies = list(self.work.glob(".xray-rollback-*"))
                        self.assertEqual(len(copies), 1)
                        self.assertEqual(copies[0].read_bytes(), old)
                        self.assertIn(str(copies[0]), message)
                        copies[0].unlink()
                    else:
                        self.assertFalse(list(self.work.glob(".xray-*")))
                    if mode == "success":
                        self.assertEqual(self.config.stat().st_mode & 0o777, 0o600)
                        self.assertEqual(json.loads(self.config.read_text()), value)


if __name__ == "__main__":
    unittest.main()
