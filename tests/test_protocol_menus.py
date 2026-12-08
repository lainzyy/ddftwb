# 2026//ddftwb
"""Exercise real menu branches with private files and fake services."""
import base64
import json
import subprocess
import unittest

from test_install_lifecycle import LifecycleSandbox, ROOT

MENUS = {
    "anytls/m-anytls": ("sing-box", 6, 7),
    "dnsboost/m-dnsboost": ("slowdns slowdns2 dns-router", 2, 4),
    "dnstt/m-dnstt": ("slowdns-xray dns-router", 2, 4),
    "hysteria/m-hysteria": ("hysteria-server", 6, 7),
    "hysteria1/m-hysteria1": ("hysteria1-server", 6, 7),
    "juicity/m-juicity": ("juicity-server", 6, 7),
    "mieru/m-mieru": ("mita", 6, 7),
    "reality/m-reality": ("xray", 6, 7),
    "slipstream/m-slipstream": ("slipstream dns-router", 2, 4),
    "ssh/m-ssh": ("ssh dropbear dropbear-ws stunnel-ws udp-custom udpgw", 9, 8),
    "tuic/m-tuic": ("sing-box", 6, 7),
    "udp/m-zivpn": ("zivpn", 7, 8),
    "wg/m-wg": ("wg-quick@wg0", 5, None),
    "xray/menu-proto.sh": (None, None, None),
}


