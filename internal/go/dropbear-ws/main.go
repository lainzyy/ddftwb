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
	"bufio"
	"bytes"
	"crypto/sha1"
	"encoding/base64"
	"io"
	"log"
	"net"
	"strings"
	"time"
)

const (
	ListenAddr = "0.0.0.0:2082"
	TargetAddr = "127.0.0.1:109"
	BufLen     = 4096 * 4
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
	select {
	case connSlots <- struct{}{}:
		defer func() { <-connSlots }()
	default:
		_, _ = client.Write([]byte("HTTP/1.1 503 Service Unavailable\r\n\r\n"))
		return
	}
	client = &idleConn{Conn: client, timeout: IdleTimeout}
	// Read the request headers until the blank line. The request
	// can arrive in several TCP segments — a single Read() used to
	// forward the leftover header bytes to Dropbear as SSH protocol
	// bytes (breaking the handshake) and a Sec-WebSocket-Key in a
	// later segment was missed. The bufio.Reader is kept for the
	// relay so any bytes already buffered are not lost.
	reader := bufio.NewReader(client)
	var req bytes.Buffer
	for {
		line, err := reader.ReadString('\n')
		if err != nil {
			// A normal client disconnect is io.EOF — not an error
			// worth spamming the journal with on every connection.
			if err != io.EOF {
				log.Printf("read error: %v", err)
			}
			return
		}
		req.WriteString(line)
		if req.Len() > 65536 {
			return
		}
		if line == "\r\n" {
			break
		}
	}
	target, err := net.Dial("tcp", TargetAddr)
	if err != nil {
		log.Printf("target connect error: %v", err)
		return
	}
	defer target.Close()
	target = &idleConn{Conn: target, timeout: IdleTimeout}
	if _, err := client.Write(buildResponse(req.Bytes())); err != nil {
		log.Printf("response write error: %v", err)
		return
	}
	go func() {
		if _, err := io.Copy(target, reader); err != nil {
			log.Printf("client->target error: %v", err)
		}
		if cw, ok := target.(interface{ CloseWrite() error }); ok {
			_ = cw.CloseWrite()
		}
	}()
	if _, err := io.Copy(client, target); err != nil {
		log.Printf("target->client error: %v", err)
	}
}
