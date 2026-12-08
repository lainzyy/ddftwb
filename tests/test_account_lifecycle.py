# 2026//ddftwb
"""Account lifecycle failure paths that used to report false success."""
import json
import subprocess
import unittest
from pathlib import Path

from test_install_lifecycle import LifecycleSandbox, ROOT

# The real theme does a lot of terminal painting; the account scripts only
# need the helpers below plus get_public_ip.
THEME = (
    "theme_banner() { :; }; theme_section() { :; }; theme_end() { :; }\n"
    "theme_item() { :; }; theme_footer() { :; }\n"
    'theme_ok() { echo "OK $*"; }; theme_err() { echo "ERR $*"; }\n'
    "get_public_ip() { echo 203.0.113.10; }\n"
)

STUB = (
    '#!/bin/bash\n'
    '# 2026//ddftwb\n'
    'printf "%s %s\\n" "$0" "$*" >> "$MENU_CALLS"\n'
)

WG = '''#!/bin/bash
# 2026//ddftwb
printf 'wg %s\\n' "$*" >> "$MENU_CALLS"
case "$1" in
genkey | genpsk) echo "PRIVATE$RANDOM$RANDOM" ;;
pubkey) cat >/dev/null 2>&1; echo "PUBLIC$RANDOM$RANDOM" ;;
show)
    if [ "$2" = "wg0" ] && [ "$3" = "public-key" ]; then echo "SRVPUBKEY"; fi
    exit 0
    ;;
esac
exit 0
'''

WG_QUICK = (
    '#!/bin/bash\n'
    '# 2026//ddftwb\n'
    'printf "wg-quick %s\\n" "$*" >> "$MENU_CALLS"\n'
    'exit 0\n'
)

SYSTEMCTL_FAIL = '''#!/bin/bash
# 2026//ddftwb
printf 'systemctl %s\\n' "$*" >> "$MENU_CALLS"
case "$1" in
restart) exit 1 ;;
is-active) exit 3 ;;
esac
exit 0
'''

EXISTING_PEER = (
    "[Interface]\nAddress = 10.66.66.1/24\nListenPort = 51820\nPrivateKey = SERVERKEY\n\n"
    "# existing\n[Peer]\nPublicKey = EXISTINGPUB\nAllowedIPs = 10.66.66.2/32\n"
)