class ProtocolMenuTests(LifecycleSandbox):
    def setUp(self):
        super().setUp()
        self.calls = self.work / "calls"
        self.env.update(MENU_CALLS=str(self.calls), MENU_RESTART_RC="0", MENU_ACTIVE_RC="0")
        installed = self.system / "etc/autoscriptvpn"
        installed.mkdir(parents=True)
        (installed / "theme.sh").write_text(
            'theme_banner() { :; }; theme_section() { :; }; theme_end() { :; };\n'
            'theme_item() { :; }; theme_footer() { :; };\n'
            'theme_ok() { echo "$*"; }; theme_err() { echo "$*"; };\n')
        (installed / "lib.sh").write_text(self.copy("lib.sh").read_text())
        for name in ("clear", "menu", "m-ssh", "m-wg", "m-zivpn", "journalctl", "wg", "mita"):
            self.tool(name, '#!/bin/bash\n# 2026//ddftwb\nprintf "%s %s\\n" "${0##*/}" "$*" >> "$MENU_CALLS"\n')
        self.tool("systemctl", '''#!/bin/bash
# 2026//ddftwb
printf 'systemctl %s\\n' "$*" >> "$MENU_CALLS"
case "$1" in
restart) exit "$MENU_RESTART_RC" ;;
is-active)
    [[ "$*" == *--quiet* ]] || { if [[ "$MENU_ACTIVE_RC" == 0 ]]; then echo active; else echo inactive; fi; }
    exit "$MENU_ACTIVE_RC" ;;
esac
''')
        for relative in MENUS:
            self.copy(relative)

    def menu(self, relative, data, *args):
        return subprocess.run(["bash", str(self.project / relative), *args], input=data,
                              cwd=self.project, env=self.env, text=True,
                              capture_output=True, timeout=10)

    def test_every_submenu_exits_on_closed_stdin(self):
        for relative in MENUS:
            with self.subTest(menu=relative):
                result = self.menu(relative, "")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertNotIn("Invalid option", result.stdout)

    def test_failed_restart_never_reports_success_even_if_unit_stays_active(self):
        self.env["MENU_RESTART_RC"] = "1"
        for relative, (_, option, _) in MENUS.items():
            if option is None:
                continue
            with self.subTest(menu=relative):
                result = self.menu(relative, f"{option}\nx\n")
                self.assertNotIn("restarted.", result.stdout)
                self.assertRegex(result.stdout.lower(), "fail|not active")
                self.assertNotIn("Permission denied", result.stderr)

    def test_restart_checks_all_units_and_reports_success(self):
        for relative, (units, option, _) in MENUS.items():
            if option is None:
                continue
            with self.subTest(menu=relative):
                self.calls.write_text("")
                result = self.menu(relative, f"{option}\nx\n")
                self.assertEqual(result.returncode, 0, result.stderr)
                calls = self.calls.read_text()
                self.assertIn(f"systemctl restart {units}", calls)
                for unit in units.split():
                    self.assertIn(f"is-active --quiet {unit}\n", calls)
                self.assertIn("restarted.", result.stdout)

    def test_inactive_service_after_restart_reports_failure(self):
        self.env["MENU_ACTIVE_RC"] = "3"
        for relative, (_, option, _) in MENUS.items():
            if option is None:
                continue
            with self.subTest(menu=relative):
                result = self.menu(relative, f"{option}\nx\n")
                self.assertNotIn("restarted.", result.stdout)
                self.assertRegex(result.stdout.lower(), "fail|not active")

    def test_logs_and_back_work_without_executable_script_bits(self):
        for relative, (_, _, option) in MENUS.items():
            with self.subTest(menu=relative):
                data = f"{option}\n\nx\n" if option else "x\n"
                result = self.menu(relative, data)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertNotIn("Permission denied", result.stderr)
                self.assertNotIn("command not found", result.stderr)

    def test_every_account_option_dispatches_to_existing_script(self):
        mappings = {
            "ssh/m-ssh": {1: "addssh.sh", 2: "trialssh.sh", 3: "renewssh.sh",
                          4: "delssh.sh", 5: "checkssh.sh", 6: "listssh.sh",
                          7: "del-expired.sh", 10: "editssh.sh"},
            "wg/m-wg": {1: "wg-add.sh", 2: "wg-del.sh", 3: "wg-show.sh"},
            "udp/m-zivpn": {1: "add-zivpn.sh", 2: "trial-zivpn.sh", 3: "renew-zivpn.sh",
                            4: "del-zivpn.sh", 5: "check-zivpn.sh", 6: "monitor-zivpn.sh"},
        }
        for proto in ("anytls", "hysteria", "hysteria1", "juicity", "mieru", "reality", "tuic"):
            mappings[f"{proto}/m-{proto}"] = {i: f"{action}-{proto}.sh" for i, action in
                                             enumerate(("add", "trial", "renew", "del", "list"), 1)}
        for relative, options in mappings.items():
            for option, child in options.items():
                with self.subTest(menu=relative, option=option):
                    self.assertTrue((ROOT / relative.split("/")[0] / child).is_file())
                    target = self.project / relative.split("/")[0] / child
                    target.write_text('#!/bin/bash\n# 2026//ddftwb\necho DISPATCH-' + child + '\n')
                    result = self.menu(relative, f"{option}\n")
                    self.assertIn("DISPATCH-" + child, result.stdout)

    def test_slowdns_xray_exports_links_for_an_existing_account(self):
        """The SlowDNS-Xray menu is a transport front: it must export
        client links for an account that already exists, never create
        a new credential of its own."""
        cfg = self.system / "etc/xray/config.json"
        cfg.parent.mkdir(parents=True, exist_ok=True)
        uuid = "11111111-1111-1111-1111-111111111111"
        cfg.write_text(json.dumps({"inbounds": [
            {"tag": "vmess-ws-tls", "settings": {"clients": [{"email": "alice", "id": uuid}]}},
            {"tag": "vless-ws-tls", "settings": {"clients": []}},
            {"tag": "trojan-ws-tls", "settings": {"clients": []}},
            {"tag": "ssws-ws-tls", "settings": {"clients": []}},
            {"tag": "dnstt-entry", "settings": {"clients": []}},
            {"tag": "dnstt-vmess", "settings": {"clients": []}},
        ]}))
        vpn = self.system / "etc/vpn"
        vpn.mkdir(parents=True, exist_ok=True)
        (vpn / "slowdns-xray.conf").write_text('NS_DOMAIN="dnstt.example.com"\n')
        (vpn / "dnstt-xray.pub").write_text("PUBKEYVALUE\n")
        # option 1, empty username (accepts the default account),
        # the pause keypress, then x = back.
        result = self.menu("dnstt/m-dnstt", "1\n\n\nx\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(
            "dnstt-client -privkey PUBKEYVALUE dnstt.example.com 127.0.0.1:10000",
            result.stdout)
        self.assertIn("vless://%s@127.0.0.1:10000" % uuid, result.stdout)
        links = [ln for ln in result.stdout.splitlines() if ln.startswith("vmess://")]
        self.assertEqual(len(links), 2, result.stdout)
        ws = json.loads(base64.b64decode(links[0][len("vmess://"):]))
        tcp = json.loads(base64.b64decode(links[1][len("vmess://"):]))
        for payload in (ws, tcp):
            self.assertEqual(payload["add"], "127.0.0.1")
            self.assertEqual(payload["port"], "10000")
            self.assertEqual(payload["id"], uuid)
            self.assertEqual(payload["tls"], "none")
        self.assertEqual((ws["net"], ws["path"]), ("ws", "/vmess"))
        self.assertEqual(tcp["net"], "tcp")
        self.assertNotIn("Permission denied", result.stderr)
        self.assertNotIn("command not found", result.stderr)

    def test_slowdns_xray_reports_missing_install_instead_of_links(self):
        result = self.menu("dnstt/m-dnstt", "1\n\nx\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("not installed yet", result.stdout)
        self.assertNotIn("vmess://", result.stdout)

    def test_xray_all_protocol_options_dispatch(self):
        for proto in ("vmess", "vless", "trojan", "ssws"):
            for option, child, args in ((1, f"add-{proto}.sh", ""), (2, f"del-{proto}.sh", ""),
                (3, f"check-{proto}.sh", ""), (4, f"renew-{proto}.sh", ""),
                (5, "edit-uuid.sh", proto), (6, f"trial-{proto}.sh", ""), (7, "list-proto.sh", proto)):
                with self.subTest(proto=proto, option=option):
                    self.assertTrue((ROOT / "xray" / child).is_file())
                    (self.project / "xray" / child).write_text(
                        '#!/bin/bash\n# 2026//ddftwb\nprintf "DISPATCH %s\\n" "$*"\n')
                    result = self.menu("xray/menu-proto.sh", f"{option}\n", proto)
                    self.assertIn(f"DISPATCH {args}\n", result.stdout)


if __name__ == "__main__":
    unittest.main()
