#!/usr/bin/env python3
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - sshws/ws-dropbear.py
#  SSH WebSocket service on port 2082 -> Dropbear 127.0.0.1:109.
#
#  Transport note: this implements a minimal HTTP 101 upgrade
#  tunnel (the kind injector-style clients expect). It does NOT
#  implement RFC 6455 WebSocket framing.
# ==========================================================
import socket
import threading

LISTEN_ADDR = "0.0.0.0"
LISTEN_PORT = 2082
TARGET_ADDR = ("127.0.0.1", 109)
BUFFER_SIZE = 16384
RESPONSE = b"HTTP/1.1 101 Switching Protocols\r\nContent-Length: 104857600000\r\n\r\n"
# Idle timeout + connection cap: without them an idle or half-open
# connection is held forever and a connection flood exhausts
# threads/memory. The socket timeout is per-operation (an active
# connection is never cut); the semaphore caps concurrent tunnels.
IDLE_TIMEOUT = 300  # seconds
MAX_CONNECTIONS = 256
_connection_slots = threading.Semaphore(MAX_CONNECTIONS)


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


def handle(client):
    if not _connection_slots.acquire(blocking=False):
        try:
            client.sendall(b"HTTP/1.1 503 Service Unavailable\r\n\r\n")
        except OSError:
            pass
        try:
            client.close()
        except OSError:
            pass
        return
    try:
        client.settimeout(IDLE_TIMEOUT)
        request = b""
        while b"\r\n\r\n" not in request:
            chunk = client.recv(BUFFER_SIZE)
            if not chunk:
                return
            request += chunk
            if len(request) > 65536:
                return
        target = socket.create_connection(TARGET_ADDR, timeout=10)
        target.settimeout(IDLE_TIMEOUT)
        client.sendall(RESPONSE)
        t = threading.Thread(target=relay, args=(client, target), daemon=True)
        t.start()
        relay(target, client)
        t.join(timeout=2)
    except OSError:
        pass
    finally:
        _connection_slots.release()
        try:
            client.close()
        except OSError:
            pass


def main():
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind((LISTEN_ADDR, LISTEN_PORT))
    server.listen(128)
    print("SSH WS listening on %s:%d -> %s:%d" % (LISTEN_ADDR, LISTEN_PORT, TARGET_ADDR[0], TARGET_ADDR[1]), flush=True)
    while True:
        client, _ = server.accept()
        threading.Thread(target=handle, args=(client,), daemon=True).start()


if __name__ == "__main__":
    main()
