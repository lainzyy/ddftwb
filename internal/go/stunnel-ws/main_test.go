// 2026//ddftwb
package main

import (
	"bufio"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"fmt"
	"io"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func tcpPair(t *testing.T) (*net.TCPConn, *net.TCPConn) {
	t.Helper()
	listener, err := net.ListenTCP("tcp", &net.TCPAddr{IP: net.ParseIP("127.0.0.1")})
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	client, err := net.DialTCP("tcp", nil, listener.Addr().(*net.TCPAddr))
	if err != nil {
		t.Fatal(err)
	}
	server, err := listener.AcceptTCP()
	if err != nil {
		client.Close()
		t.Fatal(err)
	}
	t.Cleanup(func() { client.Close(); server.Close() })
	_ = client.SetDeadline(time.Now().Add(3 * time.Second))
	return client, server
}

func backend(t *testing.T, serve func(*net.TCPConn) error) (string, <-chan error) {
	t.Helper()
	listener, err := net.ListenTCP("tcp", &net.TCPAddr{IP: net.ParseIP("127.0.0.1")})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	result := make(chan error, 1)
	go func() {
		conn, err := listener.AcceptTCP()
		if err != nil {
			result <- err
			return
		}
		defer conn.Close()
		_ = conn.SetDeadline(time.Now().Add(3 * time.Second))
		result <- serve(conn)
	}()
	return listener.Addr().String(), result
}

func waitBackend(t *testing.T, result <-chan error) {
	t.Helper()
	select {
	case err := <-result:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("backend did not finish")
	}
}

func launch(t *testing.T, server net.Conn, addr string, handshake, idle time.Duration) <-chan struct{} {
	t.Helper()
	done := make(chan struct{})
	go func() { defer close(done); handleTunnel(server, addr, handshake, idle) }()
	return done
}

func waitTunnel(t *testing.T, done <-chan struct{}) {
	t.Helper()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("relay goroutine leaked")
	}
}

func upgradedReader(t *testing.T, client net.Conn) *bufio.Reader {
	t.Helper()
	reader := bufio.NewReader(client)
	headers, err := readHeaders(reader)
	if err != nil {
		t.Fatal(err)
	}
	if len(headers) == 0 || !strings.Contains(headers[0], "101 Switching Protocols") {
		t.Fatalf("unexpected handshake: %q", headers)
	}
	return reader
}

func TestResponseHandshake(t *testing.T) {
	response := string(buildResponse([]string{"sEc-WeBsOcKeT-kEy: dGhlIHNhbXBsZSBub25jZQ==\r\n"}))
	for _, expected := range []string{"HTTP/1.1 101 Switching Protocols\r\n", "Upgrade: websocket\r\n", "Connection: upgrade\r\n", "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n"} {
		if !strings.Contains(response, expected) {
			t.Fatalf("missing %q in %q", expected, response)
		}
	}
	if strings.Contains(response, "Content-Length") {
		t.Fatal("an upgrade response must not advertise a body length")
	}
}

func TestHeaderLimits(t *testing.T) {
	for name, request := range map[string]string{
		"no-newline":     strings.Repeat("x", MaxHeaderBytes+1),
		"large-line":     "GET / HTTP/1.1\r\nX: " + strings.Repeat("x", MaxHeaderBytes) + "\r\n\r\n",
		"too-many-lines": "GET / HTTP/1.1\r\n" + strings.Repeat("X: y\r\n", MaxHeaderLines) + "\r\n",
		"truncated":      "GET / HTTP/1.1\r\n",
	} {
		t.Run(name, func(t *testing.T) {
			if _, err := readHeaders(bufio.NewReader(strings.NewReader(request))); err == nil {
				t.Fatal("invalid header accepted")
			}
		})
	}
	prefix := "GET / HTTP/1.1\r\nX: "
	request := prefix + strings.Repeat("x", MaxHeaderBytes-len(prefix)-4) + "\r\n\r\n"
	if _, err := readHeaders(bufio.NewReader(strings.NewReader(request))); err != nil {
		t.Fatalf("exact byte limit rejected: %v", err)
	}
}

