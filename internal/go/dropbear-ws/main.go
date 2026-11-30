// Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
// AutoVPN-Pro - internal/go/dropbear-ws/main.go
// SSH WebSocket service: listens on 0.0.0.0:2082, answers the first
// HTTP request with "101 Switching Protocols" and relays the raw
// stream to Dropbear on 127.0.0.1:109. Minimal HTTP 101 upgrade
// tunnel — NOT RFC 6455 WebSocket framing.
package main

import (
	"io"
	"log"
	"net"
)

const (
	ListenAddr = "0.0.0.0:2082"
	TargetAddr = "127.0.0.1:109"
	BufLen     = 4096 * 4
)

var Response = []byte(
	"HTTP/1.1 101 Switching Protocols\r\n" +
		"Content-Length: 104857600000\r\n" +
		"\r\n",
)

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
	if _, err := client.Read(buf); err != nil {
		log.Printf("read error: %v", err)
		return
	}
	target, err := net.Dial("tcp", TargetAddr)
	if err != nil {
		log.Printf("target connect error: %v", err)
		return
	}
	defer target.Close()
	if _, err := client.Write(Response); err != nil {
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
