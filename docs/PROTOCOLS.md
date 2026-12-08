<!-- 2026//ddftwb -->
# Protocols and ports

The reference tables for every protocol this project installs: which
menu entry creates the accounts, which inbound serves them, which port
the client connects to, and which loopback listeners sit behind
HAProxy and nginx. Step-by-step deployment and per-protocol client
setup are in [INSTALL.md](../INSTALL.md).

## Protocols

Every account menu, its Xray inbound tag (the tag is what the online-user
and usage counters key on), and the port a client actually connects to.
Public ports go through HAProxy → nginx → the loopback listener listed in
[Default Ports](#default-ports).

| Menu | Protocol        | Inbound tag(s)                              | Client connects to        | Network / TLS                       | Credential          |
| ---- | --------------- | ------------------------------------------- | ------------------------- | ----------------------------------- | ------------------- |
| 1    | SSH             | —                                           | TCP 22, 109, 143          | plain TCP                           | username + password |
| 1    | SSH WS / WSS    | —                                           | TCP 80, 2082 / 443, 2096 | ws, none / ws, tls                  | username + password |
| 2    | VMess           | vmess-ws-tls, vmess-ws-nontls, vmess-grpc   | 443 / 80 / 443 (gRPC)    | ws+tls / ws / grpc+tls              | UUID                |
| 2    | VMess (DNSTT)   | dnstt-vmess                                 | 127.0.0.1:23458 (tunnel) | tcp, none                           | UUID                |
| 2    | VMess mKCP      | vmess-mkcp                                  | UDP 16491                 | mkcp+tls                            | UUID                |
| 3    | VLESS           | vless-ws-tls, vless-ws-nontls, vless-grpc   | 443 / 80 / 443 (gRPC)    | ws+tls / ws / grpc+tls              | UUID                |
| 3    | VLESS mKCP      | vless-mkcp                                  | UDP 16492                 | mkcp+tls                            | UUID                |
| 3    | VLESS XHTTP     | vless-xhttp-h3                              | UDP 16493                 | xhttp + QUIC (h3)                   | UUID                |
| 3    | VLESS Reality   | vless-reality                               | TCP 8443                  | tcp + REALITY (no TLS handshake)    | UUID                |
| 4    | Trojan          | trojan-ws-tls, trojan-grpc                  | 443 / 443 (gRPC)         | ws+tls / grpc+tls                   | password            |
| 5    | Shadowsocks WS  | ssws-ws-tls, ssws-ws-nontls, ssws-grpc      | 443 / 80 / 443 (gRPC)    | ws+tls / ws / grpc+tls (plugin)     | UUID as password    |
| 6    | WireGuard       | —                                           | UDP 51820                 | WireGuard                           | key pair            |
| 7    | UDP ZiVPN       | —                                           | UDP 5667                  | UDP custom                          | username            |
| 13   | UDP Custom      | —                                           | UDP 36712 (range 1-65535)| UDP custom                          | username + password |
| 14   | OpenVPN *       | —                                           | UDP 1194                  | OpenVPN (TLS)                       | certificate         |
| 15   | SlowDNS         | — (DNSTT → SSH)                             | UDP 53                    | DNS tunnel → TCP 22 (OpenSSH)       | username + password |
| 18   | Hysteria2       | —                                           | UDP 443                   | QUIC + TLS, Salamander obfs         | password            |
| 19   | AnyTLS          | — (sing-box, via HAProxy SNI)               | TCP 443                   | TLS, dedicated subdomain SNI        | password            |
| 20   | Juicity         | —                                           | UDP 8443                  | QUIC + TLS                         | password            |
| 21   | Mieru           | —                                           | TCP 9443                  | obfuscated TCP                      | username + password |
| 22   | TUIC            | —                                           | UDP 9443                  | QUIC + TLS 1.3                     | UUID                |
| 23   | IKEv2 *         | —                                           | UDP 500, 4500             | IPsec                               | certificate         |
| 24   | DNS Boost       | dns-socks (SOCKS backend)                   | UDP 53                    | DNS tunnel → 127.0.0.1:10808        | public key          |
| 26   | Slipstream      | dns-socks (SOCKS backend)                   | UDP 53                    | QUIC over DNS → 127.0.0.1:10808     | public key          |
| 28   | Hysteria1       | —                                           | UDP 2005                  | QUIC + Salamander obfs              | password            |
| 29   | SlowDNS-Xray    | dnstt-entry (→ vmess-ws / vless-ws / …)     | UDP 53                    | DNS tunnel → 127.0.0.1:14018        | public key          |

\* OpenVPN and IKEv2 are opt-in addons (menu 14 / 23), not part of the
base install. Note the link export differs from what the inbounds
serve: VMess, VLESS and Trojan print both a ws and a gRPC link, while
Shadowsocks prints **ws links only** — the `ssws-grpc` inbound is
live, but there is no standard `ss://` gRPC URI to hand out, so
Shadowsocks gRPC users must set network=grpc + serviceName=ss-grpc by
hand (menu 5 says so in "Link gRPC").

## Default Ports

| Service        | Port    |
| -------------- | ------- |
| OpenSSH        | 22      |
| Dropbear       | 109,143 |
| SSH WS (no TLS) | 80, 2082 (TCP) |
| SSH WSS (TLS)   | 443, 2096 (TCP) |
| BadVPN UDPGW   | 7300    |
| UDP Custom     | 1-65535 (listens on 36712) |
| VMess TLS      | 443     |
| VMess None TLS | 80      |
| VLESS TLS      | 443     |
| Trojan TLS     | 443     |
| Shadowsocks WS | 443     |
| WireGuard      | 51820 (UDP) |
| OpenVPN        | 1194 (UDP) |
| ZiVPN          | 5667 (UDP) |
| Hysteria2      | 443 (UDP, QUIC — shares the port number with TCP 443, no conflict) |
| Hysteria1      | 2005 (UDP, Salamander obfs) |
| AnyTLS         | 443 (TCP, via HAProxy, dedicated subdomain SNI) |
| Juicity        | 8443 (UDP, QUIC) |
| Mieru          | 9443 (TCP, obfuscated) |
| TUIC           | 9443 (UDP, QUIC) |
| IKEv2          | 500 + 4500 (UDP) |
| VMess-mKCP     | 16491 (UDP) |
| VLESS-mKCP     | 16492 (UDP) |
| VLESS-XHTTP-H3 | 16493 (UDP, QUIC) |
| VLESS Reality  | 8443 (TCP, REALITY, plain — no XTLS Vision flow) |
| SlowDNS        | 53 (UDP, redirected to 5300) |
| DNS Boost      | 53 (UDP, router on 5300: old tunnel 5302, new tunnel 5301, SOCKS 10808 localhost) |
| Slipstream     | 53 (UDP, router on 5300: slip branch 5303, SOCKS 10808 localhost, QUIC over DNS) |
| SlowDNS-Xray   | 53 (UDP, router on 5300: dnstt branch 5304 → Xray 14018, loopback only) |

Public ports above; everything below listens on `127.0.0.1` only and
is reached through HAProxy/nginx or through a DNS tunnel — never open
these in the firewall.

| Internal service            | Loopback port | Reached from outside as                          |
| --------------------------- | ------------- | ------------------------------------------------- |
| nginx (Xray + panel proxy)  | 10080, 10443 | TCP 80 / 443 via HAProxy                           |
| HAProxy `decrypted-tls`     | 10445        | TCP 443 — HAProxy terminates TLS here, then sorts HTTP/1, HTTP/2 or raw SSH by payload |
| stunnel → Dropbear          | 10444        | TCP 443 — raw SSH after the payload sniff (banner-first clients) |
| AnyTLS (sing-box)           | 14443        | TCP 443 by SNI subdomain via HAProxy               |
| Web UI (Flask)              | 18080        | TCP 443 only — nginx `location /panel/` (TLS server block) |
| Xray API (usage/online)     | 10085        | internal only (statsd collectors)                  |
| Xray SOCKS (DNS Boost / Slipstream / SlowDNS-Xray) | 10808 | UDP 53 DNS tunnel                        |
| DNS router                  | 5300         | UDP 53 (iptables REDIRECT)                        |
| DNS Boost old / new tunnel  | 5302 / 5301  | UDP 53 → router → `v2dns.` branch                 |
| Slipstream branch           | 5303         | UDP 53 → router → `slip.` branch                  |
| SlowDNS-Xray branch         | 5304         | UDP 53 → router → `dnstt.` branch → 14018          |
| SlowDNS-Xray Xray entry     | 14018        | 5304 (dnstt-xray) → Xray `dnstt-entry` inbound     |
| SlowDNS-Xray VMess loopback | 23458        | 14018 → `dnstt-vmess` (raw VMess-TCP inside)       |
| VMess / VLESS / Trojan / SS WS backends | 23456/23457, 14016/14017, 25432, 30300/30301 | TCP 80/443 via nginx (ws) |
| VMess / VLESS / SS gRPC backends | 31234, 24456, 33456, 30310 | TCP 443 via nginx (gRPC)             |

## DNS Boost — parallel DNSTT tunnels + V2Ray over DNS

For users whose SIM leaves only UDP 53 open (carrier DNS or Google DNS,
no free HTTPS): a second DNSTT tunnel (`v2dns.<domain>`) carries V2Ray
through an Xray SOCKS inbound instead of SSH. A small router on UDP 5300
forwards each DNS query to the right tunnel by its domain name, so the
old SlowDNS → SSH path keeps working exactly as before. The speed comes
from parallel tunnels on the phone — one dnstt-client per resolver
(carrier DNS, 8.8.8.8, 1.1.1.1, 9.9.9.9), all for the same v2dns domain;
each resolver rate-limits on its own. It needs a client that supports
parallel DNS tunnels (Hiddify); a single-tunnel client will not go
faster. The speed gain is not tested live yet — test from a phone first.
Menu 24 (DNS BOOST) → Show Client Config prints the ready Hiddify JSON
(domain and public key filled in, `auto` resolver discovery) in the
same boxed style as the V2Ray accounts, and saves it to
`/root/accounts/dnsboost-hiddify.json` for easy copy into Hiddify.
`dnsboost/rollback.sh` restores the old tunnel only.

## Slipstream — QUIC over DNS, third DNS tunnel (UDP 53)

Slipstream (Mygod/slipstream-rust) is a third DNS tunnel next to
SlowDNS and DNS Boost: it carries QUIC packets (TLS 1.3) inside
DNS queries and responses instead of DNSTT's KCP+Noise, and the
upstream benchmarks put it at ~5x the speed of classic DNSTT. It
uses its own NS domain, `slip.<domain>`, routed by the same DNS
router on UDP 5300 (old tunnel 5302, new tunnel 5301, Slipstream
5303), and forwards to the same Xray SOCKS inbound on
127.0.0.1:10808 — so the traffic inside is V2Ray, like DNS Boost.
The old SlowDNS → SSH path and DNS Boost keep working unchanged;
Slipstream is an extra tunnel, not a replacement. It needs no
public key (the client only needs the tunnel domain) and no new
firewall port (only UDP 53, already open). Menu 26 (SLIPSTREAM)
shows the client config (slipstream-client CLI + Hero app /
DNSTT-Client app settings) and the NS record to add
(`slip.<domain>` NS `<main domain>`). `slipstream/rollback.sh`
removes it. The speed gain is not tested live yet — the NS record
has to be added first, then test from a phone.

## SlowDNS-Xray — Xray over a DNSTT DNS tunnel (menu 29)

SlowDNS-Xray is a fourth DNS tunnel next to SlowDNS (SSH), DNS Boost
and Slipstream, but instead of ending in SSH or a SOCKS proxy it ends
in Xray itself. The installer adds a loopback VLESS entry inbound
(`dnstt-entry`, 127.0.0.1:14018) whose path fallbacks demultiplex one
port into every existing inbound — `/vless` -> 14016, `/vmess` -> 23456,
`/trojan-ws` -> 25432, `/ss-ws` -> 30300 — with a plain-VMess-TCP inbound
(`dnstt-vmess`, 127.0.0.1:23458) as the default destination. A
`dnstt-server` on UDP 5304 serves its own NS domain `dnstt.<domain>` and
forwards to that entry; the DNS Boost router on UDP 5300 picks the
branch by QNAME suffix, so UDP 53 still has exactly one owner.

**No new accounts.** This adds a transport, not a credential: every
VMess/VLESS/Trojan/Shadowsocks user you already have rides the tunnel
unchanged, which is why the submenu has no add/del entry — those stay
in the normal VMESS / VLESS / TROJAN / SSWS menus. It does need its
own NS record (`dnstt.<domain>` NS `<main domain>`), its own keypair
(`/etc/vpn/dnstt-xray.pub`) and its own domain; the installer refuses a
domain that SlowDNS, DNS Boost or Slipstream already answers for.

Client side: run `dnstt-client -privkey <pubkey> dnstt.<domain> 127.0.0.1:10000`
and leave it running, then point a normal profile at `127.0.0.1:10000` —
the host and port never change, because dnstt-client terminates the
DNS tunnel on the device. Menu 29 (SLOWDNS-XRAY) -> Show Client Config
prints the ready-to-paste links and saves them to
`/root/accounts/dnstt-xray-<user>.txt`.

Limits: Trojan and Shadowsocks work over WebSocket here only — Xray
routes a fallback by HTTP path, a raw TCP stream has no path, and one
inbound allows only one default fallback destination. Raw VMess TCP and
raw VLESS TCP work natively. Not live-tested yet: add the NS record,
then test from a phone.

## VLESS Reality — the strongest DPI evasion (TCP 8443)

REALITY authenticates clients using the configured X25519 keypair
and short ID, with a TLS destination (default www.google.com).
It does not guarantee that a proxy is undetectable or that an ISP
will bill traffic against a particular bundle. It runs on TCP **8443**
(HAProxy owns 443), plain Reality with no XTLS Vision flow
(the server client entries and exported links both omit flow).
Vision needs matching client/server configuration; an earlier
server-specific failure does not establish a general incompatibility. Every VLESS user
automatically gets a Reality link (same UUID), and menu 25
(REALITY) manages Reality users. Keys live in
`/etc/vpn/reality.conf` (600) and survive reinstalls; the dest
can be changed to a suitable TLS destination. Import the link in **Hiddify, v2rayNG,
NekoBox or Streisand** (NOT DarkTunnel). TCP 8443 must also be
opened in the cloud firewall (Oracle Cloud: Default Security
List). Verified end-to-end 2026-12-03 with a real Xray client
(HTTP 200 through the tunnel, public IP). Old links that still
carry `flow=xtls-rprx-vision` do not connect — get a fresh link
from menu 25. See [INSTALL.md](../INSTALL.md) section 7.

