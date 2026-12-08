# 2026//ddftwb
"""Exercise actual setup prompts and domain changes in a private filesystem."""
import subprocess
import json
import sys
import ast
import re
import unittest
from unittest.mock import Mock

from test_install_lifecycle import LifecycleSandbox, ROOT


class PromptSandbox(LifecycleSandbox):
    def setUp(self):
        super().setUp()
        self.common = self.copy("install/common.sh")
        self.common.write_text(self.common.read_text().replace("/run/lock/autovpn-gateway.lock", str(self.work / "gateway.lock")))
        self.copy("install/transaction.sh", scoped=False)
        self.copy("install/deploy.sh")
        for name in ("etc/xray", "etc/v2ray", "etc/vpn", "root"):
            (self.system / name).mkdir(parents=True, exist_ok=True)

    def helper(self, command, data=""):
        return subprocess.run(["bash", "-uc", f'source "{self.common}"; {command}'],
                              cwd=self.work, env=self.env, input=data,
                              capture_output=True, text=True, timeout=5)


class SetupPromptTests(PromptSandbox):
    def test_dns_tunnel_consumers_reject_corrupt_saved_domains(self):
        (self.system / "root/domain").write_text("vpn.example.com\n")
        for module, key in (("dnsboost", "DNSBOOST_NS_DOMAIN"), ("slipstream", "SLIPSTREAM_NS_DOMAIN")):
            with self.subTest(module=module):
                (self.system / f"etc/vpn/{module}.conf").write_text(f'{key}="invalid_name"\n')
                text = (ROOT / f"install/{module}.sh").read_text()
                start = text.index("# ---------- domains ----------")
                end = text.index("\n# ----------", start + 1)
                result = self.helper(self.scoped(text[start:end]))
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_dns_prompt_eof_never_saves_incomplete_choice(self):
        script = self.copy("tools/dns-change.sh")
        directory = self.system / "etc/autoscriptvpn"
        directory.mkdir(parents=True)
        (directory / "lib.sh").write_text("pause() { :; }\n")
        (directory / "theme.sh").write_text('theme_banner() { :; }; theme_kv() { :; }; theme_item() { :; }; theme_footer() { :; }\n')
        self.tool("clear", "#!/bin/bash\n# 2026//ddftwb\nexit 0\n")
        for data in ("", "6\n", "6\n1.1.1.1\n"):
            with self.subTest(data=data):
                result = subprocess.run(["bash", str(script)], input=data, env=self.env,
                                        capture_output=True, text=True, timeout=5)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse((self.system / "etc/vpn/dns.conf").exists())

    def test_embedded_whitespace_is_not_silently_concatenated(self):
        result = self.helper("setup_domain", "vpn .example.com\nvpn.example.com\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "vpn.example.com\n")
        self.assertIn("valid fully-qualified", result.stderr)

    def test_blank_management_answers_and_eof_use_displayed_defaults(self):
        self.assertEqual(self.helper('ask_yes_no "Install? [Y/n]:" y').stdout, "y\n")
        self.assertEqual(self.helper('ask_yes_no "Install? [Y/n]:" y', "\n").stdout, "y\n")

    def test_invalid_main_domain_can_be_corrected_at_same_prompt(self):
        result = self.helper("setup_domain", "bad/name\nHTTPS://VPN.EXAMPLE.COM:443/path\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "vpn.example.com\n")

    def test_corrupt_root_domain_does_not_prevent_new_input(self):
        (self.system / "root/domain").write_text("bad_domain\n")
        result = self.helper("setup_domain", "vpn.example.com\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "vpn.example.com\n")

    def test_eof_without_domain_fails_without_writes(self):
        result = self.helper("setup_domain")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.system / "etc/xray/domain").exists())

    def test_saved_main_domain_synchronizes_aliases_on_resume(self):
        (self.system / "etc/xray/domain").write_text("VPN.EXAMPLE.COM.\n")
        (self.system / "root/domain").write_text("old.example.com\n")
        text = (ROOT / "setup.sh").read_text()
        block = text[text.index("# ---------- domain ----------"):text.index("# ---------- ask about Web UI")]
        prelude = 'clear() { :; }; theme_banner() { :; }; domain_dns_check() { return 0; };\n'
        result = self.helper(prelude + self.scoped(block), "\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        for name in ("etc/xray/domain", "etc/v2ray/domain", "root/domain"):
            self.assertEqual((self.system / name).read_text(), "vpn.example.com\n", name)

    def test_slowdns_rejects_shell_text_and_accepts_normalized_hostname(self):
        data = 'dns.example.com"; false; #\nDNS.EXAMPLE.COM.\n'
        result = self.helper("setup_slowdns_domain", data)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "dns.example.com\n")
        self.assertEqual((self.system / "etc/vpn/slowdns.conf").read_text().count("NS_DOMAIN="), 1)
        self.assertNotIn("false", (self.system / "etc/vpn/slowdns.conf").read_text())

    def test_invalid_saved_slowdns_domain_is_repaired(self):
        settings = self.system / "etc/vpn/slowdns.conf"
        settings.write_text('NS_DOMAIN="invalid_name"\n')
        result = self.helper("setup_slowdns_domain", "dns.example.com\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "dns.example.com\n")

    def test_slowdns_default_requires_valid_main_domain(self):
        result = self.helper("setup_slowdns_domain")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.system / "etc/vpn/slowdns.conf").exists())

    def test_hostname_label_and_total_lengths_match_gateway_validator(self):
        for name in ("a" * 64 + ".example.com", ".".join(["a" * 63] * 4)):
            with self.subTest(length=len(name)):
                self.assertNotEqual(self.helper('valid_domain "' + name + '"').returncode, 0)

    def test_management_choices_accept_full_words_and_reprompt_invalid_input(self):
        source = (ROOT / "setup.sh").read_text()
        block = source[source.index("# ---------- ask about Web UI"):source.index("# ---------- run installer modules")]
        result = self.helper(block + '\nprintf "%s %s" "$INSTALL_WEBUI" "$INSTALL_TELEGRAM"', "maybe\nNo\nyes\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "n y")

    def test_anytls_retry_preserves_custom_prompt_domain(self):
        script = self.copy("install/anytls.sh")
        (self.system / "etc/xray/domain").write_text("vpn.example.com\n")
        # Execute the real prompt branch, stopping before package/network work.
        text = script.read_text()
        script.write_text(text[:text.index('step "Installing AnyTLS')] + 'printf "%s\n" "$ANYTLS_DOMAIN"\n')
        state = self.work / "prompt-state"
        self.env["AUTOVPN_PROMPT_STATE_FILE"] = str(state)
        first = subprocess.run(["bash", str(script)], input="custom.example.com\n", env=self.env,
                               capture_output=True, text=True, timeout=5)
        self.assertEqual(first.returncode, 0, first.stderr)
        self.env["AUTOVPN_RETRY"] = "1"
        retry = subprocess.run(["bash", str(script)], input="", env=self.env,
                               capture_output=True, text=True, timeout=5)
        self.assertEqual(retry.returncode, 0, retry.stderr)
        self.assertTrue(retry.stdout.endswith("custom.example.com\n"))

    def test_invalid_anytls_choice_can_be_corrected_before_retry(self):
        script = self.copy("install/anytls.sh")
        (self.system / "etc/xray/domain").write_text("vpn.example.com\n")
        text = script.read_text()
        script.write_text(text[:text.index('step "Installing AnyTLS')] + 'printf "%s\n" "$ANYTLS_DOMAIN"\n')
        result = subprocess.run(["bash", str(script)], input="bad_domain\ncustom.example.com\n",
                                env=self.env, capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(result.stdout.endswith("custom.example.com\n"))

    def test_failed_alias_write_restores_earlier_domain_files(self):
        root_domain = self.system / "root/domain"
        root_domain.write_text("old.example.com\n")
        (self.system / "etc/xray/domain").mkdir()
        result = self.helper('save_main_domain "new.example.com"')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(root_domain.read_text(), "old.example.com\n")

    def test_gateway_hook_reuses_parent_lock_without_deadlock(self):
        lock = self.system / "run/lock/autovpn-gateway.lock"
        lock.parent.mkdir(parents=True)
        script = '''
import importlib.util, os, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("gate", sys.argv[1])
gate = importlib.util.module_from_spec(spec); spec.loader.exec_module(gate)
manager = gate.Gateway(Path(sys.argv[2]), wait=lambda _: None)
manager.gate = lambda action: None
manager.execute("regen-config")
'''
        runner = self.work / "hook.py"
        runner.write_text(script)
        command = ('exec 8>>"' + str(lock) + '"; flock -n 8 || exit 1; '
                   'export AUTOVPN_GATEWAY_LOCK_HELD=1; "' + sys.executable + '" "' + str(runner) +
                   '" "' + str(ROOT / "tools/gateway.py") + '" "' + str(self.system) + '"')
        result = self.helper(command)
        self.assertEqual(result.returncode, 0, result.stderr)



class NsDomainConflictTests(PromptSandbox):
    """The DNS router picks a backend by QNAME suffix (dns-router.py
    pick_backend), so two tunnels can never share an NS domain and one
    name can never sit under another — the branch checked first would
    swallow the queries meant for the other tunnel."""

    def save_tunnel_domain(self, name, key, domain):
        path = self.system / "etc/vpn" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text('%s="%s"\n' % (key, domain))
        return path

    def test_domains_overlap_rejects_equal_and_nested_names(self):
        for a, b in (("dnstt.example.com", "dnstt.example.com"),
                     ("x.dnstt.example.com", "dnstt.example.com"),
                     ("dnstt.example.com", "x.dnstt.example.com"),
                     ("DNS.EXAMPLE.COM.", "dns.example.com")):
            with self.subTest(a=a, b=b):
                self.assertEqual(self.helper('domains_overlap "%s" "%s"' % (a, b)).returncode, 0)
        for a, b in (("dns.example.com", "dnstt.example.com"),
                     ("v2dns.example.com", "slip.example.com")):
            with self.subTest(a=a, b=b):
                self.assertNotEqual(self.helper('domains_overlap "%s" "%s"' % (a, b)).returncode, 0)

    def test_conflict_names_the_file_that_already_answers(self):
        self.save_tunnel_domain("slowdns.conf", "NS_DOMAIN", "dns.example.com")
        own = str(self.system / "etc/vpn/slowdns-xray.conf")
        result = self.helper('ns_domain_conflict "dns.example.com" "%s"' % own)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("slowdns.conf", result.stdout)
        self.assertIn("dns.example.com", result.stdout)

    def test_a_tunnel_never_conflicts_with_its_own_saved_domain(self):
        self.save_tunnel_domain("slowdns-xray.conf", "NS_DOMAIN", "dnstt.example.com")
        own = str(self.system / "etc/vpn/slowdns-xray.conf")
        result = self.helper('ns_domain_conflict "dnstt.example.com" "%s"' % own)
        self.assertNotEqual(result.returncode, 0, result.stdout)

    def test_slowdns_xray_domain_refuses_a_nested_name(self):
        self.save_tunnel_domain("slowdns.conf", "NS_DOMAIN", "dnstt.example.com")
        result = self.helper("setup_slowdns_xray_domain", "x.dnstt.example.com\n")
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertFalse((self.system / "etc/vpn/slowdns-xray.conf").exists())

    def test_slowdns_domain_refuses_a_name_another_tunnel_owns(self):
        self.save_tunnel_domain("slipstream.conf", "SLIPSTREAM_NS_DOMAIN", "slip.example.com")
        result = self.helper("setup_slowdns_domain", "slip.example.com\n")
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.system / "etc/vpn/slowdns.conf").exists())


