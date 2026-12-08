# 2026//ddftwb
"""Optional real HAProxy/Nginx/stunnel loopback checks; never uses systemd.

Set GATE_NATIVE_BIN_DIR to a directory containing haproxy, nginx and stunnel.
All public and backend ports, certificates and config files are sandboxed.
"""
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import socket
import socketserver
import ssl
import subprocess
import tempfile
import threading
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, file)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


class SSH(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            self.request.sendall(b"SSH-2.0-AutoVPN-fixture\r\n")
            while data := self.request.recv(65536):
                self.request.sendall(data)
        except OSError:
            pass


class HTTP(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            data = b""
            self.request.settimeout(5)
            while b"\r\n\r\n" not in data:
                chunk = self.request.recv(65536)
                if not chunk:
                    return
                data += chunk
            body = json.dumps({"request": data.decode("latin-1")}).encode()
            if b"Upgrade:" in data or b"upgrade:" in data:
                self.request.sendall(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: upgrade\r\n\r\n")
                self.request.settimeout(120)
                while chunk := self.request.recv(65536):
                    self.request.sendall(chunk)
            else:
                self.request.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: " + str(len(body)).encode() + b"\r\nConnection: close\r\n\r\n" + body)
        except OSError:
            pass


@unittest.skipUnless(os.environ.get("GATE_NATIVE_BIN_DIR"), "Set GATE_NATIVE_BIN_DIR for native gateway tests")
class NativeGatewayTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix="gateway-native-")
        cls.addClassCleanup(cls.temp.cleanup)
        cls.work = Path(cls.temp.name)
        cls.root = cls.work / "root"
        cls.ports = {}
        cls.reserved = {}
        cls.servers = []
        cls.processes = []
        cls.logs = []
        cls.addClassCleanup(cls.shutdown)
        for port in (80, 443, 10080, 10443, 10444, 10445, 2082, 2096, 14443, 109, 18080,
                     23456, 23457, 14016, 14017, 25432, 30300, 30301):
            cls.reserve(port)
        for name in ("etc/xray", "etc/vpn", "etc/haproxy"):
            (cls.root / name).mkdir(parents=True)
        cls.cert, cls.key = cls.root / "etc/xray/cert.crt", cls.root / "etc/xray/private.key"
        cls.root_ca = cls.work / "root-ca.pem"
        ca_key = cls.work / "root-ca.key"
        intermediate, intermediate_key = cls.work / "intermediate.pem", cls.work / "intermediate.key"
        def openssl(*args):
            subprocess.run(["openssl", *map(str, args)], check=True, capture_output=True, timeout=15)
        openssl("req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes",
                "-days", "2", "-subj", "/CN=Gateway fixture root", "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign,cRLSign",
                "-keyout", ca_key, "-out", cls.root_ca)
        for name, key, output, issuer, issuer_key, constraints in (
            ("intermediate", intermediate_key, intermediate, cls.root_ca, ca_key,
             "basicConstraints=critical,CA:TRUE,pathlen:0\nkeyUsage=critical,keyCertSign,cRLSign\n"),
            ("gate.invalid", cls.key, cls.cert, intermediate, intermediate_key,
             "basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\nsubjectAltName=DNS:gate.invalid,DNS:anytls.gate.invalid\n"),
        ):
            request, extensions = cls.work / (name + ".csr"), cls.work / (name + ".extensions")
            extensions.write_text(constraints)
            openssl("req", "-new", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes",
                    "-subj", "/CN=" + name, "-keyout", key, "-out", request)
            openssl("x509", "-req", "-in", request, "-CA", issuer, "-CAkey", issuer_key,
                    "-CAcreateserial", "-days", "2", "-extfile", extensions, "-out", output)
        # Match ACME fullchain behavior: leaf + intermediate, without root.
        cls.cert.write_bytes(cls.cert.read_bytes() + intermediate.read_bytes())
        (cls.root / "etc/haproxy/backend-ca.pem").write_bytes(cls.cert.read_bytes() + cls.root_ca.read_bytes())
        (cls.root / "etc/xray/domain").write_text("gate.invalid\n")
        (cls.root / "etc/vpn/anytls.conf").write_text("ANYTLS_DOMAIN=anytls.gate.invalid\n")
        cls.pem = cls.root / "etc/haproxy/vpn.pem"
        cls.pem.write_bytes(cls.key.read_bytes() + cls.cert.read_bytes())
        cls.pem.chmod(0o600)
        cls.has_ipv6 = False
        try:
            with socket.socket(socket.AF_INET6) as v6:
                v6.bind(("::1", 0))
            (cls.root / "proc/net").mkdir(parents=True)
            (cls.root / "proc/net/if_inet6").write_text("fixture IPv6 enabled\n")
            cls.has_ipv6 = True
        except OSError:
            pass
        cls.gate = load("gateway_native", ROOT / "tools/gateway.py").Gateway(cls.root)
        cls.py_wss = load("gateway_wss", ROOT / "sshws/ws-stunnel.py")
        cls.py_wss.DEFAULT_TARGET = ("127.0.0.1", cls.ports[109])
        cls.serve(109, SSH)
        cls.serve(18080, HTTP)
        for port in (2082, 23456, 23457, 14016, 14017, 25432, 30300, 30301):
            cls.serve(port, HTTP)
        context = cls.py_wss.tls_server_context(str(cls.cert), str(cls.key))
        class WSS(socketserver.BaseRequestHandler):
            def handle(self):
                worker = cls.py_wss.start_client(self.request, context)
                if worker:
                    worker.join(15)
        cls.serve(2096, WSS)
        class AnyTLS(socketserver.BaseRequestHandler):
            def handle(self):
                try:
                    with context.wrap_socket(self.request, server_side=True) as stream:
                        stream.sendall(b"ANYTLS-SNI-ROUTE-OK")
                except OSError:
                    pass
        cls.serve(14443, AnyTLS)
        # A backend that never came up surfaces much later as an
        # unexplained 502 from nginx; name the port here instead.
        for backend in (109, 18080, 2082, 23456, 23457, 14016, 14017,
                        25432, 30300, 30301, 2096, 14443):
            cls.ready(backend)
        bindir = Path(os.environ["GATE_NATIVE_BIN_DIR"])
        cls.stunnel = bindir / "stunnel"
        stconf = cls.work / "stunnel.conf"
        # Extract the installer's real config, then change only paths and ports.
        source = (ROOT / "install/stunnel.sh").read_text()
        # shfmt canonicalises "cat > /path" to "cat >/path", so allow no space.
        config = re.search(r"cat >+\s*/etc/stunnel/stunnel\.conf <<EOF[^\n]*\n(.*?)\nEOF", source, re.S).group(1)
        config = config.replace("/etc/xray/", str(cls.root / "etc/xray") + "/")
        config = re.sub(r"(?m)^pid =.*$", "pid = " + str(cls.work / "stunnel.pid"), config)
        stconf.write_text("foreground = yes\n" + cls.remap(config) + "\n")
        cls.release(10444)
        cls.start([str(cls.stunnel), str(stconf)], "stunnel")
        cls.ready(10444)
        site = cls.gate.nginx_site((ROOT / "config/xray.conf").read_text().replace("__DOMAIN__", "gate.invalid"), True)
        site = site.replace("/etc/xray/", str(cls.root / "etc/xray") + "/")
        cls.site = cls.work / "site.conf"
        cls.site.write_text(cls.remap(site))
        ngconf = cls.work / "nginx.conf"
        cls.nginx_command = [str(bindir / "nginx"), "-e", str(cls.work / "nginx-bootstrap.log"), "-p", str(cls.work), "-c", str(ngconf)]
        ngconf.write_text("# 2026//ddftwb\nworker_processes 1;\nworker_shutdown_timeout 1s;\npid " + str(cls.work / "nginx.pid") + ";\n"
                          "error_log " + str(cls.work / "nginx-error.log") + ";\nevents { worker_connections 128; }\n"
                          "http { access_log off; client_body_temp_path " + str(cls.work / "body") + "; proxy_temp_path " + str(cls.work / "proxy") + "; "
                          "fastcgi_temp_path " + str(cls.work / "fastcgi") + "; scgi_temp_path " + str(cls.work / "scgi") + "; uwsgi_temp_path " + str(cls.work / "uwsgi") + "; include " + str(cls.site) + "; }\n")
        result = subprocess.run([str(bindir / "nginx"), "-e", str(cls.work / "nginx-bootstrap.log"), "-t", "-p", str(cls.work), "-c", str(ngconf)], capture_output=True, text=True)
        if result.returncode:
            raise AssertionError(result.stdout + result.stderr)
        cls.release(10080, 10443)
        cls.start([str(bindir / "nginx"), "-e", str(cls.work / "nginx-bootstrap.log"), "-p", str(cls.work), "-c", str(ngconf), "-g", "daemon off;"], "nginx")
        cls.ready(10080)
        hpconf = cls.work / "haproxy.cfg"
        hpconf.write_text(cls.remap(cls.gate.render_haproxy(cls.pem)).replace("    daemon\n", ""))
        result = subprocess.run([str(bindir / "haproxy"), "-c", "-f", str(hpconf)], capture_output=True, text=True)
        if result.returncode:
            raise AssertionError(result.stdout + result.stderr)
        cls.release(80, 443, 10445)
        cls.start([str(bindir / "haproxy"), "-db", "-f", str(hpconf)], "haproxy")
        cls.ready(443)

    @classmethod
    def remap(cls, text):
        return re.sub(r":(\d+)\b", lambda m: ":" + str(cls.ports.get(int(m[1]), int(m[1]))), text)

    @classmethod
    def reserve(cls, port):
        """Pick an ephemeral port and HOLD it until its listener binds.

        Binding to port 0 and closing right away leaves a window in
        which any other process on the box can take the port — the
        ephemeral range is shared, and certificate generation below
        widens that window to a second or two. The gateway tests then
        saw 502s from a port that was no longer ours. The holder is
        released by release() immediately before the real bind."""
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            candidate = sock.getsockname()[1]
        while candidate in cls.ports.values():
            with socket.socket() as sock:
                sock.bind(("127.0.0.1", 0))
                candidate = sock.getsockname()[1]
        cls.ports[port] = candidate
        holder = socket.socket()
        holder.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        holder.bind(("127.0.0.1", candidate))
        cls.reserved[port] = holder

    @classmethod
    def release(cls, *ports):
        """Drop the holders so the real listener can bind the ports."""
        for port in ports:
            holder = cls.reserved.pop(port, None)
            if holder is not None:
                holder.close()

    @classmethod
    def serve(cls, port, handler):
        cls.release(port)
        server = Server(("127.0.0.1", cls.ports[port]), handler)
        cls.servers.append(server)
        threading.Thread(target=server.serve_forever, daemon=True).start()

    @classmethod
    def start(cls, args, name):
        stream = (cls.work / (name + ".log")).open("wb")
        cls.logs.append(stream)
        cls.processes.append(subprocess.Popen(args, stdout=stream, stderr=subprocess.STDOUT))

    @classmethod
    def ready(cls, port):
        for _ in range(100):
            if any(proc.poll() is not None for proc in cls.processes):
                raise AssertionError("Native process exited: " + "\n".join(p.read_text() for p in cls.work.glob("*.log")))
            try:
                with socket.create_connection(("127.0.0.1", cls.ports[port]), timeout=0.1):
                    return
            except OSError:
                time.sleep(0.03)
        raise AssertionError("Native port not ready: " + str(port))

    @classmethod
    def shutdown(cls):
        cls.release(*list(cls.reserved))
        for proc in reversed(cls.processes):
            proc.terminate()
        for proc in reversed(cls.processes):
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
        for server in cls.servers:
            server.shutdown()
            server.server_close()
        for stream in cls.logs:
            stream.close()

    def reload_nginx(self):
        master = (self.work / "nginx.pid").read_text().strip()
        children = Path("/proc") / master / "task" / master / "children"
        previous_workers = children.read_text().split() if children.exists() else []
        token = str(time.monotonic_ns())
        text = re.sub(r"    location = /__gateway_generation \{[^}]*\}\n", "", self.site.read_text())
        text = text.replace("server {\n", 'server {\n    location = /__gateway_generation { return 200 "' + token + '"; }\n', 1)
        self.site.write_text(text)
        subprocess.run(self.nginx_command + ["-s", "reload"], check=True, capture_output=True, timeout=10)
        for _ in range(150):
            with socket.create_connection(("127.0.0.1", self.ports[80]), timeout=2) as client:
                client.sendall(b"GET /__gateway_generation HTTP/1.1\r\nHost: gate.invalid\r\nConnection: close\r\n\r\n")
                response = b""
                while data := client.recv(65536):
                    response += data
            if response.endswith(token.encode()) and all(not (Path("/proc") / pid).exists() for pid in previous_workers):
                return
            time.sleep(0.02)
        self.fail("Nginx did not apply the fixture generation")

    def tls(self, port=443, alpn=None, name="gate.invalid", source=None, host="127.0.0.1"):
        context = ssl.create_default_context(cafile=str(self.root_ca))
        if alpn:
            context.set_alpn_protocols(alpn)
        raw = socket.create_connection((host, self.ports[port]), timeout=8, source_address=source)
        return context.wrap_socket(raw, server_hostname=name)

    def test_ws_and_wss_paths_with_and_without_alpn(self):
        for encrypted in (False, True):
            for path in ("/", "/ssh-wss", "/vmess", "/vless", "/trojan-ws", "/ss-ws"):
                for alpn in (None, ["http/1.1"]) if encrypted else (None,):
                    with self.subTest(encrypted=encrypted, path=path, alpn=alpn):
                        client = self.tls(alpn=alpn) if encrypted else socket.create_connection(("127.0.0.1", self.ports[80]), timeout=8)
                        with client:
                            client.sendall(("GET " + path + " HTTP/1.1\r\nHost: gate.invalid\r\nUpgrade: websocket\r\n\r\n").encode())
                            response = client.recv(65536)
                            if b"101 Switching Protocols" not in response:
                                self.fail(repr(response) + "\n" + (self.work / "nginx-error.log").read_text(errors="replace")[-2500:])
                            client.sendall(b"tunnel-echo")
                            self.assertEqual(client.recv(65536), b"tunnel-echo")

    def test_raw_ssh_with_any_alpn_and_server_first_clients(self):
        for alpn in (None, ["http/1.1"], ["h2"]):
            for first in (False, True):
                with self.subTest(alpn=alpn, client_first=first):
                    with self.tls(alpn=alpn) as client:
                        if first:
                            client.sendall(b"SSH-2.0-Client-fixture\r\n")
                        self.assertIn(b"SSH-2.0-AutoVPN-fixture", client.recv(65536))
                        client.sendall(b"ssh-echo")
                        response = client.recv(65536)
                        if b"ssh-echo" not in response:
                            response += client.recv(65536)
                        self.assertIn(b"ssh-echo", response)

    def test_h2_preface_reaches_nginx_with_and_without_alpn(self):
        for alpn in (None, ["h2"]):
            with self.tls(alpn=alpn) as client:
                client.sendall(b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" + b"\x00\x00\x00\x04\x00\x00\x00\x00\x00")
                frame = client.recv(65536)
                self.assertGreaterEqual(len(frame), 9)
                self.assertEqual(frame[3], 4, "Expected Nginx HTTP/2 SETTINGS")

    def test_proxy_identity_overwrites_spoofed_headers(self):
        with self.tls(source=("127.0.0.2", 0)) as client:
            client.sendall(b"GET /panel/ HTTP/1.1\r\nHost: gate.invalid\r\nX-Forwarded-For: 203.0.113.77\r\nX-Real-IP: 203.0.113.78\r\nConnection: close\r\n\r\n")
            response = b""
            while data := client.recv(65536):
                response += data
            self.assertIn(b"200 OK", response)
            body = json.loads(response.split(b"\r\n\r\n", 1)[1])["request"]
            self.assertIn("X-Forwarded-For: 127.0.0.2", body)
            self.assertIn("X-Real-IP: 127.0.0.2", body)
            self.assertIn("X-Forwarded-Proto: https", body)
            self.assertNotIn("203.0.113.", body)

    def test_ipv6_gate_uses_the_same_tls_routes(self):
        if not self.has_ipv6:
            self.skipTest("IPv6 loopback is unavailable on this host")
        with self.tls(host="::1") as client:
            client.sendall(b"GET /vmess HTTP/1.1\r\nHost: gate.invalid\r\nUpgrade: websocket\r\n\r\n")
            self.assertIn(b"101 Switching Protocols", client.recv(65536))

    def test_anytls_sni_remains_tls_passthrough(self):
        with self.tls(name="anytls.gate.invalid") as client:
            self.assertEqual(client.recv(65536), b"ANYTLS-SNI-ROUTE-OK")

    def test_direct_python_2096_is_tls_and_relays_large_payload(self):
        with self.tls(port=2096) as client:
            client.sendall(b"GET / HTTP/1.1\r\nHost: gate.invalid\r\nUpgrade: websocket\r\n\r\n")
            response = b""
            while b"SSH-2.0-AutoVPN-fixture\r\n" not in response:
                response += client.recv(65536)
            self.assertIn(b"101 Switching Protocols", response)
            payload = b"tls-buffer-test" * 12000
            client.sendall(payload)
            received = bytearray()
            while len(received) < len(payload):
                received.extend(client.recv(65536))
            self.assertEqual(bytes(received), payload)
        with socket.create_connection(("127.0.0.1", self.ports[2096]), timeout=2) as plain:
            plain.sendall(b"GET / HTTP/1.1\r\n\r\n")
            try:
                response = plain.recv(65536)
            except OSError:
                response = b""
            self.assertNotIn(b"101 Switching Protocols", response)

    @unittest.skipUnless(os.environ.get("XRAY_TEST_BINARY"), "Set XRAY_TEST_BINARY for authenticated Xray gate checks")
    def test_real_xray_ws_wss_and_grpc_round_trips(self):
        binary = os.environ["XRAY_TEST_BINARY"]
        identity = "01234567-89ab-4cde-8fab-0123456789ab"
        processes, logs = [], []
        site_before = self.site.read_text()
        ports = set(self.ports.values())
        holders = {}
        def free_port():
            # Hold the port until start() binds it: releasing it here
            # would leave the same steal-a-port window the gateway
            # fixtures guard against in setUpClass.
            while True:
                sock = socket.socket()
                sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                sock.bind(("127.0.0.1", 0))
                port = sock.getsockname()[1]
                if port not in ports:
                    ports.add(port)
                    holders[port] = sock
                    return port
                sock.close()
        def start(name, config, port):
            path = self.work / ("xray-" + name + ".json")
            path.write_text(json.dumps(config))
            result = subprocess.run([binary, "-test", "-config", str(path)], capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            # Release every port this process binds: the holders exist
            # only to keep a port free until this moment, and a holder
            # left behind would leak the fd (and block a listener).
            wanted = {port} | {i.get("port") for i in config.get("inbounds", [])}
            for held in wanted:
                holder = holders.pop(held, None)
                if holder is not None:
                    holder.close()
            stream = (self.work / ("xray-" + name + ".log")).open("wb")
            logs.append(stream)
            process = subprocess.Popen([binary, "-config", str(path)], stdout=stream, stderr=subprocess.STDOUT)
            processes.append(process)
            for _ in range(100):
                self.assertIsNone(process.poll(), "Xray exited before binding")
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=0.1):
                        return process
                except OSError:
                    time.sleep(0.03)
            self.fail("Xray listener did not become ready")
        try:
            template = json.loads((ROOT / "config/xray.json").read_text())
            inbounds = [i for i in template["inbounds"] if i.get("streamSettings", {}).get("network") in ("ws", "grpc")]
            site = site_before
            for inbound in inbounds:
                before = self.ports.get(inbound["port"], inbound["port"])
                inbound["listen"], inbound["port"] = "127.0.0.1", free_port()
                site = site.replace("127.0.0.1:" + str(before) + ";", "127.0.0.1:" + str(inbound["port"]) + ";")
                field = "id" if inbound["protocol"] in ("vmess", "vless") else "password"
                user = {field: identity, "email": "gate" + inbound["protocol"]}
                if inbound["protocol"] == "shadowsocks":
                    user["method"] = "aes-128-gcm"
                inbound["settings"]["clients"] = [user]
            target_port = self.ports[18080]
            server = {"log": {"loglevel": "warning", "error": str(self.work / "xray-server-errors.log")}, "inbounds": inbounds,
                      "outbounds": [{"protocol": "freedom", "settings": {"finalRules": [
                          {"action": "allow", "network": "tcp", "ip": ["127.0.0.1"], "port": target_port}]}}]}
            start("server", server, inbounds[0]["port"])
            self.site.write_text(site)
            result = subprocess.run(self.nginx_command + ["-t"], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.reload_nginx()
            for inbound in inbounds:
                tag, proto = inbound["tag"], inbound["protocol"]
                with self.subTest(transport=tag):
                    encrypted = "nontls" not in tag
                    peer_port = self.ports[443 if encrypted else 80]
                    if proto in ("vmess", "vless"):
                        settings = {"vnext": [{"address": "127.0.0.1", "port": peer_port, "users": [{"id": identity, "encryption": "none"}]}]}
                    else:
                        settings = {"servers": [{"address": "127.0.0.1", "port": peer_port, "password": identity, "method": "aes-128-gcm"}]}
                    transport = copy.deepcopy(inbound["streamSettings"])
                    if encrypted:
                        transport["security"] = "tls"
                        transport["tlsSettings"] = {"serverName": "gate.invalid", "pinnedPeerCertSha256":
                            hashlib.sha256(ssl.PEM_cert_to_DER_cert(self.cert.read_text().split("-----END CERTIFICATE-----")[0] + "-----END CERTIFICATE-----\n")).hexdigest()}
                        if transport["network"] == "grpc":
                            transport["tlsSettings"]["alpn"] = ["h2"]
                    port = free_port()
                    config = {"log": {"loglevel": "warning"}, "inbounds": [{"listen": "127.0.0.1", "port": port, "protocol": "http", "settings": {}}],
                              "outbounds": [{"protocol": proto, "settings": settings, "streamSettings": transport}]}
                    process = start(tag, config, port)
                    try:
                        with socket.create_connection(("127.0.0.1", port), timeout=10) as client:
                            client.sendall(("GET http://127.0.0.1:%d/gate-round-trip HTTP/1.1\r\nHost: 127.0.0.1:%d\r\nConnection: close\r\n\r\n" % (target_port, target_port)).encode())
                            response = b""
                            while data := client.recv(65536):
                                response += data
                            self.assertIn(b"200 OK", response)
                            self.assertIn(b"gate-round-trip", response)
                    finally:
                        process.terminate()
                        process.wait(timeout=5)
        finally:
            self.site.write_text(site_before)
            self.reload_nginx()
            for process in reversed(processes):
                if process.poll() is None:
                    process.terminate()
                    process.wait(timeout=5)
            for stream in logs:
                stream.close()

    @unittest.skipUnless(os.environ.get("GATE_SLOW_TEST"), "Set GATE_SLOW_TEST to verify idle >60s")
    def test_tunnel_survives_more_than_sixty_seconds_idle(self):
        with self.tls() as client:
            client.sendall(b"GET /vmess HTTP/1.1\r\nHost: gate.invalid\r\nUpgrade: websocket\r\n\r\n")
            response = client.recv(65536)
            if b"101 Switching Protocols" not in response:
                self.fail(repr(response) + "\n" + (self.work / "nginx-error.log").read_text(errors="replace")[-2500:])
            time.sleep(65)
            client.sendall(b"after-sixty-seconds")
            self.assertEqual(client.recv(65536), b"after-sixty-seconds")


if __name__ == "__main__":
    unittest.main()
