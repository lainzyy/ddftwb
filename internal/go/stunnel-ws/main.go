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
	"time"
)

const (
	ListenAddr  = "0.0.0.0:2096"
	DefaultHost = "127.0.0.1:109"
	// MaxHeaderBytes / MaxHeaderLines cap the handshake a client
	// may send: without a cap a client can stream header lines
	// indefinitely (same 64 KB ceiling as the Python WS proxies).
	MaxHeaderBytes = 64 * 1024
	MaxHeaderLines = 100
	// RFC 6455 magic GUID for the Sec-WebSocket-Accept computation.
	WebSocketGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
	// Idle timeout + connection cap: without them an idle or
	// half-open connection is held forever and a connection flood
	// exhausts goroutines/memory. The deadline is per-read (an
	// active connection is never cut).
	IdleTimeout    = 5 * time.Minute
	MaxConnections = 256
)

// connSlots caps concurrent tunnels; a connection past the cap gets
// a 503 instead of a goroutine.
var connSlots = make(chan struct{}, MaxConnections)

// idleConn resets the read deadline on every Read, so an idle
// connection times out while an active one is never cut.
type idleConn struct {
	net.Conn
	timeout time.Duration
}

func (c *idleConn) Read(b []byte) (int, error) {
	_ = c.Conn.SetReadDeadline(time.Now().Add(c.timeout))
	return c.Conn.Read(b)
}

// CloseWrite delegates to the underlying TCP connection so the
// half-close in handle() keeps working through the wrapper.
func (c *idleConn) CloseWrite() error {
	if tcp, ok := c.Conn.(*net.TCPConn); ok {
		return tcp.CloseWrite()
	}
	return nil
}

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
	select {
	case connSlots <- struct{}{}:
		defer func() { <-connSlots }()
	default:
		_, _ = client.Write([]byte("HTTP/1.1 503 Service Unavailable\r\n\r\n"))
		return
	}
	client = &idleConn{Conn: client, timeout: IdleTimeout}
	reader := bufio.NewReader(client)
	var headers []string
	// Read the handshake line by line with ReadLine (not
	// ReadString, which buffers a newline-less line without
	// bound): cap both the line count and the total bytes.
	total := 0
	var cur []byte
	for {
		frag, isPrefix, err := reader.ReadLine()
		if err != nil {
			return
		}
		total += len(frag) + 1
		if total > MaxHeaderBytes || len(headers) >= MaxHeaderLines {
			return
		}
		cur = append(cur, frag...)
		if isPrefix {
			continue
		}
		if len(cur) == 0 {
			break // blank line: end of headers
		}
		headers = append(headers, string(cur)+"\r\n")
		cur = cur[:0]
	}
	hostPort := getHeader(strings.Join(headers, ""), "X-Real-Host")
	if hostPort == "" {
		hostPort = DefaultHost
	}
	// v2.52: the old check was a prefix match (HasPrefix "127.0.0.1"),
	// which accepted "127.0.0.1.evil.com:443" (resolves via DNS to an
	// attacker host) and any loopback port — the panel (18080), the
	// unauthenticated Xray SOCKS (10808), the Xray API (10085). This
	// service binds 0.0.0.0:2096 and is directly reachable, so the
	// header was an unauthenticated tunnel to the whole loopback.
	// Parse it and allow exactly one backend: Dropbear on 127.0.0.1:109.
	host, port, err := net.SplitHostPort(hostPort)
	if err != nil || (host != "127.0.0.1" && host != "localhost") || port != "109" {
		client.Write([]byte("HTTP/1.1 403 Forbidden\r\n\r\n"))
		return
	}
	target, err := net.Dial("tcp", hostPort)
	if err != nil {
		return
	}
	defer target.Close()
	target = &idleConn{Conn: target, timeout: IdleTimeout}
	if _, err := client.Write(buildResponse(headers)); err != nil {
		return
	}
	go func() {
		_, _ = io.Copy(target, reader)
		if cw, ok := target.(interface{ CloseWrite() error }); ok {
			_ = cw.CloseWrite()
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