class DomainChangeTests(PromptSandbox):
    def prepare_domain(self, renewal):
        script = self.copy("tools/domain.sh")
        directory = self.system / "etc/autoscriptvpn"
        directory.mkdir(parents=True)
        (directory / "lib.sh").write_text('pause() { :; }\n')
        (directory / "theme.sh").write_text('theme_banner() { :; }; theme_err() { echo "$*" >&2; }; theme_warn() { :; }; theme_ok() { :; }\n')
        self.tool("clear", "#!/bin/bash\n# 2026//ddftwb\nexit 0\n")
        self.tool("menu", "#!/bin/bash\n# 2026//ddftwb\nexit 0\n")
        for name in ("etc/nginx/conf.d", "etc/vpn/tls"):
            (self.system / name).mkdir(parents=True)
        for name in ("etc/xray/domain", "etc/v2ray/domain", "root/domain"):
            (self.system / name).write_text("old.example.com\n")
        (self.system / "etc/nginx/conf.d/xray.conf").write_text("server { server_name old.example.com; }\n")
        self.certificate = self.system / "etc/xray/cert.crt"
        self.certificate.write_text("old certificate\n")
        renew = self.project / "tools/cert-renew.sh"
        renew.write_text("#!/bin/bash\n# 2026//ddftwb\n" + renewal)
        return script

    def run_change(self, script, data="new.example.com\n"):
        return subprocess.run(["bash", str(script)], input=data, cwd=self.work,
                              env=self.env, capture_output=True, text=True, timeout=30)

    def test_failed_deployment_restores_domain_site_and_live_certificate(self):
        script = self.prepare_domain('echo replacement > "' + str(self.system / "etc/xray/cert.crt") + '"\nexit 1\n')
        before = {p: p.read_bytes() for p in self.system.rglob("*") if p.is_file()}
        result = self.run_change(script)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual({p: p.read_bytes() for p in before}, before)

    def test_domain_change_holds_shared_install_lock_through_renewal(self):
        script = self.prepare_domain('if flock -n "$AUTOVPN_INSTALL_LOCK_FILE" -c true; then exit 1; fi\n')
        result = self.run_change(script)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.system / "etc/xray/domain").read_text(), "new.example.com\n")

    def test_empty_input_cancels_without_mutation(self):
        script = self.prepare_domain("exit 99\n")
        before = self.certificate.read_bytes()
        result = self.run_change(script, "\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.certificate.read_bytes(), before)
        self.assertEqual((self.system / "etc/xray/domain").read_text(), "old.example.com\n")

    def test_failed_service_apply_recovers_prior_service_state(self):
        script = self.prepare_domain('systemctl restart nginx\nexit 1\n')
        self.state.write_text(json.dumps({"nginx": dict(active=False, enabled="disabled")}))
        result = self.run_change(script)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(json.loads(self.state.read_text())["nginx"]["active"])


class TelegramPromptTests(PromptSandbox):
    def setUp(self):
        super().setUp()
        self.script = self.copy("install/telegram.sh")
        self.copy("webui/telegram_bot.py")
        self.copy("webui/autovpn-telegram.service")
        (self.system / "etc/systemd/system").mkdir(parents=True)
        with self.common.open("a") as stream:
            stream.write('\npython3() { cat >/dev/null; [[ "${AUTH_FAIL:-0}" != 1 ]]; }\nenable_service() { systemctl enable "$1" && systemctl restart "$1"; }\n')
        self.settings = self.system / "etc/vpn/telegram.conf"
        self.token = "123456:FixtureSecret"

    def install(self, data):
        result = subprocess.run(["bash", str(self.script)], input=data, cwd=self.work, env=self.env,
                                capture_output=True, text=True, timeout=8)
        self.assertNotIn(self.token, result.stdout + result.stderr)
        return result

    def test_closed_chat_input_never_commits_partial_credentials(self):
        result = self.install(self.token + "\n")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.settings.exists())

    def test_invalid_token_and_chat_are_reprompted_before_save(self):
        result = self.install("bad token\n" + self.token + "\ninvalid\n-100123456\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("CHAT_ID=-100123456", self.settings.read_text())
        self.assertEqual(self.settings.stat().st_mode & 0o777, 0o600)

    def test_auth_failure_preserves_previous_credentials(self):
        self.settings.write_text("BOT_TOKEN=111:OldSecret\nCHAT_ID=555\n")
        before = self.settings.read_bytes()
        self.env.update(AUTOVPN_TELEGRAM_RECONFIGURE="1", AUTH_FAIL="1")
        result = self.install(self.token + "\n777\n")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.settings.read_bytes(), before)

    def test_restart_failure_restores_previous_credentials_and_state(self):
        self.settings.write_text("BOT_TOKEN=111:OldSecret\nCHAT_ID=555\n")
        before = self.settings.read_bytes()
        self.env.update(AUTOVPN_TELEGRAM_RECONFIGURE="1", LIFECYCLE_FAIL_UNIT="autovpn-telegram")
        result = self.install(self.token + "\n777\n")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.settings.read_bytes(), before)
        self.assertFalse(json.loads(self.state.read_text()).get("autovpn-telegram", {}).get("active", False))

    def test_empty_token_skips_without_starting_service(self):
        result = self.install("")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.settings.exists())
        self.assertFalse(json.loads(self.state.read_text()).get("autovpn-telegram", {}).get("active", False))


