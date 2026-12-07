#!/usr/bin/env python3
# 2026//ddftwb
# HTTP 101 upgrade tunnel to Dropbear; raw SSH after the handshake.
# This is not an RFC 6455 framed WebSocket implementation.
import argparse
import base64
import hashlib
import select
import socket
import ssl
import threading
import time

LISTEN_ADDR = "0.0.0.0"
LISTEN_PORT = 2096
DEFAULT_TARGET = ("127.0.0.1", 109)
BUFFER_SIZE = 16384
MAX_HEADER_BYTES = 64 * 1024
MAX_HEADER_LINES = 100
HANDSHAKE_TIMEOUT = 10
CONNECT_TIMEOUT = 10
IDLE_TIMEOUT = 3600
MAX_CONNECTIONS = 256
WEBSOCKET_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
_connection_slots = threading.BoundedSemaphore(MAX_CONNECTIONS)


def get_header(headers, key):
    for line in headers.split("\r\n"):
        name, separator, value = line.partition(":")
        if separator and name.strip().lower() == key.lower():
            return value.strip()
    return ""


def build_response(headers):
    response = ("HTTP/1.1 101 Switching Protocols\r\n"
                "Upgrade: websocket\r\nConnection: upgrade\r\n")
    key = get_header(headers, "Sec-WebSocket-Key")
    if key:
        # SHA-1 is required by the handshake, not used for passwords.
        digest = hashlib.sha1((key + WEBSOCKET_GUID).encode("latin-1")).digest()
        response += "Sec-WebSocket-Accept: " + base64.b64encode(digest).decode("ascii") + "\r\n"
    return (response + "\r\n").encode("ascii")


def read_handshake(client):
    deadline = time.monotonic() + HANDSHAKE_TIMEOUT
    request = bytearray()
    while True:
        marker = request.find(b"\r\n\r\n")
        if marker >= 0:
            end = marker + 4
            if end > MAX_HEADER_BYTES or request[:marker].count(b"\r\n") + 1 > MAX_HEADER_LINES:
                raise ValueError("Handshake exceeds header limit")
            # Never discard SSH bytes coalesced with the final HTTP segment.
            return bytes(request[:end]).decode("latin-1"), bytes(request[end:])
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError("Handshake deadline exceeded")
        if len(request) >= MAX_HEADER_BYTES:
            raise ValueError("Handshake exceeds byte limit")
        client.settimeout(remaining)
        chunk = client.recv(min(BUFFER_SIZE, MAX_HEADER_BYTES - len(request)))
        if not chunk:
            raise ConnectionError("Client disconnected during handshake")
        request.extend(chunk)


def parse_target(headers):
    hostport = get_header(headers, "X-Real-Host")
    if not hostport:
        return DEFAULT_TARGET
    host, separator, port = hostport.rpartition(":")
    if not separator or host not in ("127.0.0.1", "localhost") or port != "109":
        return None
    # Accept localhost as an alias without performing a hostname lookup.
    return DEFAULT_TARGET


