<!-- 2026//ddftwb -->
<div align="center">

# ✦ AutoVPN-Pro ✦

**Install and manage a multi-protocol VPN server from one colorful terminal menu.**

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Debian](https://img.shields.io/badge/Debian-11%20%7C%2012-A81D33?logo=debian&logoColor=white)](#compatibility)
[![Ubuntu](https://img.shields.io/badge/Ubuntu-20.04%20%7C%2022.04%20%7C%2024.04-E95420?logo=ubuntu&logoColor=white)](#compatibility)
[![Shell](https://img.shields.io/badge/Built%20with-Bash%20%2B%20Go%20%2B%20Python-2EA44F?logo=gnu-bash&logoColor=white)](#features)

*Developed by Eng. Abdelrahman Rabie*

</div>

AutoVPN-Pro is an improved copy of AutoscriptXRAY: Bash installers and small
Go/Python services that set up SSH over WebSocket-style/SSL transports, an
Xray core (VMess, VLESS, Trojan, Shadowsocks), WireGuard, SlowDNS
(DNSTT), UDP tunnels and an HAProxy front door on a fresh VPS, and manage
them through one interactive menu, a web UI and a Telegram bot. Every screen
shares one violet-to-magenta theme, defined once in `theme.sh`. OpenVPN and
IKEv2 are optional addons installed from the CLI when needed.

> **Status:** revised build, not yet live-tested on a real VPS. The feature
> list describes what the scripts are designed to install and manage.
> Test on a fresh VPS first — see [INSTALL.md](INSTALL.md).

## Features

| Category    | Features                                                                                  |
| ----------- | ------------------------------------------------------------------------------------------- |
| SSH WS      | OpenSSH, Dropbear, SSH WS (no TLS), SSH WSS (TLS), UDP Custom, BadVPN UDPGW, account limits (days/GB/connections) |
| XRAY Core   | VMess, VLESS, Trojan, Shadowsocks, gRPC, NGINX Reverse Proxy, Auto SSL, UUID editing, per-user traffic stats |
| WireGuard   | WireGuard VPN, Client Generator, QR Code                                                    |
| OpenVPN     | Optional addon (menu 14 → i): UDP 1194, local PKI, client template                                                |
| SlowDNS     | DNSTT DNS tunnelling, UDP 53                                                                |
| DNS Boost   | Parallel DNSTT tunnels + V2Ray (SOCKS) over DNS, UDP 53 — for SIMs with only DNS open |
| SlowDNS-Xray | Xray over a DNSTT DNS tunnel: existing VMess/VLESS/Trojan/SS accounts reachable over DNS only, menu 29 |
| Hysteria2   | Hysteria2 (QUIC/UDP) on UDP 443, same TLS certificate as Xray, per-user passwords, `hysteria2://` links |
| Hysteria1   | Hysteria 1 (QUIC/UDP) on UDP 2005 with Salamander obfs, same TLS certificate as Xray, per-user passwords (password-only auth), `hysteria://` links (Hiddify / NekoBox) |
| AnyTLS      | AnyTLS (TLS) on TCP 443 via HAProxy, dedicated subdomain SNI, sing-box server, per-user passwords, `anytls://` links |
| Juicity     | Juicity (QUIC/UDP) on UDP 8443, same TLS certificate as Xray, per-user UUID + password, `juicity://` links (Shadowrocket / NekoBox / Stash) |
| Mieru       | Mieru (obfuscated, looks like random data) on TCP 9443, no certificate, no SNI, per-user passwords, `mierus://` links (official Mieru app / Clash Meta) |
| TUIC        | TUIC v5 (QUIC/UDP) on UDP 9443, sing-box inbound (same instance as AnyTLS), per-user UUID + password, `tuic://` links (Hiddify / NekoBox / sing-box / Clash Meta) |
| IKEv2       | Optional addon (menu 23 → i): IKEv2/IPsec (StrongSwan) on UDP 500 + 4500, native client in iOS / Android / Windows / macOS, no app needed, username + password |
| mKCP        | VMess/VLESS over mKCP (UDP) — VMess 16491, VLESS 16492, TLS + shared mask, `v2rayNG / v2rayN / Hiddify` |
| XHTTP-H3    | VLESS over XHTTP stream-one + HTTP/3 (QUIC) on UDP 16493, `v2rayNG / v2rayN / Hiddify` |
| UDP Tunnel  | UDP Custom, ZIVPN UDP, BadVPN UDPGW                                                         |
| HAProxy     | TCP gate: AnyTLS SNI passthrough, decrypted HTTP/SSH dispatch, NGINX path routing, verified backend TLS |
| Management  | Backup, Domain Manager, Speedtest, Service Checker, Usage Monitoring (GB per user), One-command Update, Telegram Notifications (limits & expiry), Manage Services (restart/disable any service), Change Server DNS (incl. ad-blocking AdGuard), Torrent Support toggle, Install Resume |
| Web UI      | Full control online: users, limits, UUID edit, services, online users, usage, tools         |
| Telegram    | Interactive bot (inline buttons only): users, limits, renew, delete, UUID edit, services    |
| Dashboard   | Interactive Panel, Service Status, Real Online Users, Traffic Statistics                    |
| Go Services | Native Dropbear WS, Native Stunnel WS (Python fallbacks included)                           |

## Requirements

What a fresh install actually needs. Every protocol in the
[protocol table](docs/PROTOCOLS.md#protocols) is installed by `setup.sh`; OpenVPN and
IKEv2 are addons (menu 14 / 23).

### Server

| Requirement  | Details                                                                                                    |
| ------------ | ---------------------------------------------------------------------------------------------------------- |
| OS           | Debian 11 / 12 or Ubuntu 22.04 / 24.04, 64-bit (amd64 or arm64), fresh — nothing else installed on it         |
| Virtualization | KVM or VMware. OpenVZ / LXC are unsupported: no systemd and no iptables REDIRECT for UDP 53                 |
| RAM          | 1 GB minimum, 2 GB recommended (Web UI + every protocol)                                                      |
| Disk         | 10 GB free (binaries, certificates, logs, accounts)                                                            |
| Privileges   | root, with systemd running                                                                                   |
| Network      | one public IPv4 address; UDP 53 must be reachable from the internet for the DNS tunnels                       |
| Firewall     | open what the installer lists at the end (TCP 22/80/443/109/143/8443/9443, UDP 53/443/500/4500/1194/2005/51820/5667/36712/8443/9443/16491-16493) — full list in [Default Ports](docs/PROTOCOLS.md#default-ports); Oracle Cloud must allow **all UDP** |

### Domain

One **main domain** plus **one delegated NS name per DNS tunnel**.

| What                 | Example              | Used for                                                                 |
| -------------------- | -------------------- | ------------------------------------------------------------------------ |
| Main domain          | `vpn.example.com`    | TLS certificates, Reality SNI, nginx `server_name`, Web UI. **A record → VPS public IP** |
| SlowDNS NS name      | `dns.example.com`    | menu 15 — DNSTT → SSH (TCP 22)                                           |
| DNS Boost NS name    | `v2dns.example.com`  | menu 24 — DNSTT → Xray SOCKS (`127.0.0.1:10808`)                         |
| Slipstream NS name   | `slip.example.com`   | menu 26 — QUIC over DNS → Xray SOCKS                                     |
| SlowDNS-Xray NS name | `dnstt.example.com`  | menu 29 — DNSTT → Xray (`127.0.0.1:14018`)                              |

**Every DNS tunnel needs its own NS name: the four names can never be
shared with each other, and one name can never sit under another.** Two
reasons, both structural:

1. The DNS router on UDP 5300 chooses the tunnel by matching the
   queried name against a suffix (`dnsboost/dns-router.py` →
   `pick_backend`). A shared name goes to the first branch that matches,
   so the other tunnel never receives a query; a nested name
   (`x.dnstt.example.com` under `dnstt.example.com`) is swallowed the
   same way.
2. Every `dnstt-server` has its own keypair (`/etc/vpn/dnstt.key`,
   `dnstt2.key`, `dnstt-xray.key`), so a client signed for one tunnel
   cannot complete the handshake with another.

The installers refuse a domain another tunnel already answers for,
including a name nested under it.

Add one NS record per tunnel at your DNS provider, all pointing at the
main domain (the main domain's A record is what resolves to this VPS):

```text
dns.example.com     NS  vpn.example.com
v2dns.example.com   NS  vpn.example.com
slip.example.com    NS  vpn.example.com
dnstt.example.com   NS  vpn.example.com
```

Verify from any machine:

```bash
dig +short NS dnstt.example.com    # -> vpn.example.com.
dig +short A vpn.example.com       # -> this VPS public IP
```

Each tunnel menu (15 / 24 / 26 / 29) prints the exact record to add in
Show Client Config, and SlowDNS-Xray checks it at the end of the
install and in menu 29 → 3 (Status). If a record is missing the tunnel
is simply unreachable — the installer can only warn, because the record
lives at your DNS provider.

If the main domain sits behind a proxy (Cloudflare orange cloud), the
NS target resolves to the proxy instead of the VPS and the DNS tunnels
break: keep that name "DNS only", or delegate to a second name that
resolves straight to the VPS.

### Not required

No domain is needed for Mieru, WireGuard, OpenVPN, IKEv2, UDP Custom,
ZiVPN or the raw SSH ports. "Cloudflare supported" in
[Notes](#notes) refers to the main domain only.

## Quick Install

> **Note:** this script must be run as root, on a fresh VPS. Full steps:
> [INSTALL.md](INSTALL.md).

```bash
# update
apt update -y && apt upgrade -y
apt install git curl screen sudo -y

# clone the repo
git clone https://github.com/PacketBreaker/AutoVPN-Pro.git
cd AutoVPN-Pro

# run the main installer
chmod +x setup.sh
screen -S setup ./setup.sh
```

## Documentation

| Document | What is in it |
| -------- | ------------- |
| [INSTALL.md](INSTALL.md) | Step-by-step deployment on a fresh VPS: requirements, DNS records, install, first accounts, per-protocol client setup, troubleshooting |
| [docs/PROTOCOLS.md](docs/PROTOCOLS.md) | Full protocol table (menu → inbound tag → port → network/TLS → credential) and the public + loopback port map |
| [docs/CHANGELOG.md](docs/CHANGELOG.md) | Version history, newest first, including unreleased changes |
| [docs/REFERENCE.md](docs/REFERENCE.md) | Online-user counting, usage measurement, limits, ISP lookup, downloads, SSH-WS transport note, gateway and certificates, debugging |
| [AUDIT.md](AUDIT.md) | Installation and service lifecycle audit: recovery guarantees, automated coverage, fresh-VPS checks |
| [CONTRACT.md](CONTRACT.md) | Binding invariants: inbound tags, ports, unit names, accounting rules |
| [BACKUP-DEPS.md](BACKUP-DEPS.md) | Download sources, pinned versions and checksum exceptions |

## Compatibility

| OS           | Intended status |
| ------------ | --------------- |
| Debian 12    | Recommended     |
| Debian 11    | Intended        |
| Ubuntu 24.04 | Intended        |
| Ubuntu 22.04 | Intended        |
| Ubuntu 20.04 | Limited         |
| Debian 10    | Deprecated      |
| OpenVZ       | Unsupported     |
| KVM          | Recommended     |
| VMware       | Recommended     |

## Notes

* Recommended on a fresh VPS, minimum 1 GB RAM
* A domain is required for XRAY TLS
* Cloudflare supported
* One NS domain per DNS tunnel (SlowDNS, DNS Boost, Slipstream, SlowDNS-Xray), never shared — see [Requirements](#requirements) and [INSTALL.md](INSTALL.md)

## Theme

All screens share one palette defined in `theme.sh` (installed to
`/etc/autoscriptvpn/theme.sh`). Change the colours once and every menu
follows. Requires a 256-colour terminal.

## Credits

Developed by Eng. Abdelrahman Rabie — Telegram: @PacketBreaker

This project stands on the shoulders of:

* XTLS / Xray-core
* BadVPN
* WireGuard
* acme.sh
* NGINX
* AutoscriptXRAY

## Support

[abdelrahmanrabie.24@gmail.com](mailto:abdelrahmanrabie.24@gmail.com)

Telegram: @PacketBreaker

## License

2026//ddftwb
