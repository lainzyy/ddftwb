# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - dnsboost/dns-router.py
#  DNS Boost router: one UDP 53 front door, four DNS tunnels.
#
#  The iptables REDIRECT sends every UDP 53 packet to :5300.
#  This router owns :5300 and forwards each DNS query to the
#  DNSTT/Slipstream server for its domain, by QNAME suffix:
#    *.dns.<base>    -> old dnstt-server on 127.0.0.1:5302 (SSH)
#    *.v2dns.<base>  -> new dnstt-server on 127.0.0.1:5301 (V2Ray/SOCKS)
#    *.slip.<base>   -> slipstream-server on 127.0.0.1:5303 (V2Ray/SOCKS,
#                       QUIC over DNS, v2.37 — only when Slipstream is
#                       installed; otherwise no query ever matches it)
#    *.dnstt.<base>  -> dnstt-server on 127.0.0.1:5304 (native Xray
#                       VMess/VLESS over DNS — only when the SlowDNS-Xray
#                       module is installed; otherwise never matches)
#    anything else   -> old server (same as before: it just does
#                       not answer names outside its domain)
#
#  Every branch after the first two is purely additive: an optional
#  domain that is not configured never matches, so adding a tunnel
#  here cannot redirect traffic away from an existing one.
#
#  Why a router instead of two dnstt-servers on port 53: only one
#  process can own UDP 53, and DNSTT serves exactly one domain per
#  instance. The router is a plain datagram proxy — it forwards the
#  query bytes unchanged (so the DNS transaction ID is preserved)
#  and relays the response back to the original client. Each query
#  runs in its own thread with its own backend socket, so two
#  clients using the same transaction ID can never cross replies.
#
#  The OLD path is untouched by design: same dnstt-server binary,
#  same NS domain, same keypair, same SSH target — only its listen
#  port moved from 5300 to 5302 behind this router. If the router
#  is stopped and the old server is put back on 5300, the old path
#  works exactly as it did before v2.34 (see dnsboost/rollback.sh).
#
#  Counters are written to /run/dns-router-stats.json every 5s so
#  the menu can show how many queries went to each tunnel.
#  Run: python3 dns-router.py --old-domain dns.example.com
#         --new-domain v2dns.example.com
#         [--slip-domain slip.example.com]
#         [--dnstt-xray-domain xray.example.com]
#         [--listen :5300] [--old-backend 127.0.0.1:5302]
#         [--new-backend 127.0.0.1:5301]
#         [--slip-backend 127.0.0.1:5303]
#         [--dnstt-xray-backend 127.0.0.1:5304]
# ==========================================================
import argparse
import json
import os
import socket
import sys
import threading
import time

STATS_PATH = "/run/dns-router-stats.json"
MAX_CONCURRENT = 1024
BACKEND_TIMEOUT = 5.0


def parse_qname(packet):
    """Return the queried name (lowercase, no trailing dot) or None.

    The question section starts at byte 12: length-prefixed labels
    ending with a zero byte. DNS questions never use compression, so
    a straight label walk is correct here.
    """
    if len(packet) < 13:
        return None
    # Only route queries (QR bit clear). A response arriving here is
    # never a client query — drop it instead of forwarding it on.
    if packet[2] & 0x80:
        return None
    pos = 12
    labels = []
    while pos < len(packet):
        length = packet[pos]
        if length == 0:
            return ".".join(labels).lower() if labels else ""
        if length & 0xC0:
            return None  # compressed name in a question: not valid
        pos += 1
        if pos + length > len(packet):
            return None
        try:
            labels.append(packet[pos:pos + length].decode("ascii"))
        except UnicodeDecodeError:
            return None
        pos += length
    return None


