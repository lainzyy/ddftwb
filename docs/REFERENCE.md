<!-- 2026//ddftwb -->
# Reference

How the pieces fit together once the server is up: where every number
in the menu comes from, what the limits really enforce, which
binaries are downloaded from where, what the SSH `WebSocket` services
actually speak, how the gateway routes and certificates are deployed,
and the commands to debug a running box.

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
  their app in [INSTALL.md](../INSTALL.md) section 7.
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

