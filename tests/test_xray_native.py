# 2026//ddftwb
"""Optional real-Xray loopback checks using a caller-supplied binary.

XRAY_TEST_BINARY=/path/to/xray python3 -m unittest discover -s tests -v
The template's public ports and all paths are remapped into a sandbox.
"""
import copy
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import socket
import ssl
import subprocess
import tempfile
import threading
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
IDENT = "01234567-89ab-4cde-8fab-0123456789ab"
MARKER = b"autovpn-xray-loopback-ok"


class Handler(BaseHTTPRequestHandler):
    def handle(self):
        try:
            super().handle()
        except (BrokenPipeError, ConnectionResetError):
            pass  # REALITY may close its decoy connection after the handshake.

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Length", str(len(MARKER)))
        self.end_headers()
        self.wfile.write(MARKER)

    def log_message(self, *args):
        pass


@unittest.skipUnless(os.environ.get("XRAY_TEST_BINARY"), "Set XRAY_TEST_BINARY for native loopback tests")
class NativeXrayTests(unittest.TestCase):
    def test_template_transports_and_measured_counters(self):
        binary = os.environ["XRAY_TEST_BINARY"]
        with tempfile.TemporaryDirectory(prefix="xray-native-") as directory:
            work = Path(directory)
            used_ports = set()
            def free_port():
                while True:
                    with socket.socket() as sock:
                        sock.bind(("127.0.0.1", 0))
                        port = sock.getsockname()[1]
                    if port not in used_ports:
                        used_ports.add(port)
                        return port

            keys = subprocess.check_output([binary, "x25519"], text=True, timeout=10)
            fields = dict(line.split(":", 1) for line in keys.splitlines() if ":" in line)
            private = fields["PrivateKey"].strip()
            public = fields.get("Password (PublicKey)", fields.get("PublicKey", "")).strip()
            self.assertTrue(public)
            key, cert = work / "key.pem", work / "cert.pem"
            subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", str(key),
                            "-out", str(cert), "-days", "1", "-subj", "/CN=review.invalid"],
                           check=True, capture_output=True, timeout=15)
            target = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
            decoy = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
            tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            tls.minimum_version = ssl.TLSVersion.TLSv1_3
            tls.load_cert_chain(cert, key)
            tls.set_alpn_protocols(["h2", "http/1.1"])
            decoy.socket = tls.wrap_socket(decoy.socket, server_side=True)
            servers = (target, decoy)
            threads = []
            for server in servers:
                thread = threading.Thread(target=server.serve_forever, daemon=True)
                thread.start()
                threads.append(thread)
            processes = []
            handles = []
            def start(name, config):
                path = work / (name + ".json")
                path.write_text(json.dumps(config))
                checked = subprocess.run([binary, "-test", "-config", str(path)],
                                         capture_output=True, text=True, timeout=15)
                self.assertEqual(checked.returncode, 0, checked.stdout + checked.stderr)
                handle = (work / (name + ".log")).open("wb")
                handles.append(handle)
                process = subprocess.Popen([binary, "-config", str(path)], stdout=handle, stderr=subprocess.STDOUT)
                processes.append(process)
                return process

            def wait_port(port, process):
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    self.assertIsNone(process.poll(), "Xray exited before binding a listener")
                    try:
                        with socket.create_connection(("127.0.0.1", port), timeout=0.1):
                            return
                    except OSError:
                        time.sleep(0.025)
                self.fail("Xray did not bind its loopback listener")

            try:
                text = (ROOT / "config/xray.json").read_text()
                for old, new in {"__DOMAIN__": "review.invalid", "__MKCP_SEED__": "reviewseed",
                                 "__REALITY_PRIVATE_KEY__": private, "__REALITY_SHORT_ID__": "1234abcd",
                                 "__REALITY_DEST__": "127.0.0.1:" + str(decoy.server_port),
                                 "__REALITY_SNI__": "review.invalid", "/etc/xray/cert.crt": str(cert),
                                 "/etc/xray/private.key": str(key), "/var/log/xray/access.log": str(work / "access.log"),
                                 "/var/log/xray/error.log": str(work / "error.log")}.items():
                    text = text.replace(old, new)
                config = json.loads(text)
                # Xray blocks private destinations by default. Allow only this
                # sandbox HTTP target; the production template stays unchanged.
                config["outbounds"][0]["settings"] = {"finalRules": [
                    {"action": "allow", "network": "tcp", "ip": ["127.0.0.1"], "port": target.server_port}]}
                inbounds = {}
                for inbound in config["inbounds"]:
                    inbound["listen"], inbound["port"] = "127.0.0.1", free_port()
                    inbounds[inbound["tag"]] = inbound
                    if "clients" in inbound["settings"]:
                        proto = inbound["protocol"]
                        user = "acct" + proto
                        field = "id" if proto in ("vmess", "vless") else "password"
                        client = {field: IDENT, "email": user}
                        if proto == "shadowsocks":
                            client["method"] = "aes-128-gcm"
                        inbound["settings"]["clients"] = [client]
                server_process = start("server", config)
                wait_port(inbounds["api"]["port"], server_process)
                tags = os.environ.get("XRAY_TEST_TAGS", "vmess-ws-tls vless-ws-tls trojan-ws-tls ssws-ws-tls vless-grpc vmess-mkcp vless-mkcp vless-xhttp-h3 vless-reality").split()
                for tag in tags:
                    with self.subTest(transport=tag):
                        inbound = inbounds[tag]
                        proto = inbound["protocol"]
                        settings = {"vnext": [{"address": "127.0.0.1", "port": inbound["port"],
                                               "users": [{"id": IDENT, "encryption": "none"}]}]} if proto in ("vmess", "vless") else {
                            "servers": [{"address": "127.0.0.1", "port": inbound["port"], "password": IDENT,
                                         "method": "aes-128-gcm"}]}
                        stream = copy.deepcopy(inbound["streamSettings"])
                        if stream.get("security") == "tls":
                            stream["tlsSettings"] = {"serverName": "review.invalid",
                                                     "pinnedPeerCertSha256": hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest(),
                                                     "alpn": inbound["streamSettings"]["tlsSettings"]["alpn"]}
                        elif stream.get("security") == "reality":
                            stream["realitySettings"] = {"serverName": "review.invalid", "fingerprint": "chrome",
                                                         "publicKey": public, "shortId": "1234abcd"}
                        client_port = free_port()
                        client_config = {"log": {"loglevel": "error"},
                                         "inbounds": [{"listen": "127.0.0.1", "port": client_port,
                                                       "protocol": "http", "settings": {}}],
                                         "outbounds": [{"protocol": proto, "settings": settings, "streamSettings": stream}]}
                        client_process = start(tag, client_config)
                        try:
                            wait_port(client_port, client_process)
                            with socket.create_connection(("127.0.0.1", client_port), timeout=10) as sock:
                                sock.settimeout(10)
                                sock.sendall(("GET http://127.0.0.1:%d/ HTTP/1.1\r\nHost: 127.0.0.1:%d\r\nConnection: close\r\n\r\n"
                                              % (target.server_port, target.server_port)).encode())
                                response = b""
                                while MARKER not in response:
                                    try:
                                        chunk = sock.recv(65536)
                                    except OSError as exc:
                                        details = (work / (tag + ".log")).read_text()[-1800:]
                                        details += (work / "error.log").read_text()[-1800:]
                                        self.fail("%s: %s\n%s" % (tag, exc, details))
                                    if not chunk:
                                        break
                                    response += chunk
                            self.assertIn(b"200 OK", response)
                            self.assertIn(MARKER, response)
                        finally:
                            client_process.terminate()
                            client_process.wait(timeout=5)
                stats = json.loads(subprocess.check_output(
                    [binary, "api", "statsquery", "--server=127.0.0.1:" + str(inbounds["api"]["port"])],
                    text=True, timeout=10))
                values = {s["name"]: int(s.get("value", 0)) for s in stats["stat"]}
                log = (work / "access.log").read_text()
                for proto in {inbounds[tag]["protocol"] for tag in tags}:
                    for direction in ("uplink", "downlink"):
                        self.assertGreater(values["user>>>acct" + proto + ">>>traffic>>>" + direction], 0)
                    self.assertIn("email: acct" + proto, log)
            finally:
                for process in processes:
                    if process.poll() is None:
                        process.terminate()
                        process.wait(timeout=5)
                for handle in handles:
                    handle.close()
                for server in servers:
                    server.shutdown()
                    server.server_close()
                for thread in threads:
                    thread.join(timeout=2)


if __name__ == "__main__":
    unittest.main()
