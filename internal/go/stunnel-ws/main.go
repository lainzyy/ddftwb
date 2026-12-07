// 2026//ddftwb
// HTTP 101 upgrade tunnel to Dropbear. This deliberately relays raw SSH
// bytes after the upgrade; it does not implement RFC 6455 frame encoding.
package main

import (
	"bufio"
	"crypto/sha1"
	"crypto/tls"
	"encoding/base64"
	"errors"
	"flag"
	"io"
	"log"
	"net"
	"strings"
	"sync"
	"time"
)

const (
	ListenAddr       = "0.0.0.0:2096"
	DefaultHost      = "127.0.0.1:109"
	MaxHeaderBytes   = 64 * 1024
	MaxHeaderLines   = 100
	WebSocketGUID    = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
	HandshakeTimeout = 10 * time.Second
	ConnectTimeout   = 10 * time.Second
	IdleTimeout      = time.Hour
	MaxConnections   = 256
)

var connSlots = make(chan struct{}, MaxConnections)

// Successful traffic in either direction refreshes BOTH socket deadlines.
// A quiet upload must not terminate an otherwise active download.
type idleConn struct {
	net.Conn
	touch func()
}

func (c *idleConn) Read(b []byte) (int, error) {
	n, err := c.Conn.Read(b)
	if n > 0 && c.touch != nil {
		c.touch()
	}
	return n, err
}

func (c *idleConn) Write(b []byte) (int, error) {
	n, err := c.Conn.Write(b)
	if n > 0 && c.touch != nil {
		c.touch()
	}
	return n, err
}

func (c *idleConn) CloseWrite() error {
	if cw, ok := c.Conn.(interface{ CloseWrite() error }); ok {
		return cw.CloseWrite()
	}
	return nil
}

func websocketAccept(key string) string {
	// SHA-1 is mandated by the upgrade handshake, not used for passwords.
	sum := sha1.Sum([]byte(strings.TrimSpace(key) + WebSocketGUID))
	return base64.StdEncoding.EncodeToString(sum[:])
}

func getHeader(headers []string, key string) string {
	for _, line := range headers {
		if name, value, ok := strings.Cut(line, ":"); ok && strings.EqualFold(strings.TrimSpace(name), key) {
			return strings.TrimSpace(value)
		}
	}
	return ""
}

func buildResponse(headers []string) []byte {
	response := "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: upgrade\r\n"
	if key := getHeader(headers, "Sec-WebSocket-Key"); key != "" {
		response += "Sec-WebSocket-Accept: " + websocketAccept(key) + "\r\n"
	}
	return []byte(response + "\r\n")
}

// ReadSlice bounds allocations even if the peer never sends a newline.
// Keep reader for the relay: it may already contain the first SSH bytes.
func readHeaders(reader *bufio.Reader) ([]string, error) {
	var headers []string
	var line []byte
	total := 0
	for {
		fragment, err := reader.ReadSlice('\n')
		total += len(fragment)
		if total > MaxHeaderBytes {
			return nil, errors.New("handshake exceeds byte limit")
		}
		line = append(line, fragment...)
		if err == bufio.ErrBufferFull {
			continue
		}
		if err != nil {
			return nil, err
		}
		if string(line) == "\r\n" || string(line) == "\n" {
			return headers, nil
		}
		if len(headers) >= MaxHeaderLines {
			return nil, errors.New("handshake exceeds line limit")
		}
		headers = append(headers, string(line))
		line = line[:0]
	}
}

func startClient(client net.Conn) {
	// Reserve capacity BEFORE creating a goroutine. Even rejected writes
	// are bounded, so overload cannot accumulate blocked workers.
	select {
	case connSlots <- struct{}{}:
		go func() {
			defer func() { <-connSlots }()
			handle(client)
		}()
	default:
		_ = client.SetWriteDeadline(time.Now().Add(time.Second))
		_, _ = client.Write([]byte("HTTP/1.1 503 Service Unavailable\r\n\r\n"))
		_ = client.Close()
	}
}

func handle(client net.Conn) {
	handleTunnel(client, DefaultHost, HandshakeTimeout, IdleTimeout)
}

func handleTunnel(rawClient net.Conn, targetAddr string, handshakeTimeout, idleTimeout time.Duration) {
	defer rawClient.Close()
	client := &idleConn{Conn: rawClient}
	// Absolute deadline: trickling header bytes cannot extend the handshake.
	_ = client.SetDeadline(time.Now().Add(handshakeTimeout))
	reader := bufio.NewReader(client)
	headers, err := readHeaders(reader)
	if err != nil {
		return
	}

	if value := getHeader(headers, "X-Real-Host"); value != "" {
		host, port, err := net.SplitHostPort(value)
		if err != nil || (host != "127.0.0.1" && host != "localhost") || port != "109" {
			_, _ = client.Write([]byte("HTTP/1.1 403 Forbidden\r\n\r\n"))
			return
		}
	}
	// The accepted localhost alias still dials the fixed IPv4 loopback.
	// It must never trigger DNS or select a different local service.

	rawTarget, err := net.DialTimeout("tcp", targetAddr, ConnectTimeout)
	if err != nil {
		return
	}
	defer rawTarget.Close()
	if _, err := client.Write(buildResponse(headers)); err != nil {
		return
	}

	var deadlineMu sync.Mutex
	touch := func() {
		deadlineMu.Lock()
		defer deadlineMu.Unlock()
		deadline := time.Now().Add(idleTimeout)
		_ = rawClient.SetDeadline(deadline)
		_ = rawTarget.SetDeadline(deadline)
	}
	client.touch = touch
	target := &idleConn{Conn: rawTarget, touch: touch}
	touch()

	copyStream := func(dst *idleConn, src io.Reader) {
		if _, err := io.Copy(dst, src); err != nil {
			// Interrupt the opposite copy on errors or idle expiry.
			_ = rawClient.Close()
			_ = rawTarget.Close()
			return
		}
		_ = dst.CloseWrite()
	}
	done := make(chan struct{})
	go func() {
		defer close(done)
		copyStream(target, reader)
	}()
	copyStream(client, target)
	// Preserve half-close in both directions and release the worker only
	// after both copies finish; shared deadlines bound inactive peers.
	<-done
}

func tlsListener(address, certificate, key string) (net.Listener, error) {
	pair, err := tls.LoadX509KeyPair(certificate, key)
	if err != nil {
		return nil, err
	}
	return tls.Listen("tcp", address, &tls.Config{
		MinVersion:   tls.VersionTLS12,
		Certificates: []tls.Certificate{pair},
		NextProtos:   []string{"http/1.1"},
	})
}

func main() {
	address := flag.String("listen", ListenAddr, "WSS listen address")
	certificate := flag.String("cert", "/etc/xray/cert.crt", "TLS certificate chain")
	key := flag.String("key", "/etc/xray/private.key", "TLS private key")
	flag.Parse()
	listener, err := tlsListener(*address, *certificate, *key)
	if err != nil {
		log.Fatal(err)
	}
	defer listener.Close()
	log.Printf("SSH WSS (TLS) upgrade tunnel listening on %s", *address)
	for {
		client, err := listener.Accept()
		if err != nil {
			if errors.Is(err, net.ErrClosed) {
				return
			}
			log.Printf("accept error: %v", err)
			time.Sleep(50 * time.Millisecond)
			continue
		}
		startClient(client)
	}
}