def relay(client, target, initial=b""):
    # A single worker multiplexes both directions. Bounded output buffers
    # apply backpressure; select bounds writes as well as reads. Activity
    # in either direction refreshes the common idle deadline.
    client.setblocking(False)
    target.setblocking(False)
    peers = {client: target, target: client}
    pending = {client: bytearray(), target: bytearray(initial)}
    read_open = {client: True, target: True}
    write_closed = {client: False, target: False}
    last_activity = time.monotonic()
    recv_wants_write = set()
    send_wants_read = set()
    send_payloads = {}
    while True:
        for source, destination in peers.items():
            if not read_open[source] and not pending[destination] and not write_closed[destination]:
                if isinstance(destination, ssl.SSLSocket):
                    # TLS close_notify closes the stream; SSLSocket.shutdown
                    # would discard its TLS state and expose raw ciphertext.
                    return
                destination.shutdown(socket.SHUT_WR)
                write_closed[destination] = True
        readers = [source for source, destination in peers.items()
                   if read_open[source] and len(pending[destination]) < BUFFER_SIZE]
        senders = [destination for destination in peers if pending[destination]]
        poll_read = list(set([s for s in readers if s not in recv_wants_write] +
                             [s for s in senders if s in send_wants_read]))
        writers = list(set([s for s in senders if s not in send_wants_read] +
                           [s for s in readers if s in recv_wants_write]))
        if not readers and not senders:
            return
        remaining = IDLE_TIMEOUT - (time.monotonic() - last_activity)
        if remaining <= 0:
            raise TimeoutError("Tunnel idle deadline exceeded")
        try:
            buffered = [s for s in readers if isinstance(s, ssl.SSLSocket) and s.pending()]
            readable, writable, exceptional = select.select(poll_read, writers, list(peers), 0 if buffered else remaining)
            readable = list(set(readable + buffered))
        except InterruptedError:
            continue
        if exceptional:
            raise OSError("Tunnel socket error")
        ready_read = [s for s in readers if s in readable or (s in recv_wants_write and s in writable)]
        ready_write = [s for s in senders if s in writable or (s in send_wants_read and s in readable)]
        for source in ready_read:
            destination = peers[source]
            try:
                chunk = source.recv(BUFFER_SIZE - len(pending[destination]))
            except ssl.SSLWantWriteError:
                recv_wants_write.add(source)
                continue
            except (BlockingIOError, InterruptedError, ssl.SSLWantReadError):
                recv_wants_write.discard(source)
                continue
            recv_wants_write.discard(source)
            if chunk:
                pending[destination].extend(chunk)
                last_activity = time.monotonic()
            else:
                read_open[source] = False
        for destination in ready_write:
            try:
                # TLS WANT retries must use the same immutable payload,
                # even if reads append more bytes to the pending buffer.
                payload = send_payloads.setdefault(destination, bytes(pending[destination]))
                sent = destination.send(payload)
            except ssl.SSLWantReadError:
                send_wants_read.add(destination)
                continue
            except (BlockingIOError, InterruptedError, ssl.SSLWantWriteError):
                send_wants_read.discard(destination)
                continue
            send_wants_read.discard(destination)
            send_payloads.pop(destination, None)
            if sent == 0:
                raise ConnectionError("Tunnel peer closed during write")
            del pending[destination][:sent]
            last_activity = time.monotonic()


def handle(client, tls_context=None):
    try:
        if tls_context is not None:
            client.settimeout(HANDSHAKE_TIMEOUT)
            client = tls_context.wrap_socket(client, server_side=True)
        headers, initial = read_handshake(client)
        target_addr = parse_target(headers)
        if target_addr is None:
            client.sendall(b"HTTP/1.1 403 Forbidden\r\n\r\n")
            return
        with socket.create_connection(target_addr, timeout=CONNECT_TIMEOUT) as target:
            client.settimeout(CONNECT_TIMEOUT)
            client.sendall(build_response(headers))
            relay(client, target, initial)
    except (OSError, ValueError):
        pass
    finally:
        try:
            client.close()
        finally:
            _connection_slots.release()


def start_client(client, tls_context=None):
    # Acquire BEFORE starting a thread; rejection must not spawn workers.
    if not _connection_slots.acquire(blocking=False):
        try:
            client.settimeout(1)
            if tls_context is None:
                client.sendall(b"HTTP/1.1 503 Service Unavailable\r\n\r\n")
        except OSError:
            pass
        finally:
            client.close()
        return None
    try:
        worker = threading.Thread(target=handle, args=(client, tls_context), daemon=True)
        worker.start()
    except RuntimeError:
        # Resource exhaustion must not terminate the listener or leak a slot.
        try:
            client.close()
        finally:
            _connection_slots.release()
        return None
    return worker


def tls_server_context(certificate, key):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.set_alpn_protocols(["http/1.1"])
    context.load_cert_chain(certificate, key)
    return context


def main():
    parser = argparse.ArgumentParser(description="SSH WSS (TLS) upgrade tunnel")
    parser.add_argument("--listen", default=LISTEN_ADDR)
    parser.add_argument("--port", type=int, default=LISTEN_PORT)
    parser.add_argument("--cert", default="/etc/xray/cert.crt")
    parser.add_argument("--key", default="/etc/xray/private.key")
    args = parser.parse_args()
    context = tls_server_context(args.cert, args.key)
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as server:
        server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        server.bind((args.listen, args.port))
        server.listen(128)
        print("SSH WSS (TLS) upgrade tunnel listening on %s:%d" % (args.listen, args.port), flush=True)
        while True:
            client, _ = server.accept()
            start_client(client, context)


if __name__ == "__main__":
    main()
