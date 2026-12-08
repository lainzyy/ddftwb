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
[protocol table](#protocols) is installed by `setup.sh`; OpenVPN and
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
| Firewall     | open what the installer lists at the end (TCP 22/80/443/109/143/8443/9443, UDP 53/443/500/4500/1194/2005/51820/5667/36712/8443/9443/16491-16493) — full list in [Default Ports](#default-ports); Oracle Cloud must allow **all UDP** |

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

## Unreleased — one NS name per DNS tunnel, shared link builders

- Every DNS tunnel (SlowDNS, DNS Boost, Slipstream, SlowDNS-Xray) now
  requires its own NS name: the router on UDP 5300 picks the tunnel by
  QNAME suffix, so a shared or nested name sends the queries of one
  tunnel to another. The installers refuse a candidate domain that
  another tunnel already answers for (`ns_domain_conflict` in
  `install/common.sh`).
- SlowDNS-Xray verifies its NS record at the end of the install and in
  menu 29 → 3 (Status) with `dig +short NS`, reporting OK / MISSING /
  MISMATCH. The check never fails the install — the record lives at the
  DNS provider.
- VMess-WS, VLESS, Trojan and Shadowsocks share links are built by four
  `lib.sh` helpers (`xray_vmess_ws_link`, `xray_vless_uri`,
  `xray_trojan_uri`, `xray_ss_uri`) used by both `xray/xray-users.sh`
  and `dnstt/m-dnstt`, so the two menus cannot drift apart.
- README gains Requirements (server + domain), a full protocol table
  (menu → inbound tag → port → network/TLS → credential) and the
  loopback port map behind HAProxy/nginx.
- Gateway tests hold their reserved ports until the real listener
  binds, closing the window in which another process could steal an
  ephemeral port and produce an unexplained 502.
## Unreleased — CLI/bot accounts and gateway repairs

- CLI and Telegram share validated sing-box account operations for AnyTLS
  and TUIC; Xray retains VMess/VLESS/Trojan/Shadowsocks. 3x-ui keeps its
  default Xray. AnyTLS/TUIC usage and session counters remain unavailable.
- SSH WS is non-TLS on TCP 80/2082; SSH WSS requires TLS on TCP 443/2096.
  Both Go and Python direct WSS listeners enforce TLS 1.2 or newer.
- HAProxy distinguishes HTTP/1, HTTP/2 and raw SSH after TLS termination;
  missing ALPN no longer sends WSS to SSH. AnyTLS has a distinct SNI route.
- Gateway changes validate candidates under a shared lock and restore
  previous files and service state on reported failures. Reinstalling
  Xray retains the loopback/PROXY contract rather than replacing it.
- ACME issuance, automatic renewal and manual renewal share one staged
  deployment hook. Existing SANs and the AnyTLS name are retained; active
  certificate consumers are reloaded/restarted, with rollback on failure.
- AnyTLS/TUIC installer failures restore the shared binary, configuration,
  unit, protocol settings and previous service state; account DBs are retained.
  Self-signed fallback certificates use the same validated deployment path.
- Direct UDP exceptions survive ZiVPN reruns and UDP Custom restarts.
  Firewall allowances include Hysteria1 UDP 2005 and SSH TCP 2082/2096.

## Unreleased — optional VPN addons

- OpenVPN and IKEv2 are excluded from default setup, resume and full reinstall.
  Install them explicitly with `menu` → **14 (OpenVPN Addon)** or
  **23 (IKEv2 Addon)** → **i (Install / Reinstall)**.
- Existing installations and accounts remain managed. Uninstalled addons show
  `NOT INSTALLED`, and account actions appear after their configuration exists.

## Unreleased — installation lifecycle audit

- Installers use an inherited install/update/uninstall lock and private managed-file
  snapshots. Reported failures restore prior files, permissions and service states;
  account DBs are excluded from installer rollback.
- Rebuilds stage config privately, reject malformed/duplicate account rows and
  recover the previous config after apply/restart failure. Mieru keeps its native
  protobuf config and starts the proxy through an ExecStartPost hook.
- Reinstall retains OpenVPN CA/PKI, WireGuard peers/keys, DNSTT keypairs and
  working Dropbear host keys. Incomplete identity state requires recovery.
- Setup deploys a checked script tree and retains root login customisations.
  Updates publish VERSION after service checks, apply same-version changes,
  preserve stopped services and leave source checkouts alone. New protocols
  are installed explicitly through setup/menu rather than during an update.
- Uninstall removes recognised VPN firewall rules and Mieru startup hooks;
  unrelated/unattributable NAT rules and Unix accounts remain for operator review.
- Legacy DB deletion/expiry retains credentials and metadata on failed rebuild;
  IKEv2 secrets are staged and OpenVPN CRL publication can be retried after
  partial revocation. Legacy add/renew/quota operations still require serial use
  and can need account-level recovery after failure.
- See [AUDIT.md](AUDIT.md) for coverage, recovery boundaries and fresh-VPS checks.

## v2.60 — SlowDNS-Xray (DNSTT front for Xray)

- **New transport: SlowDNS-Xray, menu option 29 — Xray over a DNSTT DNS tunnel.** A fourth branch behind the DNS Boost router (NS domain `dnstt.<domain>` -> UDP 5304) forwards into a new loopback VLESS entry inbound `dnstt-entry` (127.0.0.1:14018) whose path fallbacks demux one port into every existing inbound: `/vless` -> 14016, `/vmess` -> 23456, `/trojan-ws` -> 25432, `/ss-ws` -> 30300, with a plain-VMess-TCP inbound `dnstt-vmess` (127.0.0.1:23458) as the default destination. This is the multiplexing pattern from the decoded `slowdns-v2ray-pro` reference, ported into this project's own installer/router.
- **Purely additive — no account is replaced.** The feature adds a transport, not a credential: every existing VMess/VLESS/Trojan/Shadowsocks user rides it unchanged, so the user-record `protocol` enum is untouched and the submenu has no add/del entry. New pieces: `install/slowdns-xray.sh` (default module #20), `dnstt/m-dnstt`, unit `slowdns-xray.service`, keypair `/etc/vpn/dnstt-xray.{key,pub}`, conf `/etc/vpn/slowdns-xray.conf`. SlowDNS (SSH), DNS Boost and Slipstream keep their own domains, ports and keys; the domain prompt refuses a name another tunnel already answers for.
- **Client side:** `dnstt-client -privkey <pubkey> dnstt.<domain> 127.0.0.1:10000`, then point a normal profile at `127.0.0.1:10000`. Menu 29 -> Show Client Config prints ready-to-paste VMess-WS / VMess-TCP / VLESS-TCP (plus Trojan-WS and SS-WS when the account has them) links and saves `/root/accounts/dnstt-xray-<user>.txt`.
- **Limits:** Trojan and Shadowsocks ride the WebSocket fallbacks only — Xray routes a fallback by HTTP path, a raw TCP stream has no path, and one inbound allows only one default fallback destination. Raw VMess TCP and raw VLESS TCP work natively. Not live-tested yet: add the NS record, then test from a phone.
- **Contract:** `CONTRACT.md` records the two new inbound tags/ports and the unit name (additions only); `dnsboost/dns-router.py` gained `--dnstt-xray-domain` / `--dnstt-xray-backend`. Tests: submenu EOF/restart/logs plus link-export coverage in `tests/test_protocol_menus.py`, module count and deploy fixtures updated.

## v2.59 — Hysteria 1 (UDP 2005, Salamander obfs)

- **New protocol: Hysteria 1 (v1.3.5) on UDP 2005, menu option 28:** a modified Hysteria 1 server with the built-in Salamander obfuscation — the same camouflage ZiVPN uses (obfs password hides the QUIC handshake, traffic looks like random UDP) — plus password auth. It is a separate protocol from the existing Hysteria2 (UDP 443); both can run side by side. Hysteria 1 v1.3.5 is the last v1 release; auth is a password list only (the server never sees usernames — the username lives in `users.db` and in the link's `#fragment`).
- **Clients:** standard `hysteria://` links (protocol `udp`, `alpn=hysteria`, `obfs=salamander`, `obfsParam=<obfs-password>`, `peer=<domain>`, `insecure=0` — the server uses the real Let's Encrypt cert for the domain) that import directly into Hiddify / NekoBox / sing-box. Add / delete / list / trial (1 day) / renew from the menu, expiry handled by the account sweeper, panel and bot can delete/renew (same as Hysteria2). No per-user traffic counter exists in v1, so usage shows `n/a` like ZiVPN and GB limits cannot be enforced on it.
- **All architectures:** amd64, arm64 (Oracle Ampere) and armv7 binaries pinned with verified SHA-256 in `install/checksums.sha256`. One iptables ACCEPT for UDP 2005 is added before the udp-custom catch-all DNAT (same pattern as ZiVPN). Oracle's security list already allows all UDP, so no cloud-firewall change is needed.

## v2.58 — Slipstream JSON export for the AutoVPN-Pro app (like DNS Boost)

- **Slipstream "Show Client Config" now prints a copyable app JSON (and saves it to `/root/accounts/slipstream-app.json`):** the same pattern DNS Boost already has — a ready-to-paste JSON that installs the profile in the AutoVPN-Pro v2.0 app and works immediately. Fields match the app's `ServerProfile` format exactly (`protocol: slipstreamDns`, `tunnelDomain: slip.<domain>`, `congestionControl: dcubic`, `keepAliveInterval: 400`, `tunnelTarget: socks`, `parallelConnections: 1`); the app uses its own selected DNS server (auto + 8.8.8.8, 1.1.1.1, 9.9.9.9), so nothing else needs entering. Template at `slipstream/client-config-sample.json`. The old text config (`/root/accounts/slipstream-client.txt`) and the slipstream-client command are unchanged.
- **Note:** this release also carries the v2.57 fixes (ZiVPN checksum + the Slipstream `:5300` polling fix from E11), so a fresh install no longer fails ZiVPN on the truncated hash and no longer fails Slipstream on a one-shot `:5300` check right after the dns-router restart.

## v2.57 — ZiVPN checksum fix (the truncated hash is back)

- **ZiVPN installs again on fresh installs:** the pinned SHA-256 for `zivpn-amd64` in `install/checksums.sha256` was truncated to 56 chars (missing `c238ceb2`) — the same bug fixed in the Dec 5 v2.56-ZiVPN round, lost again when the tree was reverted to v2.53. `verify_sha256()` refused the correct binary on every attempt, so the zivpn module failed (3 retries) on every fresh install. The pin is now the full 64-char hash `df6658c195882ff2f6cefb44050e8cb2c238ceb2b6e3fbefb931698f4f0519cb`, verified against the binary the installer actually downloads. All 24 pinned hashes in the file are now 64 chars.
- **Note:** if you already cloned v2.56 and the install failed on ZiVPN, fix the pin in place (`sed` the hash in `install/checksums.sha256`) and re-run `./setup.sh` — it resumes and retries the failed module. No other changes in this release.

## v2.56 — new Web UI (Manus redesign)

- **Completely new admin UI (frontend only — `app.py` untouched):** deep blue `#2563EB` + vivid orange `#F97316` on dark slate; no violet/magenta. Sidebar navigation (Dashboard, Users, Online, Services, Tools, Usage, Settings), dark/light mode toggle, stat cards, services status, online users, system load, traffic charts. All 10 templates + local CSS/JS/logo (`webui/static/`, no CDN/external dependencies, works offline). Copyright `Eng. Abdelrahman Rabie` + `Telegram: @PacketBreaker` in the footer of every page including Login.
- **Reviewed before integrating (not taken as-is):** every template rendered with Jinja2 `StrictUndefined` against the exact contexts `app.py` passes (12/12 OK); all 22 `url_for` endpoints and all form fields verified against the backend; zero external dependencies, no `|safe`/`innerHTML`, no hardcoded secrets, no fake demo data. Manus fixture-tested it only (29 tests, 56 combos) — it was never deployed live, so smoke-test the panel on a live server after installing.
- **Note:** the UI was built against the v2.55 backend and labels itself v2.56, so this release is v2.56.

## v2.55 — fresh-install fixes (from the v2.54 test install on Oracle instance-2)

Every error from the v2.54 fresh install was fixed — no error left unaddressed. The install went 14/23 DONE; v2.55 fixes all 9 failures plus 2 pre-install issues found along the way.

- **rebuild-config checks (`-x` → `-f`, 10 sites):** after a fresh `git clone` every `rebuild-config.sh` is mode 664, so the `-x` (executable) gates skipped them — ZiVPN hard-failed (`udp/rebuild-config.sh is missing`) and TUIC's inbound was never added to sing-box. All 10 checks now test `-f`. TUIC also gains a merge fallback: if `/etc/sing-box/config.json` already exists (written by AnyTLS) without a `tuic-in` inbound, the TUIC inbound is merged in via jq (atomic write, AnyTLS inbound untouched).
- **SlowDNS DNSTT clone:** his v2.54 added `git clone --depth 1`, but Bam Software's git server is dumb-HTTP and rejects shallow clones (`fatal: dumb http transport does not support shallow capabilities`). The `--depth 1` is dropped (plain clone, retry loop kept). DNS Boost's failure was a pure cascade of this — no separate fix.
- **Slipstream check:** `slipstream-server --version` does not exist (unexpected argument); the smoke check now uses `--help`.
- **SSH listener checks:** the module checked `127.0.0.1:2082` / `127.0.0.1:2096`, but the Go services bind `*:2082` / `*:2096` — the patterns could never match, so SSH failed while healthy. Patterns are now `:2082 ` / `:2096 `, and udpgw is checked as TCP (it is TCP, not UDP). UDP Custom download failures now log the real curl exit code instead of failing silently.
- **Mieru placeholder user:** `mita` refuses to start its proxy with an empty user list (`no user found`). A placeholder user is now created when `users.db` is empty (random 32-char password, expiry 2099-01-01, same format as Hysteria's placeholder).
- **Patient listener waits:** new `verify_listener` helper (polls `ss` once a second, never restarts while polling). AnyTLS and the Web UI now wait up to 30s for their ports (127.0.0.1:14443 / 127.0.0.1:18080) instead of failing on a slow first start — both were timing false-failures.
- **HAProxy regen before the binary exists:** AnyTLS runs before the HAProxy module installs the binary, so `haproxy -c` failed with exit 127 and regen() printed a bare `HAProxy config is INVALID:` (real error swallowed by `2>/dev/null`). regen() now defers validation when the binary is missing, and a genuinely invalid config prints the real `haproxy -c` error. Also fixed: the script's trailing pause made it always exit 0, so `regen || warn` could never fire.
- **Honest final summary:** the install table showed TUIC and Mieru ACTIVE from `systemctl is-active` while neither listened. The summary now verifies listeners (new `print_svc_port`; Mieru requires `mita status` RUNNING or unit active AND TCP 9443 listening).
- **apt_wait_lock false-positive:** `pgrep -f unattended-upgrade` matched the `unattended-upgrade-shutdown --wait-for-signal` daemon (runs forever, never holds the dpkg lock) → 600 s silent wait on fresh installs. The match now excludes the shutdown waiter.
- **Install command:** the docs already carried the one-line form `screen -S setup ./setup.sh` (the two-line form that stranded a paste was in a chat message, not the repo).

## v2.54 — portability + self-healing

- **Supported systems:** Ubuntu 20.04 → 26.04 and Debian 10 → 13+, on amd64, arm64 (Oracle Ampere) and armv7. Anything else is refused up front (override: `AUTOVPN_ALLOW_UNSUPPORTED=1`).
- **Certificate never kills the install:** Let's Encrypt (retries) → ZeroSSL → self-signed stand-in. Every service that reads `/etc/xray/cert.crt` still starts; fix DNS/port 80 then run `tools/cert-renew.sh --force`.
- **nginx compatibility:** the site template is converted to the right `http2` syntax for the installed nginx (`http2 on;` only exists in nginx ≥ 1.25.1), IPv6 listens are dropped on hosts without IPv6, and the HAProxy port-move now matches both syntaxes.
- **OS firewall opened:** Oracle's default iptables REJECT rule no longer blocks 80/443 and the VPN ports (ufw / firewalld handled too).
- **apt hardened:** waits for the unattended-upgrades lock, retries, repairs dpkg, EOL Debian → archive.debian.org, and installs packages one by one when a single package is missing on that release.
- **Go ≥ 1.21 toolchain** is installed from go.dev when the distro Go is too old (SlowDNS, SSH WebSocket); SSH WebSocket falls back to the bundled Python services if the build fails.
- **Self-healing:** every module is retried up to 3 times with an environment repair in between; at the end `heal_services` restarts any service that is down and re-runs its installer module if a restart is not enough. Optional extras (BadVPN, UDP Custom) can no longer block the core SSH services. Unsupported-on-this-CPU modules (e.g. Mieru on armv7) are skipped, not failed.

## v2.53 — new in this version

- **SSH accounts visible again (v2.52 regression fixed)**: v2.52 made `list_users ssh` count ONLY users with an ssh-protocol JSON record in `/etc/vpn/users/`, so a real SSH login account with no record (e.g. `abdelrahman` on Oracle) vanished from the SSH menu, the main-menu TOTAL and the panel Users page. `lib.sh` now restores the system-account fallback, but narrowly: only UID ≥ 1000 accounts with a login shell AND a set (non-locked) password in `/etc/shadow`, excluding known non-VPN accounts (`root`, `ubuntu`, `opc`, `mita`, `nobody`), and skipping users already listed from an ssh record — so the cloud default user is no longer counted as a VPN user (the thing v2.52 was guarding against). A user whose record is another protocol (e.g. tuic) is still listed as SSH if they can log in via SSH. Note: `abdoo` was deleted from Oracle on 2026-12-03 (by `userdel`); any client config still using `abdoo` will fail auth — use `abdelrahman`.
- **ZiVPN restart no longer swallowed**: `udp/rebuild-config.sh` ran `systemctl restart zivpn 2>/dev/null || true`, so a failed restart left the new config unapplied while the caller reported success. It now fails loudly with an error message and exit 1.
- **Update enforces Xray config permissions**: the v2.52 H2 fix (`chmod 600 /etc/xray/config.json`) lived only in the installers, which chmod only when they write the config — an update that doesn't rewrite it left a world-readable config behind (both live servers needed a manual chmod after the v2.52 update). `tools/update.sh` now enforces 600 on every update.
- **Still open (need a decision)**: panel/bot still run as root (no dedicated service user yet); QR codes for Xray accounts and per-user subscription links are still unbuilt.

## v2.52 — new in this version

- **Full audit fix (156 findings: 16 HIGH, 56 MEDIUM, 84 LOW)** — the complete line-by-line review of v2.51 is fixed in this release, all portable (x86_64/Hostinger and ARM64/Oracle):
  - **Security**: CLI backup restore now validates archive members (Zip Slip fixed, same allowlist as the panel restore); `/etc/xray/config.json` is `chmod 600` (it holds the Reality private key and every client UUID); `stunnel-ws` now requires an exact `127.0.0.1`/`localhost` host and an allowlisted port (was a prefix match — SSRF to the panel, Xray SOCKS and the Xray API); SSH passwords are no longer passed as subprocess argv from the panel/bot; the Python `ws-stunnel` fallback is allowlisted to port 109.
  - **Services that stay up**: Mieru survives reboot/restart — a oneshot `mita-start.service` re-runs `mita start` at boot and after every restart; DNS Boost rollback now disables the router so SlowDNS cannot stay dead after reboot; Hysteria/Juicity rebuilds take the backup *before* writing the new config and validate it semantically; new SSH accounts get `chpasswd -c SHA512` (Dropbear cannot verify yescrypt, so new accounts failed on ports 109/143).
  - **User management**: `expire-accounts.sh` no longer aborts on the first expired Xray user and no longer deletes the record before the Xray removal; deleting an IKEv2 user now terminates live sessions; panel/bot Delete and Renew now cover every protocol (was SSH/Xray only) and Renew updates the SSH system expiry (`chage`); the panel/bot call the real `addssh.sh`/`delssh.sh` (was the non-existent hyphenated names); WireGuard now has panel/bot (non-interactive) add/delete; GB-locked ZiVPN/IKEv2 users renew correctly in both `users.db` and `users.db.locked`.
  - **Trials**: trial accounts now exist for the four Xray protocols (menu option 6) and for OpenVPN; Xray submenus also gained "List All Accounts" (menu option 7). Shadowsocks links now carry transport/path/TLS (plain `ss://` links could not connect).
  - **Panel/bot**: dashboard shows all 15 protocols; the Tools dropdown and `SERVICES` lists are complete (incl. `stunnel4`, `dropbear-ws`, `stunnel-ws`, `hysteria-server`, `sing-box`, `juicity-server`, `mita`, `strongswan-starter`, `slipstream`); the speedtest button detects Ookla vs speedtest-cli and uses the matching syntax; backup/restore covers all config dirs and restarts the affected services.
  - **Still open (need a decision)**: panel/bot still run as root (no dedicated service user yet); QR codes for Xray accounts and per-user subscription links are still unbuilt.

## v2.51 — new in this version

- **Panel no longer shows the Python SSH-WS fallbacks as "Offline"**: `ws-dropbear` / `ws-stunnel` are installed but deliberately NOT started by default (the Go `dropbear-ws` / `stunnel-ws` already listen on 2082/2096), so listing them in the service status made the panel show "Offline" for services meant to be off. They are removed from the status displays (Web UI, Telegram bot, `tools/services.sh`, `tools/running.sh`) — the fallback files and units stay on disk for manual use.

## v2.50 — new in this version

- **Fixes the update.sh false-fails for dropbear-ws and stunnel-ws**: the `check_svc` patterns expected `127.0.0.1:2082` / `127.0.0.1:2096`, but the Go SSH-WS services bind `0.0.0.0` (all interfaces), so every update falsely reported them FAILED even though they were active and listening. The patterns now match any interface (`:2082 ` / `:2096 `), like the other services. Found live on the Oracle v2.49 update.
- **Web UI Dark / Light mode + professional responsive style**: a theme toggle (topbar on every page, plus the login page) switches between the dark slate theme (default) and a clean light theme with the same violet `#7C3AED` → magenta `#D946EF` accents, persisted in a `autovpn_theme` cookie. All pages look correct in both modes (every hard-coded color converted to theme variables). Style improved throughout: smooth transitions, 44px mobile touch targets, cards that stack cleanly on narrow screens, horizontally scrolling tables, and a polished login page in both themes. No functionality or routes changed.
- **Menu shows the real version**: the banner no longer says a static "Edition V2.0" — it now reads the installed version from `/etc/autoscriptvpn/VERSION` (e.g. `Edition v2.50`) and updates automatically with every release.
- **OpenVPN account creation fixed**: the service could be ONLINE while the easy-rsa PKI was missing, so no account could ever be created (and there was no repair path). `add-openvpn.sh` now diagnoses exactly which PKI piece is missing; interactive mode offers a confirmed PKI repair (new menu option 8 "Repair OpenVPN PKI"), and `install/openvpn.sh` rebuilds a missing PKI on re-run. Also fixed: `.ovpn` bundles now embed pure PEM certs (stripped via `openssl x509`), delete no longer leaves zombie accounts, `delete-user.sh` no longer hides OpenVPN delete failures, and bare `init-pki` no longer hangs on re-run. Every created account now shows clear "HOW TO CONNECT" instructions (OpenVPN Connect / OpenVPN for Android, import the `.ovpn`, UDP 1194) in the terminal and as a comment header in the `.ovpn` file.
## v2.49 — new in this version

- **OpenVPN add-client (full flow)**: OpenVPN finally has user management — `openvpn/add-openvpn.sh` builds a client with easyrsa (`build-client-full`, `--batch`), writes a ready `.ovpn` bundle (CA + cert + key + tls-auth inline, `remote <domain> 1194`), and records the user so list/delete/renew work. New `del/list/renew/show` scripts + an `m-openvpn` submenu wired to main menu option 14 (was status-only). Expiry revokes the cert in batch (one CRL rebuild + one restart). Non-interactive argv mode for panel/bot use.
- **Usage collection + monitoring for the non-Xray protocols**: real per-user counters now wired into `usage-collect.sh` for **Hysteria2** (Traffic Stats API, config now emits a `trafficStats` block with a 600 secret), **Mieru** (`mita get metrics`, Download/UploadBytes per user), and **IKEv2** (`ipsec statusall` CHILD_SA bytes per EAP user). GB limits now actually lock/unlock those three (`.db` line moved to `users.db.locked` + one rebuild per protocol; IKEv2 also drops live SAs). **Reality** was verified already covered by the Xray counters (same VLESS inbound). **AnyTLS/TUIC/Juicity/ZiVPN** have no reliable per-user counter source — they are marked `"usage_available": false` and shown as `n/a` (never proportionally attributed). Web UI usage page + a new Telegram bot Usage screen + CLI `usage.sh` show real GB or `n/a`. Also fixed a latent `set -u` bug where the first over-limit user aborted `check-limits.sh`.
- **Web UI style refresh**: `base.html` overhaul — violet `#7C3AED` → magenta `#D946EF` gradient accents (logo mark, stat-card top bars, login, usage fills), uppercase letter-spaced status pills with a pulsing dot, gradient usage bars (amber ≥70%, red ≥90%/limit), responsive ≤640px breakpoint, polished login page, and a Usage bar column in the Usage/Users tables. No functionality or routes changed; all data fields still visible.
- **Caveats**: Hysteria2 usage stays `n/a` on already-installed servers until the config is regenerated (add a user or re-run `hysteria/rebuild-config.sh`); Mieru metric shape is from upstream docs (fails safe on mismatch); OpenVPN easyrsa commands are untested against a real PKI.

## v2.48 — new in this version

- **All remaining MEDIUM (47) and LOW (40) audit findings fixed** (74 files), all portable (x86_64/Hostinger and ARM64/Oracle):
  - **Permissions**: `users.db` files and private keys (VPN key, IPsec key, ZiVPN key, Easy-RSA server key) are now `chmod 600` at creation, with `chmod 700` on private dirs.
  - **Domain validation**: the installer now validates the domain (and AnyTLS subdomain) with the same regex the Web UI uses, and `setup.sh` exits 1 if `setup_domain()` fails — no more empty-domain installs that break every module downstream.
  - **User counting & menus**: WireGuard list parses only real peer blocks (no more `Copyright`/`NOTE:` phantom users); menu TOTAL counts only VPN users; `GREEN`/`RED` defined in theme.sh so ONLINE/OFFLINE is coloured in all submenus; missing `pause` calls added so tool output is not wiped by `clear`; six submenus now source `lib.sh` (their "Check Log" no longer errors); menu options 13/14 now pause and return to the menu.
  - **Slipstream in the panel**: `slipstream_info()` is now passed to the dashboard and shown as a card (was defined but never displayed).
  - **Update backup**: now covers `/etc/vpn`, `/etc/xray`, and `/root/accounts` (was scripts-only); TUIC reinstall trigger is no longer over-eager; repo-checkout refresh warns loudly instead of swallowing failure.
  - **Config**: nginx `:80` block now has `/trojan-ws`; `ensure_panel_location` checks per-block; stale front-domains/HAProxy comments updated; Reality aborts on an empty public key; SlowDNS listener check uses :5302 when DNS Boost is installed.
  - **Install hardening**: `go build`/`cmake`/`pip` steps now run through `run_with_progress` (bounded, visible); `/root/.profile` is backed up before overwrite; telegram setup re-prompts when the token is empty; `detect_arch()` fails loudly on unknown CPUs instead of silently falling back to amd64; `run_with_progress` timeout now covers `dpkg` too.
  - **User management**: trial usernames are checked for duplicates; `edit-uuid` no longer rejects Trojan/SSWS passwords; SSH `useradd` failures roll back (no orphan users); `wg-add` aborts on an empty server public key and removes the orphan peer on restart failure; `.db` passwords with spaces/special chars are validated at add time; ZiVPN renew preserves limits and rebuilds config; stale VPNACCT iptables rules are removed on delete/expire.
  - **Web UI / bot**: SSH delete checks the `userdel` return code and kills sessions first; `usage_rows()` no longer crashes on a non-numeric limit; bot `/start` clears stale multi-step state; bot backup verifies source dirs first; blank `WEBUI_PORT`/`WEBUI_BIND` in the example config are treated as missing (no more dead panel on 8080).
  - **Uninstall**: `.profile` is no longer wiped (only the auto-menu lines are stripped); torrent `eval` replaced with an argv array.
  - **Still open (need a decision)**: OpenVPN has no add-client flow (menu option 14 is status-only); panel/bot still run as root (no dedicated service user yet); GB limits remain SSH/Xray-only (documented, not implemented for .db protocols).

## v2.47 — new in this version

- **Fixes the v2.46 update.sh false-fails**: `udpgw` is now checked on TCP (it listens on TCP 127.0.0.1:7300, not UDP); the Telegram bot check/restart is skipped when no token is set; SlowDNS is checked on :5300 without DNS Boost and :5302 with it; `stunnel4` is now restarted and checked; the nginx check requires 127.0.0.1:10443 (HAProxy's own :443 can no longer mask a dead nginx); deliberately disabled services are no longer restarted.
- **Usage counting fixed**: `usage-collect.sh` now preserves all `last_*` counters on every write (it used to drop them, so each run counted the full cumulative counter again and GB limits falsely locked users). Also fixed a latent bug where totals were written to `usage/.json` instead of the user's file.
- **Panel/bot SSH creation fixed**: `addssh.sh`/`delssh.sh` are now argv-driven (no prompts), the panel/bot call the real scripts, and the fallback uses `/bin/bash` (not `/bin/false`), adds the VPNACCT iptables rule, and removes sessions/rules/files on delete. SSWS users locked by a limit can now be unlocked (the unlock restores the `method`).
- **Supply-chain verification**: new `install/checksums.sha256` + `verify_sha256()` — pinned SHA-256 hashes are verified before installing Xray/Hysteria/Juicity/ZiVPN/Mieru/Dropbear/BadVPN/UDP-Custom/sing-box binaries (31 hashes pinned, no `TODO` entries). UDP Custom arm64 (branch `main`) and ZiVPN ARM retain warn-only (`soft`) checks. Official Slipstream verification is fatal on failure; its fallback remains unverified. `curl | sh` for acme.sh is gone — the pinned v3.1.1 source archive is downloaded, checked for the expected layout, and installed from disk.
- **Panel security**: `/panel/` is served only over HTTPS (443); session cookies now have Secure/HttpOnly/SameSite=Lax; login rate-limiting (5 failures / 15 min → 15-min per-IP lockout); backup restore Zip Slip fixed (member validation, restricted to etc/xray|etc/vpn|etc/wireguard). The placebo Edit Ports form was removed.
- **Re-run safety**: WireGuard and ZiVPN re-runs no longer wipe users/peers (existing keys/configs reused); SlowDNS build failure, HAProxy enable failure, and DNS Boost/Slipstream SOCKS failures are now fatal instead of silently DONE; Xray backs up config.json and re-issues expired/wrong-domain certs; `--force` resets install-state and stops HAProxy first.
- **Juicity + AnyTLS verification**: cert check before start, listener verify after (UDP 8443 / 127.0.0.1:14443 + `sing-box check`); AnyTLS no longer silently falls back to the main-domain cert on expansion failure.
- **IKEv2 on Oracle fixed**: NAT rules now use the detected default interface (Oracle uses `ens3`, not `eth0`); RSA-cert reuse checks expiry; verify checks the CA chain and key match. SSH trial accounts now use `/bin/bash` with expiry tomorrow. WireGuard list/delete no longer shows phantom users or deletes the wrong peer. Uninstall now removes all five newer services (hysteria, sing-box, juicity, mita, strongswan), their binaries/configs, leftover firewall rules, and the notify cron.

## v2.46 — new in this version

- **The services below are now verified listening after install/update, not just "active"**: the full-script review found 8 more cases of the same failure class (a service assumed running but never verified). All fixed portably (same pattern on x86_64/Hostinger and ARM64/Oracle). (nginx and Xray are the exception: they are only checked for active state via `enable_service` — neither verifies its listener after starting.)
  - **IKEv2**: the RSA certificate is now verified (exists, not expired, covers the domain) before strongSwan starts — a failed cert issue no longer leaves clients unable to authenticate while the install reports success.
  - **update.sh**: after restarting ~20 services it now checks each one's state + listener and reports exactly which ones failed, instead of printing "Updated" with a service down.
  - **HAProxy**: if `enable()` fails after nginx was moved to loopback, it now restores nginx to the public ports before exiting — public 80/443 no longer go dark on a failed enable.
  - **Hysteria2 + TUIC**: both verify the Let's Encrypt cert exists before starting, and verify their listener after (UDP 443 / UDP 9443 + `sing-box check`).
  - **DNS Boost + Slipstream**: Xray is now backed up before the config change and verified active + SOCKS 10808 listening after the restart, restoring the backup on failure (the Reality pattern).
  - **SlowDNS, WireGuard, OpenVPN, ZiVPN, SSH, Web UI**: each now verifies its listener after starting (UDP 5300/51820/1194/5667, SSH ports, 127.0.0.1:18080).
  - **AnyTLS**: the haproxy restart is now guarded (only when haproxy is actually running) — no longer a silent no-op on fresh installs.
  - **Direct apt/dpkg calls** (mieru, ssh) now go through `run_with_progress` (stdin /dev/null + timeout + noninteractive), so no conffile prompt can block.

## v2.45 — new in this version

- **Stunnel no longer dies silently when the certificate is not ready yet**: on a fresh install stunnel4 failed on its first start because the Let's Encrypt cert did not exist yet, and it never retried — SSH over TLS was dead while the install reported success. `install/stunnel.sh` now waits up to 60s for `/etc/xray/cert.crt` + `/etc/xray/private.key` to appear, then starts stunnel and **verifies** it is actually listening on 127.0.0.1:10444 (retrying a few times). If the cert never appears it fails the module with a clear message instead of a silent dead service.
- **Mieru server is now started after the daemon, not before**: `mita start` is a runtime command whose "started" state does not survive a daemon restart, but the installer ran it and then restarted the daemon — so the server ended up STOPPED with no listener on TCP 9443. `install/mieru.sh` now starts the daemon first, then runs `mita start`, then **verifies** TCP 9443 is listening (retrying a few times). If it still does not listen it prints the mita status and a clear error.

## v2.44 — new in this version

- **HAProxy can no longer silently stay down after a fresh install**: on the user's own solo fresh install (v2.43), HAProxy showed OFFLINE in the menu even though its config was valid and ports 80/443 were free moments later. Root cause: `enable()` ran `systemctl restart haproxy` and trusted it — but the process died on "Address already in use" because nginx's old workers had not fully released :80/:443 yet, and after 5 rapid failures systemd rate-limited further starts ("Start request repeated too quickly"), so the front door stayed down while the install carried on. Fix: `enable()` now clears any previous failure state (`systemctl reset-failed`), stops/starts HAProxy instead of a bare restart, **verifies** it is actually listening on :80 and :443, and retries up to 3 times before giving up — and if it still fails it prints exactly what is holding the ports (`ss -tlnp`) instead of a bare error. Verified live on the user's Hostinger server: HAProxy now ACTIVE on :80/:443.

## v2.43 — new in this version

- **Install can no longer spin forever on a prompt**: the Web UI admin-password prompt used to loop until a non-empty password was typed — with stdin from `/dev/null` (unattended run) `read` returns EOF instantly with an empty value, so it printed "Password must not be empty" ~32,000 times a second and grew the install log to 384 MB in minutes. Now, when there is no terminal to ask on, it generates a random 16-character admin password and prints it clearly (change it after first login), and it also accepts a `WEBUI_PASS` environment variable. The same EOF fail-fast guard was added to the domain prompt (`setup_domain`) and to the Telegram token/chat-ID prompts in Tools → Telegram Settings.
- **dpkg conffile prompts can no longer block the install**: when a package ships a config the script already rewrote (e.g. the `haproxy.cfg` the HAProxy module generates), dpkg asks which version to keep — with stdin from `/dev/null` the answer is EOF and the install aborts. `setup.sh` now writes `/etc/apt/apt.conf.d/99-autovpn-pro` forcing `--force-confdef` + `--force-confold` (keep the script-managed version, no prompt). This was the second failure in the same fresh-install run: the Web UI dependencies install aborted on the haproxy conffile prompt.

## v2.42 — new in this version

- **Install can no longer stall on a terminal read**: every command run through `run_with_progress` now gets stdin from `/dev/null`. Root cause of the fresh-install stall: GNU `timeout` runs its command in a background process group, and a background process that reads from the terminal gets SIGTTIN and stops (state `T`) — on a fresh Hostinger install the Base packages step stalled twice at "Processing triggers for libc-bin" with `apt` sitting stopped and load 0.00, diagnosed live on the server (`ps` showed apt in state `T`, wchan `do_signal_stop`, in a different process group than the foreground `tee`). With stdin from `/dev/null` no read can ever block or stop the install. The stuck install was recovered by killing the stopped `apt`/`timeout` and running `dpkg --configure -a`.

## v2.41 — new in this version

- **Install output is live now**: `run_with_progress` no longer hides the command behind a braille spinner — it streams the command's real output to the terminal as it happens (which package is downloading, what is being unpacked, ...), so the user always sees the actual operations instead of a lone step label. The full output is still saved to `/root/log-install.txt`, and the step still ends with a ✔/✗ summary line with the elapsed time. The spinner is gone because on the user's phone terminal it rendered as a garbled wall of repeated "Base packages —" lines and hid the real progress, so a slow step looked stuck.
- **apt can never hang on a prompt**: every apt/apt-get call now runs with `DEBIAN_FRONTEND=noninteractive` (also exported by `setup.sh`), so a debconf question — e.g. iptables-persistent asking whether to save the current rules — can no longer stall the install waiting for an answer nobody can see. This was the likely cause of the "Base packages" step stalling for minutes on a fresh Hostinger install with no visible progress.

## v2.40 — new in this version

- **IKEv2 fixed**: IKEv2/IPsec (StrongSwan) did not work on any client — Android native dialog and the strongSwan app both failed. Two root causes: (1) **no RSA certificate existed at all** — `install/ikev2.sh` used acme.sh `--key-type rsa`, which acme.sh v3.1.8 does not recognize, and the error was swallowed by `2>/dev/null`, so the install "succeeded" while no cert was ever issued. Fixed to `--keylength 2048`. (2) **Incomplete certificate chain** — strongSwan only loads the FIRST certificate from a multi-cert file, so the Let's Encrypt "Generation Y" chain (leaf ← YR2 ← Root YR) left Root YR unloaded and clients failed with `no trusted RSA public key found`. New `ikev2/deploy-cert.sh` splits the chain into one file per CA cert and reloads strongSwan; renewals re-split automatically via `--reloadcmd`. Verified end-to-end with a real `charon-cmd` IKEv2 EAP-MSCHAPv2 handshake (server sends 3 certs, EAP succeeds, IKE_SA + CHILD_SA established).

## v2.39 — new in this version

- **V2Ray gRPC fixed**: gRPC (VMess/VLESS/Trojan/Shadowsocks over gRPC on port 443) did not work on any client. Root cause: the nginx TLS listener had no HTTP/2 enabled, so it never negotiated h2 and gRPC — which requires HTTP/2 — could not start. Fixed by adding `http2` to the TLS listen lines in the nginx template (`config/xray.conf`) and to the port-move sed commands in `install/xray.sh` and `tools/haproxy.sh` (enable/disable both directions). Verified end-to-end with a real Xray client: VLESS-gRPC returns HTTP 200, and the server access log shows `[vless-grpc >> direct]`.
- **TUIC test user restored**: the TUIC test user `abdo` was missing from `/etc/sing-box/tuic-users.db` (only `abdelrahman` was present), so the TUIC link handed out for testing could never authenticate. The user was re-created on the live server with the same UUID/password as the link already given, and the sing-box config was rebuilt — the link now works. (The `tuic/add-tuic.sh` script itself was correct; the user had simply never been created.)

## v2.38 — new in this version

- **Telegram bot setup from the menu** (Tools → `9` Telegram Settings): enter the bot token (from @BotFather) and chat ID (from @userinfobot) right in the menu — no file editing. It writes `/etc/vpn/telegram.conf`, enables and starts the bot, and reminds you to press `/start` on the bot.
- **Change Server DNS** (Tools → `11`): a numbered list of preset resolvers — AdGuard Ad Blocking (94.140.14.14), AdGuard Family Protection, Cloudflare (1.1.1.1), Google (8.8.8.8), Quad9 (9.9.9.9) — plus a Custom DNS entry. The choice is saved in `/etc/vpn/dns.conf` and applied to the server itself and to the DNS pushed to VPN clients (WireGuard peer configs, OpenVPN), so everyone connected gets ad-blocking when an AdGuard preset is chosen. New WireGuard accounts use the saved DNS automatically.
- **Torrent Support toggle** (Tools → `12`): enable or disable torrent downloading. When disabled, iptables rules (tagged `autovpn-torrent-block`) block the BitTorrent ports 6881–6889 and the BitTorrent handshake for VPN clients. Best-effort filtering: encrypted/obfuscated torrent traffic cannot be fully blocked this way. The setting is saved in `/etc/vpn/torrent.conf` and survives reboot.
- **Install Resume**: re-running `./setup.sh` after an interrupted install resumes where it left off — completed modules are skipped, only failed or never-run steps run again. Progress is tracked in `/etc/vpn/install-state`. Use `./setup.sh --force` to start over from scratch.
- **Install UX polish**: apt steps are time-bounded (no more silent hangs), the spinner always shows its label, service activation is polled instead of checked once (no false OFFLINE), and the end-of-install table lists every service with its real ACTIVE/OFFLINE state (including stunnel4, slowdns2, dns-router, Slipstream, Juicity, Mieru, IKEv2, Reality, TUIC, mKCP/XHTTP-H3).
- **Manage Services** (main menu → `27`): every service listed numbered with its real ONLINE/OFFLINE state; pick one to restart it, disable it (stop + disable), or enable + start it.
- **Mieru fixed**: the `mita` service was down because its system user had been deleted (systemd 217/USER) and the live config had no users. The installer now recreates the `mita` user/group if missing, and the live server was repaired (user recreated, config rebuilt from `/etc/mieru/users.db`, proxy RUNNING on TCP 9443).

Open the menu any time after installation:

```bash
menu
```

or:

```bash
vpn
```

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
from menu 25. See INSTALL.md section 7.

## What changed vs AutoscriptXRAY

- **English only.** Every non-English word in the old repo was replaced
  with English (for example the old words for "minutes", "seconds",
  "validate old config", "get server info" and "restarted"). The
  project contains zero non-English words in user-visible text,
  comments or code strings.
- **Uninstall fixed.** `uninstall.sh` now removes every service, unit,
  binary, config, menu entry, cron job and iptables rule the installer
  creates, and restores the Nginx default site, the stock `/root/.profile`
  and the default SSH banner.
- **ISP fixed.** The menu header used to show `(unknown)`. `get_isp()`
  now tries five free no-key IP-info APIs in order (ip-api.com,
  ipwho.is, ipinfo.io, freeipapi.com, ipapi.co), each with a 4-second
  timeout, caches the answer per IP for 7 days, and falls back to
  `(unknown)` without ever hanging the menu.
- **V2Ray UUID editing.** Every VMess/VLESS/Trojan/Shadowsocks menu has
  an "Edit UUID" option: pick a user from a numbered list, enter a new
  UUID (validated), confirm with the old and new UUID shown, and the
  UUID is updated in every inbound of that protocol, in the user
  record, and Xray is restarted. Expiry and limits are untouched.
- **SSH limits.** Creating an SSH user asks for days, a data limit in GB
  (0 = Unlimited) and max simultaneous connections (0 = Unlimited).
  Expiry is enforced by account expiry plus a daily cleanup; data is
  enforced from real iptables counters checked every 10 minutes
  (account locked at the limit, unlocked when the limit is raised);
  connections are enforced at login and by a 10-minute sweep that ends
  sessions over the limit. Renew-by-days and delete-by-numbered-list
  (with a `Verified:` line) are included.
- **Online users are real now.** The old menu counted registered users
  and guessed online users from raw log lines. See
  [How online users are counted](#how-online-users-are-counted).
- **Usage monitoring.** Per-client GB limit / GB used / GB remaining for
  SSH and V2Ray accounts, in the menu (Tools → Usage), in the web UI
  (dedicated Usage section with GB-limit mode) and from the same real
  counters the limits use. See [How usage is measured](#how-usage-is-measured).
- **Web UI.** Flask panel at `https://<domain>/panel/` controlling
  everything the menu does. **Telegram bot.** Inline buttons only
  (`/start` is the only command), restricted to the configured chat ID.
- **HAProxy, OpenVPN, SlowDNS.** These three are original modules written
  for AutoVPN-Pro — the AutoscriptXRAY base has no HAProxy, OpenVPN or
  DNSTT/SlowDNS at all. All downloads still use the old repo's exact
  release URLs (see [Downloads](#downloads)); no release version or URL
  was changed.
- **Hysteria2.** A QUIC/UDP protocol on UDP 443, reusing the same Let's
  Encrypt certificate as Xray. It does not conflict with TCP 443
  (HAProxy/nginx) because it is UDP-only. Per-user passwords, managed
  from menu option 18, with `hysteria2://` links for Hiddify, NekoBox,
  Streisand and Shadowrocket. The installer adds an iptables ACCEPT
  for UDP 443 before the udp-custom catch-all DNAT, or Hysteria2
  traffic would be swallowed by it (same fix as ZiVPN/WireGuard/OpenVPN).
- **AnyTLS.** A TLS-based protocol on TCP 443, served by sing-box,
  routed by HAProxy on a dedicated subdomain SNI (e.g.
  `anytls.<domain>` — the installer asks for the domain, default
  `anytls.<domain>`; create its DNS A record first and the installer
  expands the Let's Encrypt certificate to cover it). This name must
  differ from the main domain and match the certificate. HAProxy routes
  it as TLS passthrough before inspecting other TLS traffic. Per-user passwords,
  managed from menu option 19, with `anytls://` links. The SNI must match
  the subdomain certificate; carrier billing depends on the operator and plan.
- **Juicity, Mieru, TUIC, IKEv2, mKCP, XHTTP-H3.** Additional protocols;
  IKEv2 is an optional addon, while the others are installed by default.
  **Juicity** (menu 20) is a QUIC/UDP proxy
  on UDP 8443 with per-user UUID + password and `juicity://` links
  (Shadowrocket / NekoBox / Stash). **Mieru** (menu 21) is an
  obfuscation protocol on TCP 9443 whose traffic looks like random
  data, with no certificate or SNI (official Mieru app / Clash
  Meta). Protocol choice does not establish carrier billing eligibility. **TUIC** (menu 22) is a QUIC/UDP proxy on UDP 9443 as a
  sing-box inbound, sharing the AnyTLS instance and certificate
  (Hiddify / NekoBox / sing-box / Clash Meta). **IKEv2/IPsec**
  (menu 23, StrongSwan) needs no app at all — iOS, Android, Windows
  and macOS have a native IKEv2 client; it uses a separate RSA
  certificate (iOS rejects the main ECC cert) and UDP 500 + 4500.
  **mKCP** adds VMess (UDP 16491) and VLESS (UDP 16492) inbounds to
  Xray — every VMess/VLESS user works over mKCP automatically, with
  the link printed in the account display (v2rayNG / v2rayN /
  Hiddify). **XHTTP-H3** adds a VLESS-over-HTTP/3 inbound (UDP
  16493) — Xray's replacement for the old standalone QUIC transport,
  which was removed in Xray v24.9.30. All six are documented with
  their app in [INSTALL.md](INSTALL.md) section 7.
- **One-command update.** Tools → Update AutoVPN-Pro downloads the
  latest release, backs up the current install, and replaces the
  scripts in `/etc/autoscriptvpn` and refreshes managed transports,
  gateway listeners and the certificate deployment hook. Existing account
  records are retained; the backup includes managed service configurations.
  Files and prior service states are recovered on reported failures; package,
  ACME and live firewall effects are outside that recovery boundary.
- **Telegram notifications.** Every 6 hours the server alerts the
  admin when a user reaches 80% or 100% of their data limit, or when
  an account expires in 3 days or less. Needs the Telegram bot
  configured. At most one message per user per condition per day.
- **SSH account editing.** The SSH menu has an Edit option (10):
  change the password, the data limit in GB, the max connections, or
  the expiry (remaining days, a date, or unlimited).
- **Installer hardening (from real installs).** Installer logs go to
  stderr so `setup_domain()` can never corrupt the domain string;
  config files are installed 644; OpenVPN config lands in
  `/etc/openvpn/server/` where systemd looks; `read` under `set -e`
  is always guarded with `|| true`; a failed module warns and the
  install continues, and the menu is always installed.

## How online users are counted

No number is invented. When nothing is connected, the menu shows 0.

| Protocol | Method |
| -------- | ------ |
| SSH | `who` — real logged-in sshd sessions. A user is online while at least one sshd session exists. Per-user session counts come from the same source. |
| Xray (VMess/VLESS/Trojan/Shadowsocks) | `/var/log/xray/access.log`, last 15 minutes. Read the trailing `email: username` on accepted connections; brackets contain routing tags (`[inbound >> outbound]`). Count distinct usernames with traffic in the window, not concurrent sessions. |
| WireGuard | `wg show wg0 latest-handshakes` — a peer is online when its last handshake was within the last 180 seconds. Usernames come from the `# username` comments in `wg0.conf`. |
| OpenVPN | `/etc/openvpn/server/openvpn-status.log` — `CLIENT_LIST` rows. |
| ZiVPN / UDP Custom / BadVPN / SlowDNS | No per-user session table exists, so these report nothing (never a fake number). |

## How usage is measured

| Account | Source |
| ------- | ------ |
| V2Ray | The Xray statistics API. The config enables `stats` + per-user uplink/downlink and an `api` inbound (dokodemo-door, 127.0.0.1:10085). `tools/usage-collect.sh` parses JSON `.stat[]` entries named `user>>><email>>>traffic>>>uplink` and `>>>downlink` every 5 minutes. |
| SSH | iptables owner-match accounting. Chain `VPNACCT` (jumped to from OUTPUT) has one rule per user (`-m owner --uid-owner <uid> -j RETURN`). The rule's byte counter is outbound bytes sent by that user's processes. Owner match cannot count inbound traffic — this is documented, not hidden. |

Counters reset when a service restarts or the server reboots, so the
collector stores the last-seen counter per user and adds only the delta
to a persistent total in `/etc/vpn/usage/<user>.json`. GB used =
used bytes / 1073741824. GB remaining = limit − used (0 when exceeded,
"Unlimited" when the limit is 0). The same total drives data-limit
enforcement.

## Limits — honest enforcement

- **Expiry:** exact. `useradd -e` sets the account expiry, and
  `tools/expire-accounts.sh` (daily 03:00) removes expired accounts.
- **Data:** measured by the real counters above, checked every 10
  minutes by `tools/check-limits.sh`. At the limit the account is
  locked (SSH: `usermod -L` + sessions killed; Xray: client removed
  from the config, record kept). Raising the limit unlocks it on the
  next run.
- **Connections:** SSH only. Checked at login by
  `/etc/profile.d/vpn-limit.sh` (the login is refused over the limit)
  and by the 10-minute sweep, which ends the newest sessions over the
  limit. Xray has no persistent session table, so no connection limit
  is enforced for Xray users.

## ISP lookup — APIs used

Free, no key required. Tried in order, 4-second timeout each, cached
7 days per IP:

| # | Provider | Request | Field used |
| - | -------- | ------- | ---------- |
| 1 | ip-api.com | `GET http://ip-api.com/json/{ip}?fields=status,isp` | `isp` (JSON, `status` must be `success`; free tier is HTTP only, 45 req/min) |
| 2 | ipwho.is | `GET https://ipwho.is/{ip}` | `connection.isp` (JSON; free tier 10,000 req/month) |
| 3 | ipinfo.io | `GET https://ipinfo.io/{ip}/json` | `org` (JSON; the `AS<number> ` prefix is stripped; free tier 50,000 req/month) |
| 4 | freeipapi.com | `GET https://freeipapi.com/api/json/{ip}` | `asnOrganization` (JSON; this API has no `isp` field) |
| 5 | ipapi.co | `GET https://ipapi.co/{ip}/org/` | plain-text organisation name |

If all five fail or are rate-limited, the menu shows `(unknown)`.

## Downloads

See `BACKUP-DEPS.md` for the source inventory, pinned versions, floating
URLs and checksum exceptions. Key installation sources include:

- Xray: pinned v26.11.9 from `XTLS/Xray-core`; archive names vary by architecture.
- AutoscriptXRAY release `deps-v2`
  (`https://github.com/PacketBreaker/AutoscriptXRAY/releases/download/deps-v2/`):
  `dropbear-bin_2019.78-2build1_amd64.deb`,
  `dropbear_2019.78-2build1_all.deb`,
  `udp-custom-linux-amd64`, `udp-zivpn-linux-amd64`
  (`badvpn-udpgw` is still shipped there and still pinned, but is no longer
  installed — see the next bullet)
- badvpn-udpgw (amd64 + arm64): Rust drop-in rewrites, tried in order —
  `Dean6767/RustBadVpnUdpgw` v0.2.0, then `azziz1601/badvpn-udpgw-rs`
  v1.2.0, then a build from the `ambrop72/badvpn` C source. armv7 has no
  Rust build, so it uses the C build directly. Approved by the user on
  2026-12-07. All four downloaded assets matched published SHA-256 hashes.
  Both ARM64 implementations passed CLI/startup checks with the service
  flags; amd64 execution and end-to-end client interoperability still
  need VPS testing. Candidates must pass a timed `--help` check before
  installation. The unit, binary path and port remain unchanged.
- DNSTT: built from the Bam Software git source only
  (`https://www.bamsoftware.com/git/dnstt.git`). The old repo has no
  DNSTT method at all, and the `dnsgt/dnstt` GitHub repository has no
  releases — a GitHub-release download of DNSTT always fails with 404.
- Other protocol cores and toolchains: the upstream releases and source
  archives listed in `BACKUP-DEPS.md`; system packages come from apt.

## Transport note: SSH "WebSocket" services

The SSH WS services (`sshws/ws-dropbear.py`, `sshws/ws-stunnel.py` and
the Go variants in `internal/go/`) implement a minimal HTTP `101
Switching Protocols` upgrade tunnel, the kind injector-style clients
such as HTTP Injector or KPN Tunnel expect. They do not implement
RFC 6455 WebSocket framing, so standards-compliant WebSocket clients
are not interoperable with them. The Xray protocols are served by
Xray-core behind NGINX with proper upgrade handling and are unaffected
by this limitation.

### Bundled transport dependencies and checks

Reviewed on 2026-12-07: both Go programs use only the Go standard library;
there are no third-party Go modules. `internal/go/go.mod` and `ensure_go`
require Go 1.27.4 or newer. Version 1.27.4 was the latest stable release
in the official go.dev metadata on that date. Installer downloads are
pinned with official SHA-256 values for all three supported architectures.
A toolchain must pass verification before replacing the existing tree;
if installation and rollback both fail, the previous tree is retained
and its recovery path is reported. Unsupported or unavailable toolchains
leave the bundled Python fallback available.

The Python services also use only the standard library and run with the
distribution-provided `/usr/bin/python3`; security updates for that runtime
come from the distribution package manager. No pip dependencies are needed
for these transports. This does not replace the system Python interpreter.

Both implementations read the HTTP headers, return `101` with `Upgrade`
and `Connection`, and relay raw SSH bytes. `Sec-WebSocket-Accept` is added
when a client sends `Sec-WebSocket-Key`; keyless legacy clients remain
supported. Direct TCP 2082 is WS without TLS; direct TCP 2096 is WSS
with TLS 1.2 or newer, forwarding only to Dropbear on `127.0.0.1:109`.
NGINX also exposes SSH WS on TCP 80 and SSH WSS on TCP 443, using the
plain 2082 backend after terminating TLS. Use path `/` for both, or
`/ssh-wss` for WSS on 443, and the certificate domain as TLS SNI.
Header bytes and lines, handshake duration, concurrent connections, idle
reads and blocked writes are bounded, with a one-hour idle deadline.
Early payload and plaintext TCP half-close are preserved; TLS closes the
encrypted stream at EOF. Activity in either direction refreshes the timer.

Run the bundled regression tests from the repository root:

```bash
(cd internal/go && go test -count=1 -timeout=30s ./... && go vet ./...)
python3 -m unittest discover -s sshws -p 'test_*.py' -v
```

The review also passed a Go vulnerability scan and Linux cross-builds
for amd64, arm64 and armv7. A race-detector run requires a supported Go
host; Android/arm64 does not support it. A fresh-VPS install, systemd
activation and real injector-client interoperability still need testing.

### CLI and Telegram multi-core account management

The CLI and Telegram bot manage the existing split: Xray for
VMess/VLESS/Trojan/Shadowsocks (including the existing VLESS transports),
and sing-box for AnyTLS/TUIC. The bot main menu has separate **Xray Users**
and **Sing-box Users** entries. The third-party 3x-ui panel keeps its own
default Xray; these tools do not manage its files or core.

For AnyTLS and TUIC, both interfaces support create, one-day trial, list,
renew, delete and account/import-link display. CLI protocol submenus add
**8 — Account / Link**. The bot generates passwords automatically; the
CLI can also accept an alphanumeric password. Each username still belongs
to one protocol. This does not create one account spanning both cores.

The shared implementation is tools/singbox-users.sh plus its standard
library Python backend. Noninteractive examples on an installed server:

```bash
bash /etc/autoscriptvpn/tools/singbox-users.sh list anytls
bash /etc/autoscriptvpn/tools/singbox-users.sh trial tuic
bash /etc/autoscriptvpn/tools/singbox-users.sh renew anytls alice 30
bash /etc/autoscriptvpn/tools/singbox-users.sh show anytls alice
```

The bot sends JSON over stdin; an optional CLI password uses
AUTOVPN_SINGBOX_PASSWORD rather than argv. Account operations, expiry and
both rebuild wrappers share /etc/sing-box/.users.lock with a bounded wait.
Each writer rereads state while locked. Config candidates, DB changes and
metadata are staged privately; validation runs before installing the
config. Failed writes or service restarts restore previous files, and a
failed restore retains a private recovery file with its path in the error.
Renewal synchronizes DB and metadata expiry without restarting the core.
The installer uses a validated rebuild with its service restart deferred.
Other sing-box settings and inbounds are retained; the managed inbound
user arrays come from the active protocol databases.

This lock covers these sing-box account paths, not arbitrary manual edits,
backup restores, other metadata writers or Xray operations. Run installers,
restores and cross-protocol changes serially. Multi-file rollback handles
reported failures; it is not crash recovery for power loss or forced kills.
AnyTLS/TUIC per-user traffic and connection counters remain unavailable, so
no GB/connection limit or unified cross-core quota is claimed.

```bash
python3 -m unittest discover -s tests -p 'test_singbox.py' -v
```

Sandbox tests cover both account protocols, CLI prompts and JSON mode, bot
confirmation flows, expiry, concurrent account processes, failed validation,
partial writes, restart failures and recovery. Service and Telegram calls
are simulated; real VPS/systemd and external-client tests remain necessary.

### Xray regression checks

The 2026-12-07 review fixes JSON statistics parsing, access-log identity
parsing, mixed-protocol expiry batches, case-sensitive Trojan/Shadowsocks
password edits, record-write failures, and configuration rollback. CLI,
panel and bot stage private configs before replacing the live file. The
installer validates its merged candidate before installation and preserves
deliberately empty client arrays. Inbound tags, ports and download sources
are unchanged.

```bash
python3 -m unittest discover -s tests -p 'test_xray.py' -v
# Optional: use the verified Xray binary already installed on the test host.
XRAY_TEST_BINARY=/usr/local/bin/xray python3 -m unittest discover -s tests -v
```

Sandbox tests cover account operations, persistent traffic deltas/resets,
expiry, identity parsing and failed config application. Optional native
tests remap listeners to loopback and use a temporary certificate; their
certificate pin and narrow loopback target exception exist only in test
configs. The standalone Xray test bypasses NGINX/HAProxy; the gateway
test below exercises that chain. Neither exercises systemd or external clients.
Xray read-modify-write operations across the CLI, panel, bot and cron are
not yet serialized; perform Xray account/config mutations serially. The
sing-box account lock described above does not serialize Xray writers.

## Gateway routing and certificates

Public TCP 80 goes through HAProxy to NGINX on loopback 10080. On TCP
443, the dedicated AnyTLS SNI goes directly to sing-box on 14443 with TLS
passthrough. Other TLS connections terminate on loopback 10445 for byte
inspection: HTTP/1 and HTTP/2 go to NGINX TLS on 10443; raw SSH goes to
stunnel TLS on 10444 and then Dropbear 109. Server-first SSH waits up to
two seconds for dispatch. ALPN alone does not decide whether a client is SSH.
NGINX handles the existing WS paths and gRPC service names.

HAProxy verifies certificates on its encrypted NGINX/stunnel connections;
its backend trust bundle includes system roots for ACME fullchains that
omit the root CA. NGINX accepts PROXY v2 only on the loopback gateway
listeners and overwrites client-supplied forwarded IP headers. Disabling
the gate restores NGINX public listeners without requiring PROXY protocol.
Use a certificate-matching SNI; routing an unrelated name does not make
that name a valid TLS identity or guarantee a carrier-specific data bundle.

ACME writes its incoming key/fullchain to private staging under
/etc/vpn/tls. tools/gateway.py validates the key pair, validity and managed
names before promoting live copies. It reloads active NGINX/HAProxy and
restarts active stunnel, SSH WSS, Xray, sing-box, Hysteria1/2 and Juicity
consumers. Inactive services stay inactive. Manual renewal preserves all
existing DNS SANs and the configured AnyTLS name; wildcard SANs need DNS
validation and are refused by this HTTP-01 flow rather than silently removed.
The installer self-signed fallback also preserves managed DNS SANs and uses
this deployment transaction; clients still need an explicitly trusted certificate.

Gateway and certificate operations share /run/lock/autovpn-gateway.lock.
Reported validation/apply failures restore previous files and service state;
a failed restore retains private recovery files and reports their location.
This is not power-loss recovery. Run installers, domain changes and manual
configuration edits serially, and avoid account changes during installation.
AnyTLS/TUIC installers restore the shared core binary, config, unit, protocol
settings and service state after failure; account databases are retained.
ZiVPN and the UDP Custom restart hook share
a separate NAT lock and reapply direct protocol exceptions before catch-all
rules; kernel/netfilter behavior still needs a real VPS test.

```bash
python3 -m unittest discover -s tests -p 'test_gateway.py' -v
python3 -m unittest discover -s tests -p 'test_udp_gate.py' -v
python3 -m unittest discover -s tests -p 'test_singbox_install.py' -v
# Optional sandbox checks; reuse trusted, locally installed binaries.
GATE_NATIVE_BIN_DIR=/usr/sbin XRAY_TEST_BINARY=/usr/local/bin/xray \
  GATE_SLOW_TEST=1 python3 -m unittest discover -s tests -p 'test_gateway_native.py' -v
```

The native gateway fixture uses remapped ports, a root/intermediate/leaf
certificate chain, real HAProxy/NGINX/stunnel, and authenticated Xray clients
for WS/WSS/gRPC. It checks IPv6 when available, HTTP/2 and WSS without ALPN,
raw SSH, overwritten IP headers, Python direct TLS, and optionally more than
60 seconds of idle time. AnyTLS SNI routing uses a TLS fixture, not a real
AnyTLS client. systemd, live ACME/DNS, kernel firewall rules, and injector
clients still require fresh-VPS verification.

## Debugging

Check listening ports:

```bash
ss -tulpn
```

Check NGINX:

```bash
nginx -t
systemctl status nginx
```

Check XRAY:

```bash
xray -test -config /etc/xray/config.json
systemctl status xray
```

Check SSH WS:

```bash
systemctl status dropbear-ws
systemctl status stunnel-ws
```

Check the UDP tunnels:

```bash
systemctl status udp-custom
systemctl status udpgw
```

Check usage collection:

```bash
bash /etc/autoscriptvpn/tools/usage-collect.sh
cat /etc/vpn/usage/*.json
```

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
* A second (NS) domain is required for SlowDNS — see [INSTALL.md](INSTALL.md)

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