class AccountLifecycleTests(LifecycleSandbox):
    def setUp(self):
        super().setUp()
        self.calls = self.work / "calls"
        self.calls.write_text("")
        self.env["MENU_CALLS"] = str(self.calls)
        for name in ("clear", "menu", "m-zivpn", "m-ssh", "m-wg", "qrencode",
                     "chpasswd", "chage", "usermod"):
            self.tool(name, STUB)
        installed = self.system / "etc/autoscriptvpn"
        installed.mkdir(parents=True, exist_ok=True)
        (installed / "theme.sh").write_text(THEME)
        (installed / "lib.sh").write_text(self.copy("lib.sh").read_text())

    def stage(self, relative, sub):
        """Copy a real script with its absolute paths redirected into the sandbox."""
        folder = self.system / "etc/autoscriptvpn" / sub
        folder.mkdir(parents=True, exist_ok=True)
        text = self.scoped((ROOT / relative).read_text())
        text = text.replace("[[ $EUID -eq 0 ]]", "true")
        script = folder / Path(relative).name
        script.write_text(text)
        return script

    def run_script(self, script, data, cwd=None):
        return subprocess.run(["bash", str(script)], input=data,
                              cwd=cwd or self.work, env=self.env, text=True,
                              capture_output=True, timeout=10)

    def write_record(self, username, protocol):
        users = self.system / "etc/vpn/users"
        users.mkdir(parents=True, exist_ok=True)
        (users / (username + ".json")).write_text(json.dumps({
            "username": username, "protocol": protocol, "uuid": "",
            "expiry": "2030-01-01", "data_limit_gb": 0, "conn_limit": 0,
            "created": "2026-01-01"}))

    # ---------- ZiVPN ----------

    def zivpn_tree(self, lines=""):
        zivpn = self.system / "etc/zivpn"
        zivpn.mkdir(parents=True, exist_ok=True)
        (zivpn / "config.json").write_text("{}\n")
        (zivpn / "users.db").write_text(lines)
        return zivpn

    def fail_rebuild(self, script):
        (script.parent / "rebuild-config.sh").write_text(
            "#!/bin/bash\n# 2026//ddftwb\nexit 1\n")

    def test_zivpn_add_rolls_back_when_the_rebuild_fails(self):
        zivpn = self.zivpn_tree()
        script = self.stage("udp/add-zivpn.sh", "udp")
        self.fail_rebuild(script)

        result = self.run_script(script, "alice\n7\n")

        output = result.stdout + result.stderr
        self.assertNotEqual(result.returncode, 0, output)
        self.assertIn("rebuild", output.lower())
        self.assertNotIn("ZIVPN ACCOUNT", result.stdout)
        self.assertEqual((zivpn / "users.db").read_text(), "", output)
        self.assertFalse((self.system / "etc/vpn/users/alice.json").exists(), output)

    def test_zivpn_renew_stops_and_says_so_when_the_rebuild_fails(self):
        zivpn = self.zivpn_tree("alice 2030-01-01\n")
        self.write_record("alice", "zivpn")
        script = self.stage("udp/renew-zivpn.sh", "udp")
        self.fail_rebuild(script)

        result = self.run_script(script, "1\n1\n")

        output = result.stdout + result.stderr
        self.assertNotEqual(result.returncode, 0, output)
        self.assertIn("rebuild", output.lower())
        self.assertNotIn("Renewed:", result.stdout)
        self.assertIn("2030-01-08", (zivpn / "users.db").read_text())

    def test_zivpn_trial_rolls_back_when_the_rebuild_fails(self):
        zivpn = self.zivpn_tree()
        script = self.stage("udp/trial-zivpn.sh", "udp")
        self.fail_rebuild(script)

        result = self.run_script(script, "")

        output = result.stdout + result.stderr
        self.assertNotEqual(result.returncode, 0, output)
        self.assertIn("rebuild", output.lower())
        self.assertEqual((zivpn / "users.db").read_text(), "", output)
        self.assertEqual(list((self.system / "etc/vpn/users").glob("*.json")), [])

    # ---------- SSH edit ----------

    def test_ssh_edit_eof_never_generates_or_applies_a_password(self):
        self.write_record("bob", "ssh")
        script = self.stage("ssh/editssh.sh", "ssh")

        # Select the user, pick "change password", then run out of input
        # at the password prompt.
        result = self.run_script(script, "1\n1\n")

        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, output)
        self.assertNotIn("Invalid choice", result.stdout)
        self.assertNotIn("chpasswd", self.calls.read_text(), output)

    def test_ssh_edit_eof_exits_instead_of_spinning_in_the_menu(self):
        self.write_record("bob", "ssh")
        script = self.stage("ssh/editssh.sh", "ssh")

        # User selected, then run out of input at the menu prompt.
        result = self.run_script(script, "1\n")

        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("Invalid choice", result.stdout)

    # ---------- WireGuard ----------

    def wireguard_tree(self):
        wgdir = self.system / "etc/wireguard"
        wgdir.mkdir(parents=True, exist_ok=True)
        conf = wgdir / "wg0.conf"
        conf.write_text(EXISTING_PEER)
        self.tool("wg", WG)
        self.tool("wg-quick", WG_QUICK)
        return wgdir, conf

    def test_wireguard_restart_failure_removes_the_appended_peer(self):
        wgdir, conf = self.wireguard_tree()
        self.tool("systemctl", SYSTEMCTL_FAIL)
        script = self.stage("wg/wg-add.sh", "wg")

        result = self.run_script(script, "newuser\n")

        output = result.stdout + result.stderr
        self.assertNotEqual(result.returncode, 0, output)
        self.assertIn("removing the appended peer", output)
        text = conf.read_text()
        self.assertNotIn("# newuser", text, text)
        self.assertIn("# existing", text, text)
        self.assertFalse((wgdir / "clients/newuser.conf").exists())

    def test_wireguard_client_write_failure_adds_no_peer(self):
        wgdir, conf = self.wireguard_tree()
        clients = wgdir / "clients"
        clients.mkdir()
        clients.chmod(0o555)
        self.addCleanup(clients.chmod, 0o755)
        self.tool("systemctl", SYSTEMCTL_FAIL)
        script = self.stage("wg/wg-add.sh", "wg")

        result = self.run_script(script, "newuser\n")

        output = result.stdout + result.stderr
        self.assertNotEqual(result.returncode, 0, output)
        self.assertIn("no peer was added", output)
        text = conf.read_text()
        self.assertNotIn("# newuser", text, text)
        self.assertIn("# existing", text, text)


if __name__ == "__main__":
    unittest.main()