func TestBufferedPayloadPreserved(t *testing.T) {
	reader := bufio.NewReaderSize(strings.NewReader("GET / HTTP/1.1\r\nHost: example\r\n\r\nearly-ssh"), 16)
	if _, err := readHeaders(reader); err != nil {
		t.Fatal(err)
	}
	payload, err := io.ReadAll(reader)
	if err != nil || string(payload) != "early-ssh" {
		t.Fatalf("buffered payload lost: %q %v", payload, err)
	}
}

func TestCoalescedPayloadAndClientHalfClose(t *testing.T) {
	addr, result := backend(t, func(conn *net.TCPConn) error {
		data, err := io.ReadAll(conn)
		if err != nil {
			return err
		}
		if string(data) != "early-late" {
			return fmt.Errorf("payload lost: %q", data)
		}
		_, err = conn.Write([]byte("reply:" + string(data)))
		return err
	})
	client, server := tcpPair(t)
	done := launch(t, server, addr, time.Second, time.Second)
	if _, err := client.Write([]byte("GET / HTTP/1.1\r\nHost: example\r\n\r\nearly-")); err != nil {
		t.Fatal(err)
	}
	reader := upgradedReader(t, client)
	if _, err := client.Write([]byte("late")); err != nil {
		t.Fatal(err)
	}
	if err := client.CloseWrite(); err != nil {
		t.Fatal(err)
	}
	got, err := io.ReadAll(reader)
	if err != nil || string(got) != "reply:early-late" {
		t.Fatalf("reply: %q %v", got, err)
	}
	waitBackend(t, result)
	waitTunnel(t, done)
}

func TestBackendHalfCloseKeepsUploadOpen(t *testing.T) {
	addr, result := backend(t, func(conn *net.TCPConn) error {
		if _, err := conn.Write([]byte("banner")); err != nil {
			return err
		}
		if err := conn.CloseWrite(); err != nil {
			return err
		}
		data, err := io.ReadAll(conn)
		if err == nil && string(data) != "upload-after-eof" {
			return fmt.Errorf("upload lost: %q", data)
		}
		return err
	})
	client, server := tcpPair(t)
	done := launch(t, server, addr, time.Second, time.Second)
	_, _ = client.Write([]byte("GET / HTTP/1.1\r\n\r\n"))
	data, err := io.ReadAll(upgradedReader(t, client))
	if err != nil || string(data) != "banner" {
		t.Fatalf("banner: %q %v", data, err)
	}
	if _, err := client.Write([]byte("upload-after-eof")); err != nil {
		t.Fatal(err)
	}
	_ = client.CloseWrite()
	waitBackend(t, result)
	waitTunnel(t, done)
}

func TestOneWayActivityDoesNotExpire(t *testing.T) {
	addr, result := backend(t, func(conn *net.TCPConn) error {
		for i := 0; i < 16; i++ {
			if _, err := conn.Write([]byte("x")); err != nil {
				return err
			}
			time.Sleep(30 * time.Millisecond)
		}
		_ = conn.CloseWrite()
		_, err := io.Copy(io.Discard, conn)
		return err
	})
	client, server := tcpPair(t)
	done := launch(t, server, addr, time.Second, 200*time.Millisecond)
	_, _ = client.Write([]byte("GET / HTTP/1.1\r\n\r\n"))
	data, err := io.ReadAll(upgradedReader(t, client))
	if err != nil || string(data) != strings.Repeat("x", 16) {
		t.Fatalf("active download interrupted: %d bytes %v", len(data), err)
	}
	_ = client.CloseWrite()
	waitBackend(t, result)
	waitTunnel(t, done)
}

func TestAbsoluteHandshakeDeadline(t *testing.T) {
	client, server := tcpPair(t)
	done := launch(t, server, "127.0.0.1:1", 120*time.Millisecond, time.Second)
	stop := make(chan struct{})
	go func() {
		defer close(stop)
		for i := 0; i < 20; i++ {
			if _, err := client.Write([]byte("x")); err != nil {
				return
			}
			time.Sleep(20 * time.Millisecond)
		}
	}()
	started := time.Now()
	_, _ = io.ReadAll(client)
	if time.Since(started) > 700*time.Millisecond {
		t.Fatal("trickling headers extended handshake deadline")
	}
	waitTunnel(t, done)
	<-stop
}

