# 2026//ddftwb
"""Exercise real shell rule generation with an isolated iptables model."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
FAKE = r'''#!/usr/bin/env python3
# 2026//ddftwb
import json, os, sys
from pathlib import Path
state = Path(os.environ["NAT_FIXTURE"])
rules = json.loads(state.read_text())
args = sys.argv[1:]
assert args[:5] == ["-w", "5", "-t", "nat", args[4]]
action = args[4]
assert args[5] == "PREROUTING"
rule = args[7:] if action == "-I" else args[6:]
if action == "-C": sys.exit(0 if rule in rules else 1)
if action == "-D":
    if rule not in rules: sys.exit(1)
    rules.remove(rule)
elif action == "-I": rules.insert(int(args[6]) - 1, rule)
else: raise AssertionError(args)
state.write_text(json.dumps(rules))
'''


class UDPGateTests(unittest.TestCase):
    def test_reruns_and_udp_custom_restarts_preserve_direct_ports(self):
        with tempfile.TemporaryDirectory(prefix="udp-gate-test-") as directory:
            work = Path(directory)
            fake = work / "iptables"
            fake.write_text(FAKE)
            fake.chmod(0o700)
            state = work / "rules.json"
            custom = ["-p", "udp", "--dport", "1:65535", "-j", "DNAT", "--to-destination", "127.0.0.1:36712"]
            legacy = ["-p", "udp", "--dport", "6000:19999", "-j", "REDIRECT", "--to-ports", "5667"]
            state.write_text(json.dumps([legacy, legacy, custom]))
            env = dict(os.environ, NAT_FIXTURE=str(state), PATH=str(work) + os.pathsep + os.environ["PATH"])
            def apply():
                subprocess.run(["bash", "-c", 'source "$1"; apply_udp_rules 1 1', "test", str(ROOT / "tools/udp-gate.sh")],
                               cwd=ROOT, env=env, capture_output=True, check=True, timeout=20)
                return json.loads(state.read_text())
            def target(rules, port):
                for rule in rules:
                    match = rule[rule.index("--dport") + 1]
                    lo, _, hi = match.partition(":")
                    if not int(lo) <= port <= int(hi or lo):
                        continue
                    if "--dports" in rule and port in (8443, 9443, 16491, 16492, 16493):
                        continue
                    jump = rule[rule.index("-j") + 1]
                    return jump if jump == "ACCEPT" else rule[-1]
            rules = apply()
            for repeat in range(3):
                for port in (443, 500, 1194, 2005, 4500, 5300, 5667, 7300, 8443, 9443, 16491, 16492, 16493, 36712, 51820):
                    self.assertEqual(target(rules, port), "ACCEPT", port)
                self.assertEqual(target(rules, 53), "5300")
                self.assertEqual(target(rules, 9000), "5667")
                self.assertEqual(target(rules, 3000), "127.0.0.1:36712")
                self.assertNotIn(legacy, rules)
                self.assertEqual(rules, apply(), "Rerun must not add duplicate rules")
                # UDP Custom can prepend its DNAT when restarted. The unit's
                # ExecStartPost runs the exact same helper afterward.
                state.write_text(json.dumps([custom] + rules))
                rules = apply()

    def test_firewall_includes_direct_ws_wss_and_hysteria1(self):
        common = (ROOT / "install/common.sh").read_text()
        import re
        match = re.search(r'local tcp="([^"]+)" udp="([^"]+)"', common)
        self.assertTrue({"2082", "2096"}.issubset(match[1].split()))
        self.assertIn("2005", match[2].split())
        self.assertIn("ExecStartPost=/bin/bash /usr/local/sbin/autovpn-udp-gate --custom-start", (ROOT / "sshws/udp-custom.service").read_text())


if __name__ == "__main__":
    unittest.main()
