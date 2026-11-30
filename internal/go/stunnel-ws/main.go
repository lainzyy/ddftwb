// Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
// AutoVPN-Pro - internal/go/stunnel-ws/main.go
// SSH SSL WebSocket service: listens on 0.0.0.0:2096 (Nginx
// terminates TLS on 443 and proxies here). The X-Real-Host header
// selects the backend, loopback only (default 127.0.0.1:109).
// Minimal HTTP 101 upgrade tunnel — NOT RFC 6455 WebSocket framing.
package main

import (
	"bufio"
	"fmt"
	"io"
	"log"
	"net"
	"strings"
)

const (
	ListenAddr  = "0.0.0.0:2096"
	DefaultHost = "127.0.0.1:109"
)

var Response = []byte(
	"HTTP/1.1 101 Switching Protocols\r\n" +
		"Content-Length: 104857600000\r\n" +
		"\r\n",
)

func main() {
	ln, err := net.Listen("tcp", ListenAddr)
	if err != nil {
		log.Fatal(err)
	}
	log.Printf("SSH WSS listening on %s", ListenAddr)
	for {
		conn, err := ln.Accept()
		if err != nil {
			continue
		}
		go handle(conn)
	}
}

func handle(client net.Conn) {
	defer client.Close()
	reader := bufio.NewReader(client)
	var headers []string
	for {
		line, err := reader.ReadString('\n')
		if err != nil {
			return
		}
		headers = append(headers, line)
		if line == "\r\n" {
			break
		}
	}
	hostPort := getHeader(strings.Join(headers, ""), "X-Real-Host")
	if hostPort == "" {
		hostPort = DefaultHost
	}
	if !strings.HasPrefix(hostPort, "127.0.0.1") && !strings.HasPrefix(hostPort, "localhost") {
		client.Write([]byte("HTTP/1.1 403 Forbidden\r\n\r\n"))
		return
	}
	target, err := net.Dial("tcp", hostPort)
	if err != nil {
		return
	}
	defer target.Close()
	if _, err := client.Write(Response); err != nil {
		return
	}
	go func() {
		_, _ = io.Copy(target, reader)
		if tcp, ok := target.(*net.TCPConn); ok {
			_ = tcp.CloseWrite()
		}
	}()
	_, _ = io.Copy(client, target)
}

func getHeader(raw string, key string) string {
	for _, line := range strings.Split(raw, "\r\n") {
		if strings.HasPrefix(strings.ToLower(line), strings.ToLower(key)+":") {
			parts := strings.SplitN(line, ":", 2)
			if len(parts) != 2 {
				return ""
			}
			return strings.TrimSpace(parts[1])
		}
	}
	return ""
}

func init() {
	fmt.Println("")
	fmt.Println("AutoVPN-Pro Go WS Stunnel")
	fmt.Println("Listening:", ListenAddr)
	fmt.Println("")
}
