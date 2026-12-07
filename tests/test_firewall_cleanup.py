# 2026//ddftwb
"""Uninstall must retain NAT that cannot be attributed to AutoVPN."""
import importlib.util
from pathlib import Path
import shlex
import unittest

spec = importlib.util.spec_from_file_location("firewall_cleanup", Path(__file__).resolve().parents[1] / "tools/firewall-cleanup.py")
cleanup = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cleanup)


class FirewallCleanupTests(unittest.TestCase):
    def test_preserves_unscoped_and_unrelated_masquerade(self):
        for rule in ("-A POSTROUTING -o ens5 -j MASQUERADE",
                     "-A POSTROUTING -s 172.17.0.0/16 -o ens5 -j MASQUERADE",
                     "-A POSTROUTING -s 10.8.1.0/24 -o ens5 -j MASQUERADE"):
            with self.subTest(rule=rule):
                self.assertFalse(cleanup.managed_rule("nat", shlex.split(rule)))

    def test_removes_exact_pools_on_any_interface(self):
        for pool in cleanup.POOLS:
            self.assertTrue(cleanup.managed_rule("nat", shlex.split("-A POSTROUTING -s " + pool + " -o enp0s99 -j MASQUERADE")))

    def test_preserves_other_udp_custom_destinations_and_scoped_allows(self):
        self.assertFalse(cleanup.managed_rule("nat", shlex.split("-A PREROUTING -p udp --dport 1:65535 -j DNAT --to-destination 192.0.2.1:36712")))
        self.assertFalse(cleanup.managed_rule("nat", shlex.split("-A PREROUTING -s 192.0.2.1/32 -p udp --dport 443 -j ACCEPT")))
        self.assertTrue(cleanup.managed_rule("nat", shlex.split("-A PREROUTING -p udp --dport 1:65535 -j DNAT --to-destination 127.0.0.1:36712")))

    def test_removes_ikev2_mss_on_nonstandard_interface(self):
        self.assertTrue(cleanup.managed_rule("mangle", shlex.split("-A FORWARD -s 10.10.10.0/24 -o enp0s99 -m policy --pol ipsec --dir in -j TCPMSS --set-mss 1360")))


if __name__ == "__main__":
    unittest.main()
