// Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
// AutoVPN-Pro - internal/go/stunnel-ws/main.go
// SSH SSL WebSocket service: listens on 0.0.0.0:2096 (Nginx
// terminates TLS on 443 and proxies here). The X-Real-Host header
// selects the backend, loopback only (default 127.0.0.1:109).
// Minimal HTTP 101 upgrade tunnel — NOT RFC 6455 WebSocket framing.
package main

import (
	"bufio"
	"crypto/sha1"
	"encoding/base64"
	"fmt"
	"io"
	"log"
	"net"
	"strings"
)

const (
	ListenAddr  = "0.0.0.0:2096"
	DefaultHost = "127.0.0.1:109"
	// RFC 6455 magic GUID for the Sec-WebSocket-Accept computation.
	WebSocketGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
)

// websocketAccept computes the Sec-WebSocket-Accept value for a
// Sec-WebSocket-Key, per RFC 6455.
func websocketAccept(key string) string {
	h := sha1.New()
	h.Write([]byte(strings.TrimSpace(key) + WebSocketGUID))
	return base64.StdEncoding.EncodeToString(h.Sum(nil))
}

// buildResponse returns a standards-compliant 101 WebSocket upgrade
// response for the given handshake headers. The proper 101 matters:
// the old bare "101" with only a Content-Length was rejected by
// HAProxy's HTTP parser with 502 (nginx tolerated it, HAProxy does
// not). If no Sec-WebSocket-Key is present, the Accept line is
// omitted but Upgrade/Connection are still sent.
func buildResponse(headers []string) []byte {
	var b strings.Builder
	b.WriteString("HTTP/1.1 101 Switching Protocols\r\n")
	b.WriteString("Upgrade: websocket\r\n")
	b.WriteString("Connection: upgrade\r\n")
	for _, line := range headers {
		if i := strings.Index(line, ":"); i > 0 && strings.EqualFold(strings.TrimSpace(line[:i]), "Sec-WebSocket-Key") {
			b.WriteString("Sec-WebSocket-Accept: " + websocketAccept(line[i+1:]) + "\r\n")
			break
		}
	}
	b.WriteString("\r\n")
	return []byte(b.String())
}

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
	if _, err := client.Write(buildResponse(headers)); err != nil {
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
