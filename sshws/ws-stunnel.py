#!/usr/bin/env python3
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - sshws/ws-stunnel.py
#  SSH SSL WebSocket service on port 2096. Nginx terminates TLS
#  on 443 and proxies here. The X-Real-Host header selects the
#  backend (loopback only, default 127.0.0.1:109).
#
#  Transport note: minimal HTTP 101 upgrade tunnel, NOT RFC 6455.
# ==========================================================
import socket
import threading

LISTEN_ADDR = "0.0.0.0"
LISTEN_PORT = 2096
DEFAULT_TARGET = ("127.0.0.1", 109)
BUFFER_SIZE = 16384
RESPONSE = b"HTTP/1.1 101 Switching Protocols\r\nContent-Length: 104857600000\r\n\r\n"


def relay(source, target):
    try:
        while True:
            data = source.recv(BUFFER_SIZE)
            if not data:
                break
            target.sendall(data)
    except OSError:
        pass
    finally:
        try:
            target.shutdown(socket.SHUT_WR)
        except OSError:
            pass


def parse_target(headers):
    for line in headers.split("\r\n"):
        if line.lower().startswith("x-real-host:"):
            hostport = line.split(":", 1)[1].strip()
            if ":" in hostport:
                host, port = hostport.rsplit(":", 1)
                if host in ("127.0.0.1", "localhost") and port.isdigit():
                    return (host, int(port))
            return None
    return DEFAULT_TARGET


def handle(client):
    try:
        request = b""
        while b"\r\n\r\n" not in request:
            chunk = client.recv(BUFFER_SIZE)
            if not chunk:
                return
            request += chunk
            if len(request) > 65536:
                return
        target_addr = parse_target(request.decode("utf-8", "ignore"))
        if target_addr is None:
            client.sendall(b"HTTP/1.1 403 Forbidden\r\n\r\n")
            return
        target = socket.create_connection(target_addr, timeout=10)
        client.sendall(RESPONSE)
        t = threading.Thread(target=relay, args=(client, target), daemon=True)
        t.start()
        relay(target, client)
        t.join(timeout=2)
    except OSError:
        pass
    finally:
        try:
            client.close()
        except OSError:
            pass


def main():
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind((LISTEN_ADDR, LISTEN_PORT))
    server.listen(128)
    print("SSH WSS listening on %s:%d" % (LISTEN_ADDR, LISTEN_PORT), flush=True)
    while True:
        client, _ = server.accept()
        threading.Thread(target=handle, args=(client,), daemon=True).start()


if __name__ == "__main__":
    main()
