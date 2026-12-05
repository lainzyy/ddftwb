#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - tools/check-port.sh — check whether a port is free.
# Usage: check-port.sh <port> [tcp|udp]
port="$1"; proto="${2:-tcp}"
[[ "$port" =~ ^[0-9]+$ ]] || { echo "Usage: check-port.sh <port> [tcp|udp]"; exit 1; }
case "$proto" in
    tcp|udp) ;;
    *) echo "Usage: check-port.sh <port> [tcp|udp]"; echo "Unknown protocol: '$proto' (expected tcp or udp)."; exit 1 ;;
esac
if ss -ltnp 2>/dev/null | grep -q ":$port " && [[ "$proto" == "tcp" ]]; then
    echo "Port $port/tcp is IN USE."
    ss -ltnp 2>/dev/null | grep ":$port "
    exit 1
elif ss -lunp 2>/dev/null | grep -q ":$port " && [[ "$proto" == "udp" ]]; then
    echo "Port $port/udp is IN USE."
    ss -lunp 2>/dev/null | grep ":$port "
    exit 1
else
    echo "Port $port/$proto is free."
    exit 0
fi
