#!/usr/bin/env python3
# 2026//ddftwb
"""Regression tests for the legacy HTTP-upgrade/raw-SSH Python proxies."""
import importlib.util
from pathlib import Path
import queue
import socket
import threading
import time
import unittest
from unittest import mock


class ProxyChecks:
    filename = None

    def setUp(self):
        path = Path(__file__).with_name(self.filename)
        spec = importlib.util.spec_from_file_location("tested_proxy", path)
        self.proxy = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.proxy)
        self.proxy.IDLE_TIMEOUT = 1
        self.proxy.HANDSHAKE_TIMEOUT = 0.5
        self.proxy.CONNECT_TIMEOUT = 1
        self.workers = []

    def tearDown(self):
        for worker in self.workers:
            worker.join(timeout=2)
            self.assertFalse(worker.is_alive(), "proxy worker leaked")

    def client(self):
        client, server = socket.socketpair()
        client.settimeout(2)
        self.addCleanup(client.close)
        self.addCleanup(server.close)
        worker = self.proxy.start_client(server)
        self.assertIsNotNone(worker)
        self.workers.append(worker)
        return client

    def backend(self, exchange):
        listener = socket.socket()
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        listener.settimeout(2)
        self.addCleanup(listener.close)
        address = listener.getsockname()
        self.proxy.TARGET_ADDR = address
        self.proxy.DEFAULT_TARGET = address
        result = queue.Queue()

        def run():
            try:
                with listener.accept()[0] as conn:
                    conn.settimeout(2)
                    result.put(exchange(conn))
            except BaseException as error:
                result.put(error)

        worker = threading.Thread(target=run, daemon=True)
        worker.start()
        self.workers.append(worker)
        return result

    def backend_result(self, result):
        value = result.get(timeout=3)
        if isinstance(value, BaseException):
            raise value
        return value

    def upgrade(self, client, extra=b"", payload=b""):
        client.sendall(b"GET / HTTP/1.1\r\nHost: example\r\n" + extra + b"\r\n" + payload)
        response = bytearray()
        while not response.endswith(b"\r\n\r\n"):
            data = client.recv(1)
            self.assertTrue(data, "connection closed before upgrade response")
            response.extend(data)
        self.assertIn(b"101 Switching Protocols\r\n", response)
        self.assertIn(b"Upgrade: websocket\r\n", response)
        return response

    @staticmethod
    def read_all(conn):
        chunks = []
        while True:
            data = conn.recv(16384)
            if not data:
                return b"".join(chunks)
            chunks.append(data)

    def test_upgrade_headers_and_legacy_keyless_client(self):
        response = self.proxy.build_response("GET / HTTP/1.1\r\n\r\n")
        self.assertIn(b"Connection: upgrade\r\n", response)
        self.assertNotIn(b"Sec-WebSocket-Accept", response)
        self.assertNotIn(b"Content-Length", response)
        response = self.proxy.build_response("GET / HTTP/1.1\r\nsEc-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n")
        self.assertIn(b"Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n", response)

    def test_coalesced_payload_and_client_half_close(self):
        def exchange(conn):
            data = self.read_all(conn)
            conn.sendall(b"reply:" + data)
            return data
        result = self.backend(exchange)
        client = self.client()
        self.upgrade(client, payload=b"early-")
        client.sendall(b"late")
        client.shutdown(socket.SHUT_WR)
        self.assertEqual(self.read_all(client), b"reply:early-late")
        self.assertEqual(self.backend_result(result), b"early-late")

    def test_fragmented_headers_preserve_payload(self):
        result = self.backend(lambda conn: self.read_all(conn))
        client = self.client()
        for part in (b"GET / HTTP/1.1\r", b"\nHost: example\r\n", b"\r\nSSH-prefix"):
            client.sendall(part)
            time.sleep(0.01)
        response = bytearray()
        while not response.endswith(b"\r\n\r\n"):
            response.extend(client.recv(1))
        self.assertIn(b"101", response)
        client.shutdown(socket.SHUT_WR)
        self.read_all(client)
        self.assertEqual(self.backend_result(result), b"SSH-prefix")

    def test_backend_half_close_keeps_upload_open(self):
        def exchange(conn):
            conn.sendall(b"banner")
            conn.shutdown(socket.SHUT_WR)
            return self.read_all(conn)
        result = self.backend(exchange)
        client = self.client()
        self.upgrade(client)
        self.assertEqual(self.read_all(client), b"banner")
        client.sendall(b"upload-after-eof")
        client.shutdown(socket.SHUT_WR)
        self.assertEqual(self.backend_result(result), b"upload-after-eof")

    def test_one_way_activity_refreshes_idle_timeout(self):
        self.proxy.IDLE_TIMEOUT = 0.2
        def exchange(conn):
            for _ in range(16):
                conn.sendall(b"x")
                time.sleep(0.03)
            conn.shutdown(socket.SHUT_WR)
            return self.read_all(conn)
        result = self.backend(exchange)
        client = self.client()
        self.upgrade(client)
        self.assertEqual(self.read_all(client), b"x" * 16)
        client.shutdown(socket.SHUT_WR)
        self.assertEqual(self.backend_result(result), b"")

    def test_idle_timeout_closes_backend(self):
        self.proxy.IDLE_TIMEOUT = 0.1
        result = self.backend(lambda conn: self.read_all(conn))
        client = self.client()
        self.upgrade(client)
        self.assertEqual(self.read_all(client), b"")
        self.assertEqual(self.backend_result(result), b"")

    def test_header_byte_limit_without_newline(self):
        client = self.client()
        try:
            client.sendall(b"x" * (self.proxy.MAX_HEADER_BYTES + 1))
        except (BrokenPipeError, ConnectionResetError):
            pass
        try:
            self.assertEqual(client.recv(1), b"")
        except ConnectionResetError:
            pass

    def test_header_line_limit(self):
        client = self.client()
        client.sendall(b"GET / HTTP/1.1\r\n" + b"X: y\r\n" * self.proxy.MAX_HEADER_LINES + b"\r\n")
        self.assertEqual(client.recv(1), b"")

    def test_absolute_handshake_timeout(self):
        self.proxy.HANDSHAKE_TIMEOUT = 0.12
        client = self.client()
        def trickle():
            try:
                for _ in range(20):
                    client.sendall(b"x")
                    time.sleep(0.02)
            except OSError:
                pass
        sender = threading.Thread(target=trickle, daemon=True)
        sender.start()
        self.workers.append(sender)
        started = time.monotonic()
        try:
            self.assertEqual(client.recv(1), b"")
        except ConnectionResetError:
            pass
        self.assertLess(time.monotonic() - started, 0.7)

    def test_connection_cap_does_not_create_worker(self):
        self.proxy._connection_slots = threading.BoundedSemaphore(1)
        self.proxy._connection_slots.acquire()
        client, server = socket.socketpair()
        self.addCleanup(client.close)
        client.settimeout(1)
        with mock.patch.object(self.proxy.threading, "Thread") as thread:
            self.assertIsNone(self.proxy.start_client(server))
            thread.assert_not_called()
        self.assertIn(b"503 Service Unavailable", self.read_all(client))
        self.proxy._connection_slots.release()

    def test_thread_start_failure_releases_slot_and_keeps_listener_alive(self):
        self.proxy._connection_slots = threading.BoundedSemaphore(1)
        client, server = socket.socketpair()
        self.addCleanup(client.close)
        self.addCleanup(server.close)
        with mock.patch.object(self.proxy.threading.Thread, "start", side_effect=RuntimeError("thread limit")):
            self.assertIsNone(self.proxy.start_client(server))
        self.assertEqual(client.recv(1), b"")
        self.assertTrue(self.proxy._connection_slots.acquire(blocking=False))
        self.proxy._connection_slots.release()

    def test_thread_creation_failure_releases_slot(self):
        self.proxy._connection_slots = threading.BoundedSemaphore(1)
        client, server = socket.socketpair()
        self.addCleanup(client.close)
        self.addCleanup(server.close)
        with mock.patch.object(self.proxy.threading, "Thread", side_effect=RuntimeError("thread allocation")):
            self.assertIsNone(self.proxy.start_client(server))
        self.assertEqual(client.recv(1), b"")
        self.assertTrue(self.proxy._connection_slots.acquire(blocking=False))
        self.proxy._connection_slots.release()

    def test_backend_connect_failure_closes_client_and_releases_slot(self):
        client = self.client()
        with mock.patch.object(self.proxy.socket, "create_connection", side_effect=OSError("backend unavailable")):
            client.sendall(b"GET / HTTP/1.1\r\n\r\n")
            self.assertEqual(self.read_all(client), b"")
        self.workers[-1].join(timeout=1)
        acquired = 0
        try:
            while self.proxy._connection_slots.acquire(blocking=False):
                acquired += 1
            self.assertEqual(acquired, self.proxy.MAX_CONNECTIONS)
        finally:
            for _ in range(acquired):
                self.proxy._connection_slots.release()

    def test_exact_header_byte_limit_preserves_payload(self):
        prefix = b"GET / HTTP/1.1\r\nX: "
        headers = prefix + b"x" * (self.proxy.MAX_HEADER_BYTES - len(prefix) - 4) + b"\r\n\r\n"
        client, server = socket.socketpair()
        self.addCleanup(client.close)
        self.addCleanup(server.close)
        client.sendall(headers + b"SSH")
        actual, initial = self.proxy.read_handshake(server)
        self.assertEqual(actual.encode("latin-1"), headers)
        self.assertEqual(initial + server.recv(3 - len(initial)) if len(initial) < 3 else initial, b"SSH")

    def test_backpressure_idle_deadline(self):
        self.proxy.IDLE_TIMEOUT = 0.1
        left, proxy_client = socket.socketpair()
        proxy_target, right = socket.socketpair()
        for conn in (left, proxy_client, proxy_target, right):
            self.addCleanup(conn.close)
        proxy_target.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 1024)
        outcome = queue.Queue()
        def run():
            try:
                self.proxy.relay(proxy_client, proxy_target)
            except BaseException as error:
                outcome.put(error)
        worker = threading.Thread(target=run, daemon=True)
        worker.start()
        self.workers.append(worker)
        left.settimeout(0.1)
        try:
            left.sendall(b"x" * 262144)
        except socket.timeout:
            pass
        error = outcome.get(timeout=2)
        self.assertIsInstance(error, TimeoutError)


class DropbearTests(ProxyChecks, unittest.TestCase):
    filename = "ws-dropbear.py"


class StunnelTests(ProxyChecks, unittest.TestCase):
    filename = "ws-stunnel.py"

    def test_backend_allowlist_and_localhost_alias(self):
        for value in ("127.0.0.1:109", "localhost:109"):
            self.assertEqual(self.proxy.parse_target("X-Real-Host: " + value + "\r\n"), ("127.0.0.1",109))
        for value in ("127.0.0.1:18080", "127.0.0.1:10808", "127.0.0.1.evil.invalid:109", "[::1]:109", "example.invalid:109"):
            self.assertIsNone(self.proxy.parse_target("X-Real-Host: " + value + "\r\n"))

    def test_forbidden_backend_rejected_before_dial(self):
        client = self.client()
        with mock.patch.object(self.proxy.socket, "create_connection") as dial:
            client.sendall(b"GET / HTTP/1.1\r\nX-Real-Host: 127.0.0.1:18080\r\n\r\n")
            self.assertIn(b"403 Forbidden", self.read_all(client))
            dial.assert_not_called()


if __name__ == "__main__":
    unittest.main()