class WebUIPromptTests(PromptSandbox):
    def credentials(self, data="", fail_secret=False):
        source = (ROOT / "install/webui.sh").read_text()
        block = source[source.index("# ---------- admin credentials"):source.index("# ---------- service ----------")]
        self.env["SECRET_FAIL"] = "1" if fail_secret else "0"
        prelude = '''umask 077
python3() {
    if [[ "$2" == *generate_password_hash* ]]; then cat >/dev/null; echo fixture-hash;
    elif [[ "${SECRET_FAIL:-0}" == 1 ]]; then return 1;
    else echo fixture-secret; fi
}
'''
        return self.helper(prelude + self.scoped(block), data)

    def test_unattended_password_is_private_and_not_logged(self):
        result = self.credentials()
        self.assertEqual(result.returncode, 0, result.stderr)
        password = self.system / "root/accounts/webui-admin-password.txt"
        self.assertEqual(len(password.read_text().strip()), 16)
        self.assertNotIn(password.read_text().strip(), result.stdout + result.stderr)
        self.assertEqual(password.stat().st_mode & 0o777, 0o600)
        self.assertEqual((self.system / "etc/vpn/webui.conf").stat().st_mode & 0o777, 0o600)

    def test_invalid_username_is_reprompted(self):
        result = self.credentials("bad user\noperator\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("WEBUI_USER=operator", (self.system / "etc/vpn/webui.conf").read_text())

    def test_existing_credentials_are_retained(self):
        config = self.system / "etc/vpn/webui.conf"
        config.write_text("WEBUI_USER=existing\nWEBUI_PASS_HASH=existing-hash\n")
        before = config.read_bytes()
        result = self.credentials()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(config.read_bytes(), before)

    def test_secret_generation_failure_is_not_reported_as_success(self):
        result = self.credentials(fail_secret=True)
        self.assertNotEqual(result.returncode, 0)

    def test_incomplete_saved_credentials_fail_without_replacement(self):
        config = self.system / "etc/vpn/webui.conf"
        config.write_text("WEBUI_USER=existing\n")
        before = config.read_bytes()
        result = self.credentials()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(config.read_bytes(), before)


class WebUIDomainTests(unittest.TestCase):
    def setUp(self):
        tree = ast.parse((ROOT / "webui/app.py").read_text())
        node = next(node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name == "edit_domain")
        node.decorator_list = []
        self.tool = Mock(return_value=(True, True, ""))
        self.flash = Mock()
        self.request = Mock()
        self.request.form = {"domain": "VPN.EXAMPLE.COM."}
        env = dict(request=self.request, re=re, flash=self.flash, run_cli_tool=self.tool,
                   redirect=lambda x: x, url_for=lambda x: x)
        exec(compile(ast.Module(body=[node], type_ignores=[]), "webui/app.py", "exec"), env)
        self.change = env["edit_domain"]

    def test_domain_uses_shared_transaction_with_noninteractive_flag(self):
        self.change()
        self.tool.assert_called_once_with("domain.sh", ["vpn.example.com", "--no-menu"], timeout=600)
        self.assertEqual(self.flash.call_args.args[1], "success")

    def test_missing_or_failed_tool_is_reported_as_failure(self):
        for value in ((False, False, ""), (True, False, "rollback incomplete")):
            with self.subTest(value=value):
                self.tool.return_value = value
                self.change()
                self.assertEqual(self.flash.call_args.args[1], "error")

    def test_invalid_hostname_never_invokes_tool(self):
        self.request.form = {"domain": "a" * 64 + ".example.com"}
        self.change()
        self.tool.assert_not_called()


class BotDomainTests(unittest.TestCase):
    def setUp(self):
        tree = ast.parse((ROOT / "webui/telegram_bot.py").read_text())
        node = next(node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name == "handle_create_step")
        self.tool = Mock(return_value=(True, True, ""))
        self.error = Mock()
        self.message = Mock()
        self.states = {"123": {"step": "domain", "data": {}}}
        env = dict(STATES=self.states, re=re, run_cli_tool=self.tool, show_error=self.error,
                   edit_message=self.message, keyboard=lambda x: x, esc=lambda x: x, BACK_KEYBOARD=[])
        exec(compile(ast.Module(body=[node], type_ignores=[]), "webui/telegram_bot.py", "exec"), env)
        self.change = env["handle_create_step"]

    def test_bot_domain_uses_same_transaction(self):
        self.assertTrue(self.change("123", 4, "VPN.EXAMPLE.COM."))
        self.tool.assert_called_once_with("domain.sh", ["vpn.example.com", "--no-menu"], timeout=600)
        self.error.assert_not_called()
        self.assertNotIn("123", self.states)

    def test_failed_or_missing_domain_tool_reports_failure(self):
        for value in ((False, False, ""), (True, False, "rollback incomplete")):
            with self.subTest(value=value):
                self.states["123"] = {"step": "domain", "data": {}}
                self.tool.return_value = value
                self.assertTrue(self.change("123", 4, "vpn.example.com"))
                self.error.assert_called()
                self.message.assert_not_called()

    def test_bot_invalid_hostname_keeps_prompt_without_mutation(self):
        self.assertTrue(self.change("123", 4, "a" * 64 + ".example.com"))
        self.tool.assert_not_called()
        self.assertIn("123", self.states)