class Router:
    def __init__(self, args):
        self.old_domain = args.old_domain.lower()
        self.new_domain = args.new_domain.lower()
        self.slip_domain = (args.slip_domain or "").lower()
        self.dnstt_xray_domain = (args.dnstt_xray_domain or "").lower()
        self.old_backend = (args.old_backend[0], args.old_backend[1])
        self.new_backend = (args.new_backend[0], args.new_backend[1])
        self.slip_backend = (args.slip_backend[0], args.slip_backend[1])
        self.dnstt_xray_backend = (args.dnstt_xray_backend[0], args.dnstt_xray_backend[1])
        self.listen_addr = args.listen[0]
        self.listen_port = args.listen[1]
        self.debug = args.debug
        self.lock = threading.Lock()
        self.counters = {"old": 0, "new": 0, "slip": 0, "dnstt-xray": 0, "dropped": 0, "timeout": 0}
        self.semaphore = threading.Semaphore(MAX_CONCURRENT)
        self.sock = None

    def pick_backend(self, qname):
        """(backend, kind) for a queried name."""
        if qname is None:
            return self.old_backend, "old"
        if self.slip_domain and (qname == self.slip_domain or qname.endswith("." + self.slip_domain)):
            return self.slip_backend, "slip"
        # SlowDNS-Xray is checked before the DNS Boost branch so an
        # unconfigured domain can never fall through to another tunnel.
        if self.dnstt_xray_domain and (
            qname == self.dnstt_xray_domain or qname.endswith("." + self.dnstt_xray_domain)
        ):
            return self.dnstt_xray_backend, "dnstt-xray"
        if qname == self.new_domain or qname.endswith("." + self.new_domain):
            return self.new_backend, "new"
        return self.old_backend, "old"

    def bump(self, key):
        with self.lock:
            self.counters[key] += 1

    def stats_writer(self):
        while True:
            time.sleep(5)
            try:
                with self.lock:
                    snapshot = dict(self.counters)
                # Atomic write: a concurrent menu read must never
                # see a half-written stats file.
                tmp_path = STATS_PATH + ".tmp"
                with open(tmp_path, "w") as fh:
                    json.dump(snapshot, fh)
                os.replace(tmp_path, STATS_PATH)
            except OSError:
                pass

    def handle(self, packet, client_addr):
        try:
            qname = parse_qname(packet)
            backend, kind = self.pick_backend(qname)
            if self.debug:
                sys.stderr.write(
                    "dns-router: %s -> %s (%s)\n" % (qname, kind, client_addr[0]))
                sys.stderr.flush()
            if not self.semaphore.acquire(blocking=False):
                self.bump("dropped")
                return
            try:
                out = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                try:
                    out.settimeout(BACKEND_TIMEOUT)
                    out.sendto(packet, backend)
                    # Only accept a reply from the selected backend:
                    # a spoofed first reply from any other sender
                    # must not win the race (drop it, keep waiting).
                    deadline = time.monotonic() + BACKEND_TIMEOUT
                    response = None
                    while response is None:
                        remaining = deadline - time.monotonic()
                        if remaining <= 0:
                            raise socket.timeout
                        out.settimeout(remaining)
                        response, sender = out.recvfrom(65535)
                        if sender != backend:
                            response = None
                finally:
                    out.close()
            except socket.timeout:
                self.bump("timeout")
                return
            except OSError:
                self.bump("dropped")
                return
            finally:
                self.semaphore.release()
            self.bump(kind)
            self.sock.sendto(response, client_addr)
        except Exception:
            self.bump("dropped")

    def run(self):
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 * 1024 * 1024)
        except OSError:
            pass
        self.sock.bind((self.listen_addr, self.listen_port))
        sys.stderr.write(
            "dns-router: listening on %s:%d | old %s -> %s:%d | new %s -> %s:%d\n"
            % (self.listen_addr or "0.0.0.0", self.listen_port,
               self.old_domain, self.old_backend[0], self.old_backend[1],
               self.new_domain, self.new_backend[0], self.new_backend[1]))
        sys.stderr.flush()
        threading.Thread(target=self.stats_writer, daemon=True).start()
        while True:
            try:
                packet, client_addr = self.sock.recvfrom(65535)
            except OSError:
                continue
            threading.Thread(target=self.handle, args=(packet, client_addr),
                             daemon=True).start()


def parse_hostport(text):
    if ":" in text:
        host, port = text.rsplit(":", 1)
        return host, int(port)
    return text, 53


def main():
    parser = argparse.ArgumentParser(description="AutoVPN-Pro DNS Boost router")
    parser.add_argument("--old-domain", required=True,
                        help="Old SlowDNS NS domain, e.g. dns.example.com")
    parser.add_argument("--new-domain", required=True,
                        help="New DNS Boost NS domain, e.g. v2dns.example.com")
    parser.add_argument("--slip-domain", default="",
                        help="Slipstream NS domain, e.g. slip.example.com (empty = no Slipstream branch)")
    parser.add_argument("--listen", default=":5300",
                        help="Listen address, default :5300 (all interfaces)")
    parser.add_argument("--old-backend", default="127.0.0.1:5302")
    parser.add_argument("--new-backend", default="127.0.0.1:5301")
    parser.add_argument("--slip-backend", default="127.0.0.1:5303")
    parser.add_argument("--dnstt-xray-domain", default="",
                        help="SlowDNS-Xray NS domain (empty = no SlowDNS-Xray branch)")
    parser.add_argument("--dnstt-xray-backend", default="127.0.0.1:5304")
    parser.add_argument("--debug", action="store_true",
                        help="Log every routing decision to stderr")
    args = parser.parse_args()
    args.listen = parse_hostport(args.listen)
    args.old_backend = parse_hostport(args.old_backend)
    args.new_backend = parse_hostport(args.new_backend)
    args.slip_backend = parse_hostport(args.slip_backend)
    args.dnstt_xray_backend = parse_hostport(args.dnstt_xray_backend)
    Router(args).run()


if __name__ == "__main__":
    main()