func TestIdleTunnelClosesBothCopies(t *testing.T) {
	addr, result := backend(t, func(conn *net.TCPConn) error { _, err := io.Copy(io.Discard, conn); return err })
	client, server := tcpPair(t)
	done := launch(t, server, addr, time.Second, 100*time.Millisecond)
	_, _ = client.Write([]byte("GET / HTTP/1.1\r\n\r\n"))
	reader := upgradedReader(t, client)
	if _, err := io.ReadAll(reader); err != nil {
		t.Fatal(err)
	}
	waitTunnel(t, done)
	waitBackend(t, result)
}

func TestConnectionCapRejectsBeforeWorker(t *testing.T) {
	old := connSlots
	connSlots = make(chan struct{}, 1)
	connSlots <- struct{}{}
	defer func() { connSlots = old }()
	client, server := tcpPair(t)
	startClient(server)
	response, err := io.ReadAll(client)
	if err != nil || !strings.Contains(string(response), "503 Service Unavailable") {
		t.Fatalf("rejection: %q %v", response, err)
	}
	if len(connSlots) != 1 {
		t.Fatal("rejection changed occupied slot count")
	}
}

func TestRejectsOtherBackendPorts(t *testing.T) {
	for _, value := range []string{"127.0.0.1:18080", "127.0.0.1:10808", "127.0.0.1.evil.invalid:109", "[::1]:109", "example.invalid:109"} {
		t.Run(value, func(t *testing.T) {
			client, server := tcpPair(t)
			done := launch(t, server, "127.0.0.1:1", time.Second, time.Second)
			_, _ = fmt.Fprintf(client, "GET / HTTP/1.1\r\nX-Real-Host: %s\r\n\r\n", value)
			response, err := io.ReadAll(client)
			if err != nil || !strings.Contains(string(response), "403 Forbidden") {
				t.Fatalf("backend not rejected: %q %v", response, err)
			}
			waitTunnel(t, done)
		})
	}
}

// Exercise the same listener as main: 2096 must require TLS, even when
// the upgrade client omits ALPN. Plain socketpair tests cover the relay.
func TestWSSListenerRequiresTLS(t *testing.T) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	template := &x509.Certificate{
		SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "gate.invalid"},
		DNSNames: []string{"gate.invalid"}, NotBefore: now.Add(-time.Minute), NotAfter: now.Add(time.Hour),
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	keyDER, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	certFile, keyFile := filepath.Join(dir, "cert.pem"), filepath.Join(dir, "key.pem")
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	if err := os.WriteFile(certFile, certPEM, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(keyFile, pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: keyDER}), 0600); err != nil {
		t.Fatal(err)
	}
	listener, err := tlsListener("127.0.0.1:0", certFile, keyFile)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	results := make(chan error, 3)
	go func() {
		for range 3 {
			conn, err := listener.Accept()
			if err != nil {
				results <- err
				continue
			}
			_ = conn.SetDeadline(time.Now().Add(time.Second))
			err = conn.(*tls.Conn).Handshake()
			results <- err
			if err == nil {
				_, _ = conn.Write([]byte("tls-ok"))
			}
			_ = conn.Close()
		}
	}()
	roots := x509.NewCertPool()
	roots.AppendCertsFromPEM(certPEM)
	for _, version := range []uint16{tls.VersionTLS12, tls.VersionTLS13} {
		conn, err := tls.DialWithDialer(&net.Dialer{Timeout: time.Second}, "tcp", listener.Addr().String(), &tls.Config{
			RootCAs: roots, ServerName: "gate.invalid", MinVersion: version, MaxVersion: version,
		})
		if err != nil {
			t.Fatal(err)
		}
		payload := make([]byte, 6)
		if _, err := io.ReadFull(conn, payload); err != nil {
			t.Fatal(err)
		}
		if string(payload) != "tls-ok" {
			t.Fatalf("unexpected TLS payload %q", payload)
		}
		_ = conn.Close()
		if err := <-results; err != nil {
			t.Fatal(err)
		}
	}
	plain, err := net.DialTimeout("tcp", listener.Addr().String(), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	_, _ = plain.Write([]byte("GET / HTTP/1.1\r\n\r\n"))
	_ = plain.Close()
	if err := <-results; err == nil {
		t.Fatal("WSS listener accepted plaintext")
	}
}
