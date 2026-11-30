// Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
// AutoVPN-Pro - internal/go/dropbear-ws/main.go
// SSH WebSocket service: listens on 0.0.0.0:2082, answers the first
// HTTP request with a standards-compliant "101 Switching Protocols"
// WebSocket upgrade response (Upgrade, Connection and
// Sec-WebSocket-Accept headers, per RFC 6455) and relays the raw
// stream to Dropbear on 127.0.0.1:109. The proper 101 matters:
// the old bare "101" with only a Content-Length was rejected by
// HAProxy's HTTP parser with 502 (nginx tolerated it, HAProxy does
// not), so the SSH WS path through the HAProxy front door was dead.
package main

import (
	"bytes"
	"crypto/sha1"
	"encoding/base64"
	"io"
	"log"
	"net"
	"strings"
)

const (
	ListenAddr = "0.0.0.0:2082"
	TargetAddr = "127.0.0.1:109"
	BufLen     = 4096 * 4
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

// buildResponse parses the client's handshake for its
// Sec-WebSocket-Key and returns a standards-compliant 101 response.
// If no key is present (non-WebSocket tunnel clients), the Upgrade
// and Connection headers are still sent; the Accept line is omitted.
func buildResponse(req []byte) []byte {
	var b bytes.Buffer
	b.WriteString("HTTP/1.1 101 Switching Protocols\r\n")
	b.WriteString("Upgrade: websocket\r\n")
	b.WriteString("Connection: upgrade\r\n")
	for _, line := range strings.Split(string(req), "\r\n") {
		if i := strings.Index(line, ":"); i > 0 && strings.EqualFold(strings.TrimSpace(line[:i]), "Sec-WebSocket-Key") {
			b.WriteString("Sec-WebSocket-Accept: " + websocketAccept(line[i+1:]) + "\r\n")
			break
		}
	}
	b.WriteString("\r\n")
	return b.Bytes()
}

func main() {
	ln, err := net.Listen("tcp", ListenAddr)
	if err != nil {
		log.Fatalf("listen error: %v", err)
	}
	log.Printf("SSH WS listening on %s -> %s", ListenAddr, TargetAddr)
	for {
		conn, err := ln.Accept()
		if err != nil {
			log.Printf("accept error: %v", err)
			continue
		}
		go handle(conn)
	}
}

func handle(client net.Conn) {
	defer client.Close()
	buf := make([]byte, BufLen)
	n, err := client.Read(buf)
	if err != nil {
		log.Printf("read error: %v", err)
		return
	}
	target, err := net.Dial("tcp", TargetAddr)
	if err != nil {
		log.Printf("target connect error: %v", err)
		return
	}
	defer target.Close()
	if _, err := client.Write(buildResponse(buf[:n])); err != nil {
		log.Printf("response write error: %v", err)
		return
	}
	go func() {
		if _, err := io.Copy(target, client); err != nil {
			log.Printf("client->target error: %v", err)
		}
		if tcp, ok := target.(*net.TCPConn); ok {
			_ = tcp.CloseWrite()
		}
	}()
	if _, err := io.Copy(client, target); err != nil {
		log.Printf("target->client error: %v", err)
	}
}
