# 2026//ddftwb
"""Gateway regressions. Services and firewall calls are confined to fixtures."""
import importlib.util
import os
from pathlib import Path
import ssl
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


def module():
    spec = importlib.util.spec_from_file_location("gateway", ROOT / "tools/gateway.py")
    loaded = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(loaded)
    return loaded


class GatewayTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.gate = module()
        cls.certs = tempfile.TemporaryDirectory(prefix="gateway-certificate-")
        cls.addClassCleanup(cls.certs.cleanup)
        cls.cert = Path(cls.certs.name) / "cert.crt"
        cls.key = Path(cls.certs.name) / "private.key"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
                        "-nodes", "-days", "2", "-subj", "/CN=gate.invalid", "-addext",
                        "subjectAltName=DNS:gate.invalid,DNS:anytls.gate.invalid",
                        "-keyout", str(cls.key), "-out", str(cls.cert)], check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="gateway-state-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        for path in ("etc/haproxy", "etc/nginx/conf.d", "etc/xray", "etc/vpn", "run/lock"):
            (self.root / path).mkdir(parents=True)
        (self.root / "etc/xray/domain").write_text("gate.invalid\n")
        (self.root / "etc/xray/cert.crt").write_bytes(self.cert.read_bytes())
        (self.root / "etc/xray/private.key").write_bytes(self.key.read_bytes())
        self.site = self.root / "etc/nginx/conf.d/xray.conf"
        self.site.write_text((ROOT / "config/xray.conf").read_text().replace("__DOMAIN__", "gate.invalid"))
        self.config = self.root / "etc/haproxy/haproxy.cfg"
        self.config.write_text("# 2026//ddftwb\n# previous working gateway\n")
        self.active = {"nginx": True, "haproxy": False}
        self.enabled = {"nginx": True, "haproxy": False}
        self.failures = {}
        self.calls = []
        self.manager = self.gate.Gateway(self.root, self.runner, wait=lambda _: None)

    def runner(self, args, **kwargs):
        self.calls.append(args)
        if args[0] == "openssl":
            return subprocess.run(args, **kwargs)
        key = tuple(args[:2])
        if self.failures.get(key, 0):
            self.failures[key] -= 1
            return subprocess.CompletedProcess(args, 1, "", "injected failure")
        rc = 0
        out = ""
        if args[0] == "systemctl":
            action, service = args[1], args[-1]
            if action == "is-active": rc = int(not self.active.get(service, False))
            elif action == "is-enabled": rc = int(not self.enabled.get(service, False))
            elif action in ("start", "restart", "reload"): self.active[service] = True
            elif action == "stop": self.active[service] = False
            elif action == "enable": self.enabled[service] = True
            elif action == "disable": self.enabled[service] = False
        elif args[0] == "ss":
            if self.active.get("nginx"):
                if "127.0.0.1:10080" in self.site.read_text():
                    out += "LISTEN 0 128 127.0.0.1:10080 0.0.0.0:*\nLISTEN 0 128 127.0.0.1:10443 0.0.0.0:*\n"
                else:
                    out += "LISTEN 0 128 0.0.0.0:80 0.0.0.0:*\nLISTEN 0 128 0.0.0.0:443 0.0.0.0:*\n"
            if self.active.get("haproxy"):
                out += "LISTEN 0 128 0.0.0.0:80 0.0.0.0:*\nLISTEN 0 128 0.0.0.0:443 0.0.0.0:*\nLISTEN 0 128 127.0.0.1:10445 0.0.0.0:*\n"
        elif args[0] not in ("haproxy", "nginx"):
            self.fail("Unexpected external command: " + str(args))
        return subprocess.CompletedProcess(args, rc, out, "")

    def snapshot(self):
        return {str(p.relative_to(self.root)): p.read_bytes() for p in self.root.rglob("*")
                if p.is_file() and p.suffix != ".lock" and ".gateway-" not in str(p)}

    def test_rejected_regen_preserves_previous_live_configuration(self):
        before = self.snapshot()
        self.failures[("haproxy", "-c")] = 1
        with self.assertRaises(self.gate.GatewayError): self.manager.execute("regen")
        self.assertEqual(self.snapshot(), before)
        self.assertFalse(any(c[:2] in (["systemctl", "restart"], ["systemctl", "stop"]) for c in self.calls))

    def test_failed_nginx_validation_restores_all_files(self):
        before = self.snapshot()
        self.failures[("nginx", "-t")] = 1
        with self.assertRaises(self.gate.GatewayError): self.manager.execute("enable")
        self.assertEqual(self.snapshot(), before)
        self.assertTrue(self.active["nginx"])
        self.assertFalse(self.active["haproxy"])

    def test_failed_start_restores_public_nginx_and_service_enablement(self):
        before = self.snapshot()
        self.failures[("systemctl", "start")] = 1
        with self.assertRaises(self.gate.GatewayError): self.manager.execute("enable")
        self.assertEqual(self.snapshot(), before)
        self.assertTrue(self.active["nginx"])
        self.assertFalse(self.active["haproxy"])
        self.assertFalse(self.enabled["haproxy"])

    def test_failed_reload_restores_working_enabled_gateway(self):
        self.manager.execute("enable")
        before = self.snapshot()
        self.failures[("systemctl", "reload")] = 1
        with self.assertRaises(self.gate.GatewayError): self.manager.execute("regen")
        self.assertEqual(self.snapshot(), before)
        self.assertTrue(self.active["haproxy"])
        self.assertTrue(self.enabled["haproxy"])

    def test_enable_disable_is_idempotent_and_preserves_proxy_trust_boundaries(self):
        self.manager.execute("enable")
        gated = self.site.read_text()
        self.assertIn("listen 127.0.0.1:10080 proxy_protocol;", gated)
        self.assertIn("listen 127.0.0.1:10443 ssl proxy_protocol;", gated)
        self.assertIn("real_ip_header proxy_protocol;", gated)
        self.assertNotIn("set_real_ip_from 0.0.0.0/0", gated)
        self.assertNotIn("$proxy_add_x_forwarded_for", gated)
        self.manager.execute("enable")
        self.assertEqual(self.site.read_text(), gated)
        self.manager.execute("disable")
        direct = self.site.read_text()
        self.assertIn("listen 80;", direct)
        self.assertNotIn("proxy_protocol", direct)
        self.assertNotIn("real_ip_header", direct)
        self.manager.execute("disable")
        self.assertEqual(self.site.read_text(), direct)

    def test_config_regeneration_preserves_stopped_services_and_topology(self):
        for gated in (False, True):
            with self.subTest(gated=gated):
                self.site.write_text(self.manager.nginx_site(self.site.read_text(), gated))
                self.active.update(nginx=False, haproxy=False)
                self.enabled.update(nginx=True, haproxy=True)
                self.calls.clear()
                self.manager.execute("regen-config")
                self.assertEqual("127.0.0.1:10080" in self.site.read_text(), gated)
                self.assertFalse(self.active["nginx"])
                self.assertFalse(self.active["haproxy"])
                self.assertFalse(any(c[0] == "systemctl" and c[1] in
                                     ("start", "restart", "reload", "enable", "disable", "stop")
                                     for c in self.calls))

    def test_tls_mux_uses_plaintext_detection_not_missing_alpn_as_ssh(self):
        text = self.manager.render_haproxy(self.cert)
        self.assertNotIn("!{ req.ssl_alpn -m found }", text)
        self.assertIn("127.0.0.1:10445", text)
        self.assertIn("accept-proxy", text)
        self.assertIn("req.proto_http", text)
        self.assertIn("SSH-", text)
        self.assertIn("send-proxy-v2", text)
        self.assertIn("timeout client 1h", text)
        self.assertIn("verify required", text)

    def test_anytls_sni_is_distinct_and_not_injectable(self):
        settings = self.root / "etc/vpn/anytls.conf"
        for value in ("gate.invalid", 'bad.invalid\" }\nbackend injected', "invalid host"):
            settings.write_text("ANYTLS_DOMAIN=" + value + "\n")
            before = self.snapshot()
            with self.assertRaises(self.gate.GatewayError): self.manager.execute("regen")
            self.assertEqual(before, self.snapshot())
        settings.write_text('ANYTLS_DOMAIN="anytls.gate.invalid"\n')
        text = self.manager.render_haproxy(self.cert)
        self.assertIn('req.ssl_sni -i anytls.gate.invalid', text)
        self.assertIn("127.0.0.1:14443", text)

    def test_domain_set_preserves_existing_sans_and_anytls_on_renewal(self):
        (self.root / "etc/vpn/anytls.conf").write_text("ANYTLS_DOMAIN=anytls.gate.invalid\n")
        self.assertEqual(self.manager.domains(), ["gate.invalid", "anytls.gate.invalid"])

    def test_failed_certificate_reload_restores_certificates_and_services(self):
        incoming = self.root / "etc/vpn/tls"
        incoming.mkdir()
        (incoming / "cert.crt").write_bytes(self.cert.read_bytes())
        (incoming / "private.key").write_bytes(self.key.read_bytes())
        self.manager.execute("enable")
        self.active["stunnel4"] = True
        before = self.snapshot()
        self.failures[("systemctl", "restart")] = 1
        with self.assertRaises(self.gate.GatewayError): self.manager.execute("deploy-certificate")
        self.assertEqual(self.snapshot(), before)
        self.assertTrue(self.active["haproxy"])
        self.assertTrue(self.active["stunnel4"])

    def test_mismatched_or_missing_domain_certificate_fails_before_apply(self):
        incoming = self.root / "etc/vpn/tls"
        incoming.mkdir()
        (incoming / "cert.crt").write_bytes(self.cert.read_bytes())
        (incoming / "private.key").write_text("invalid key")
        before = self.snapshot()
        with self.assertRaises((self.gate.GatewayError, ssl.SSLError)):
            self.manager.execute("deploy-certificate")
        self.assertEqual(self.snapshot(), before)
        self.assertFalse(any(c[:2] == ["systemctl", "restart"] for c in self.calls))


    def test_failed_disable_restores_enabled_gateway_instead_of_public_nginx(self):
        self.manager.execute("enable")
        before = self.snapshot()
        self.failures[("systemctl", "restart")] = 1
        with self.assertRaises(self.gate.GatewayError):
            self.manager.execute("disable")
        self.assertEqual(self.snapshot(), before)
        self.assertTrue(self.active["haproxy"])
        self.assertTrue(self.enabled["haproxy"])
        self.assertTrue(self.active["nginx"])

    def test_stock_site_is_restored_on_disable(self):
        default = self.root / "etc/nginx/conf.d/default.conf"
        default.write_text("# 2026//ddftwb\n# original stock site\n")
        self.manager.execute("enable")
        self.assertFalse(default.exists())
        self.manager.execute("disable")
        self.assertEqual(default.read_text(), "# 2026//ddftwb\n# original stock site\n")
        self.assertFalse(default.with_suffix(".conf.disabled").exists())

    def test_certificate_hostname_mismatch_fails_before_file_or_service_changes(self):
        incoming = self.root / "etc/vpn/tls"
        incoming.mkdir()
        (incoming / "cert.crt").write_bytes(self.cert.read_bytes())
        (incoming / "private.key").write_bytes(self.key.read_bytes())
        (self.root / "etc/xray/domain").write_text("not-covered.invalid\n")
        before = self.snapshot()
        with self.assertRaises(self.gate.GatewayError):
            self.manager.execute("deploy-certificate")
        self.assertEqual(self.snapshot(), before)
        self.assertFalse(any(c[:2] == ["systemctl", "restart"] for c in self.calls))

    def test_certificate_hook_upgrades_legacy_gate_and_does_not_start_inactive_consumers(self):
        self.active["haproxy"] = self.enabled["haproxy"] = True
        self.site.write_text(self.site.read_text().replace("listen 80;", "listen 127.0.0.1:10080;").replace("listen 443 ssl;", "listen 127.0.0.1:10443 ssl;"))
        incoming = self.root / "etc/vpn/tls"
        incoming.mkdir()
        (incoming / "cert.crt").write_bytes(self.cert.read_bytes())
        (incoming / "private.key").write_bytes(self.key.read_bytes())
        self.manager.execute("deploy-certificate")
        self.assertIn("send-proxy-v2", self.config.read_text())
        self.assertIn("127.0.0.1:10443 ssl proxy_protocol", self.site.read_text())
        self.assertIn("real_ip_header proxy_protocol", self.site.read_text())
        for service in ("stunnel4", "xray", "sing-box", "stunnel-ws", "ws-stunnel"):
            self.assertFalse(self.active.get(service, False))
            self.assertNotIn(["systemctl", "restart", service], self.calls)
        self.assertEqual((self.root / "etc/haproxy/vpn.pem").stat().st_mode & 0o777, 0o600)

    def test_ipv6_binds_are_explicit_and_can_be_disabled(self):
        proc = self.root / "proc/net"
        proc.mkdir(parents=True)
        (proc / "if_inet6").write_text("loopback IPv6 enabled\n")
        rendered = self.manager.render_haproxy(self.cert)
        self.assertIn("bind [::]:443 v6only", rendered)
        self.assertIn("bind [::]:80 v6only", rendered)
        sysctl = self.root / "proc/sys/net/ipv6/conf/all"
        sysctl.mkdir(parents=True)
        (sysctl / "disable_ipv6").write_text("1\n")
        self.assertNotIn("bind [::]", self.manager.render_haproxy(self.cert))

    def test_missing_haproxy_binary_never_promotes_an_unvalidated_config(self):
        before = self.snapshot()
        original = self.manager.runner
        def no_binary(args, **kwargs):
            if args[0] == "haproxy":
                raise FileNotFoundError("fixture: missing haproxy")
            return original(args, **kwargs)
        self.manager.runner = no_binary
        with self.assertRaises(self.gate.GatewayError):
            self.manager.execute("regen")
        self.assertEqual(self.snapshot(), before)

    def test_update_keeps_legacy_http2_listener_syntax(self):
        legacy = self.site.read_text().replace(" ssl;", " ssl http2;").replace("    http2 on;\n", "")
        gated = self.manager.nginx_site(legacy, True)
        self.assertIn("listen 127.0.0.1:10443 ssl http2 proxy_protocol;", gated)
        self.assertNotIn("http2 on", gated)
        self.assertIn("listen 443 ssl http2;", self.manager.nginx_site(gated, False))


    def test_reinstall_site_retains_proxy_protocol_and_rolls_back_rejected_candidate(self):
        self.manager.execute("enable")
        with tempfile.TemporaryDirectory() as directory:
            candidate = Path(directory) / "xray.conf"
            candidate.write_text((ROOT / "config/xray.conf").read_text().replace("__DOMAIN__", "gate.invalid"))
            self.manager.execute("install-site", candidate)
            self.assertIn("127.0.0.1:10443 ssl proxy_protocol", self.site.read_text())
            self.assertNotIn("listen 443 ssl;", self.site.read_text())
            self.assertNotIn(["systemctl", "stop", "haproxy"], self.calls)
            before = self.snapshot()
            candidate.write_text(candidate.read_text() + "\ninvalid nginx directive;\n")
            self.failures[("nginx", "-t")] = 1
            with self.assertRaises(self.gate.GatewayError):
                self.manager.execute("install-site", candidate)
            self.assertEqual(self.snapshot(), before)
            self.assertTrue(self.active["haproxy"])

    def test_reinstall_direct_site_keeps_haproxy_disabled(self):
        with tempfile.TemporaryDirectory() as directory:
            candidate = Path(directory) / "xray.conf"
            candidate.write_text(self.site.read_text())
            self.manager.execute("install-site", candidate)
            self.assertIn("listen 443 ssl;", self.site.read_text())
            self.assertNotIn("proxy_protocol", self.site.read_text())
            self.assertFalse(self.active["haproxy"])
            self.assertTrue(self.active["nginx"])


    def test_certificate_deployment_aborts_if_configured_haproxy_is_missing(self):
        incoming = self.root / "etc/vpn/tls"
        incoming.mkdir()
        (incoming / "cert.crt").write_bytes(self.cert.read_bytes())
        (incoming / "private.key").write_bytes(self.key.read_bytes())
        before = self.snapshot()
        original = self.manager.runner
        def missing(args, **kwargs):
            if args[0] == "haproxy":
                raise FileNotFoundError("fixture missing HAProxy")
            return original(args, **kwargs)
        self.manager.runner = missing
        with self.assertRaises(self.gate.GatewayError):
            self.manager.execute("deploy-certificate")
        self.assertEqual(self.snapshot(), before)


    def test_legacy_grpc_locations_gain_overwritten_client_identity(self):
        old = self.site.read_text().replace("        grpc_set_header X-Real-IP $remote_addr;\n", "").replace("        grpc_set_header X-Forwarded-For $remote_addr;\n", "")
        gated = self.manager.nginx_site(old, True)
        self.assertEqual(gated.count("grpc_set_header X-Real-IP $remote_addr;"), 4)
        self.assertEqual(gated.count("grpc_set_header X-Forwarded-For $remote_addr;"), 4)
        self.assertEqual(gated, self.manager.nginx_site(gated, True))


    def test_selfsigned_fallback_preserves_sans_and_updates_every_live_copy(self):
        (self.root / "etc/vpn/anytls.conf").write_text("ANYTLS_DOMAIN=anytls.gate.invalid\n")
        before = self.cert.read_bytes()
        self.manager.execute("selfsigned-certificate", "gate.invalid")
        live = self.root / "etc/xray/cert.crt"
        self.assertNotEqual(live.read_bytes(), before)
        self.assertEqual(live.read_bytes(), (self.root / "etc/ssl/certs/vpn.crt").read_bytes())
        self.assertTrue((self.root / "etc/vpn/cert-selfsigned").exists())
        self.manager.validate_certificate(live, self.root / "etc/xray/private.key", ["gate.invalid", "anytls.gate.invalid"])
        self.assertEqual((self.root / "etc/xray/private.key").stat().st_mode & 0o777, 0o600)
        self.assertFalse(self.active["haproxy"])
        self.assertTrue(self.active["nginx"])

    def test_failed_selfsigned_deployment_keeps_previous_keypair_and_marker(self):
        self.manager.execute("enable")
        before = self.snapshot()
        self.failures[("systemctl", "reload")] = 1
        with self.assertRaises(self.gate.GatewayError):
            self.manager.execute("selfsigned-certificate", "gate.invalid")
        self.assertEqual(self.snapshot(), before)
        self.assertTrue(self.active["nginx"])
        self.assertTrue(self.active["haproxy"])


if __name__ == "__main__":
    unittest.main()
