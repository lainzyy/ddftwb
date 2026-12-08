# 2026//ddftwb
# Shared contract — AutoVPN-Pro v2 (read this first, follow it exactly)

Project: fresh VPS VPN script, violet-to-magenta theme, English ONLY (zero
non-English words anywhere), copyright in EVERY file:
"2026//ddftwb"

## Sourcing rule (user correction, binding)

This is ONLY an improved copy of the old AutoscriptXRAY repo. All binaries
and downloads use the old repo's EXACT files, URLs and methods — nothing
is switched to another upstream and no release version or URL is changed:
- Xray: https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-64.zip
- AutoscriptXRAY release deps-v2 (https://github.com/PacketBreaker/AutoscriptXRAY/releases/download/deps-v2/):
  dropbear-bin_2019.78-2build1_amd64.deb, dropbear_2019.78-2build1_all.deb,
  badvpn-udpgw, udp-custom-linux-amd64, udp-zivpn-linux-amd64.
- Everything else comes from the system package manager (apt) or is
  written originally for this project. No other repo or upstream is used.
- NOTE (verified 2026-11-30): the old repo contains NO DNSTT/SlowDNS,
  NO OpenVPN and NO HAProxy at all. Those three modules are original code
  written for this project because the brief requires them; DNSTT is built
  from the Bam Software git source, the only DNSTT source this project
  has ever used.
- NOTE (user-approved new upstreams, same pattern as Hysteria2/AnyTLS/
  Juicity/Mieru/TUIC): Slipstream (Mygod/slipstream-rust, v2.37) is a
  new upstream the user explicitly approved on 2026-12-03. Its
  prebuilt server binary comes from the Mygod releases (v0.1.1),
  fallback AliRezaBeigy/slipstream-rust-deploy. Nothing else in the
  sourcing rule changed.
- NOTE (user-approved badvpn-udpgw swap, 2026-12-07): for amd64 and
  arm64 the badvpn-udpgw gateway no longer uses the deps-v2 binary or the
  ambrop72/badvpn C build. It now tries, in order: Dean6767/RustBadVpnUdpgw
  v0.2.0, then azziz1601/badvpn-udpgw-rs v1.2.0, then falls back to the C
  build. Downloaded assets for both architectures matched upstream SHA-256
  checksums. ARM64 binaries passed CLI/startup checks with the service's
  flags; amd64 execution and client interoperability remain untested.
  The udpgw unit, binary path and port remain unchanged. armv7 has no Rust build and
  goes straight to the C build. Pinned as badvpn-dean-<arch> and
  badvpn-azziz-<arch> in install/checksums.sha256; the deps-v2 pin is kept
  for rollback. BACKUP-DEPS.md has the full source list.
- NOTE (user-requested dependency updates, 2026-12-07): the bundled Go
  SSH transports now build with Go >= 1.27.4, the latest stable version
  verified against go.dev on this date. Official go.dev/dl and
  dl.google.com/go sources are unchanged; downloaded Linux toolchains
  are pinned as go-<arch>. Python fallbacks continue using distro Python
  and the standard library only.

## Usage accounting (per-client GB used / limit / remaining)

Real measured usage only, never estimated. Two real sources:
- V2Ray (VMess/VLESS/Trojan/Shadowsocks): the Xray statistics API.
  config.json enables "stats": {} plus policy level 0
  statsUserUplink/statsUserDownlink, an "api" block (StatsService) and
  a dokodemo-door inbound tagged "api" on 127.0.0.1:10085. The collector
  runs `xray api statsquery --server=127.0.0.1:10085` and reads
  JSON .stat[] entries with names "user>>><email>>>traffic>>>uplink"
  and "...>>>downlink" and cumulative int64 .value fields.
- SSH: iptables owner-match accounting. Chain VPNACCT is jumped to from
  OUTPUT; per-user rule `-m owner --uid-owner <uid> -j RETURN` counts
  bytes sent by that user's processes (outbound only — owner match does
  not work for inbound). Read with `iptables -L VPNACCT -vnx`.
- Accumulation: tools/usage-collect.sh (cron, every 5 minutes) reads both
  counters, stores the last-seen counter per user, adds the delta to a
  persistent total, and writes /etc/vpn/usage/<username>.json:
  {"username": "...", "used_bytes": N, "updated": "YYYY-MM-DD HH:MM"}.
  Counters reset on reboot/restart, so the delta logic (current < last
  means reset, delta = current) is what makes the total persistent.
- GB used = used_bytes / 1073741824. GB remaining = limit - used (0 when
  exceeded; "Unlimited" when the limit is 0). The web UI Usage section
  and tools/usage.sh read ONLY these files. When no usage file exists
  yet for a user, GB used shows 0.00 (collection has not run yet), never
  a dash and never an invented number.
- The same used_bytes total drives the data-limit enforcement in
  tools/check-limits.sh: when used >= limit (and limit > 0), the account
  is locked until the limit is raised.

The current AnyTLS/TUIC integration has no verified per-user traffic or
session source. Display usage/limits as unavailable and do not claim
unified cross-core quota enforcement.

## Paths the CLI menu and the web UI / Telegram bot share

- Xray config: /etc/xray/config.json
  Inbound tags (exact, do not change): vmess-ws-tls (port 23456), vmess-ws-nontls
  (23457), vmess-grpc (31234), vless-ws-tls (14016), vless-ws-nontls (14017),
  vless-grpc (24456), trojan-ws-tls (25432), trojan-grpc (33456),
  ssws-ws-tls (30300), ssws-ws-nontls (30301), ssws-grpc (30310),
  vmess-mkcp (16491, UDP), vless-mkcp (16492, UDP),
  vless-xhttp-h3 (16493, UDP), dns-socks (10808, 127.0.0.1 SOCKS
  for the DNS tunnels),
  vless-reality (8443, TCP, plain REALITY; no client flow is configured),
  dnstt-entry (14018, 127.0.0.1, VLESS TCP entry for the SlowDNS-Xray
  tunnel; path fallbacks /vless -> 14016, /vmess -> 23456,
  /trojan-ws -> 25432, /ss-ws -> 30300, default -> 23458),
  dnstt-vmess (23458, 127.0.0.1, plain VMess TCP; default fallback dest).
  Client identity: VMess/VLESS client field "id" (UUID), "email" = username.
  Trojan client field "password" (UUID), "email" = username. Shadowsocks client
  field "password" (UUID), "email" = username.
- Sing-box config: /etc/sing-box/config.json, service sing-box. AnyTLS uses
  tag anytls-in on 127.0.0.1:14443 (public TCP 443 through HAProxy); TUIC
  uses tag tuic-in on 0.0.0.0:9443/UDP. Credentials live in
  /etc/sing-box/users.db (username password expiry) and
  /etc/sing-box/tuic-users.db (username uuid password expiry), mode 600.
  CLI, Telegram and the expiry sweep call tools/singbox-users.sh and its
  Python backend. They share /etc/sing-box/.users.lock, reread state under
  that lock, validate private config candidates with sing-box check, and
  roll back changed config/DB/metadata files on normal apply or restart
  failures. Rebuild wrappers use the same lock and retain other config
  settings. Installer-only rebuild --no-restart still validates before
  installing; service startup is performed by the installer afterward.
  Installer failure restores the core binary, config, unit, protocol settings
  and previous service state. Account DBs are never restored from stale
  installer snapshots; run installers serially without concurrent account edits.
  Passwords travel through stdin JSON or AUTOVPN_SINGBOX_PASSWORD, never
  argv. One username still identifies one protocol record, not a combined
  cross-core account. No 3x-ui files or bundled core are managed here.
- Gateway: tools/gateway.py owns validated HAProxy/site changes and staged
  certificate deployment under /run/lock/autovpn-gateway.lock. Public TCP
  80/443 terminate at HAProxy. AnyTLS has a distinct SNI passthrough route
  to 127.0.0.1:14443. Other TLS goes through 127.0.0.1:10445 for application
  dispatch: HTTP/1/2 to NGINX TLS 10443, raw SSH to stunnel TLS 10444 and
  Dropbear 109. NGINX uses PROXY protocol on loopback 10080/10443 only.
  SSH WS is TCP 80/2082 without TLS; SSH WSS is TCP 443/2096 with TLS.
  ACME inputs are /etc/vpn/tls/cert.crt and private.key; the shared hook
  validates names/key/validity, preserves DNS SANs, promotes live copies
  and reloads/restarts active TLS consumers with failure rollback.
- UDP routing: tools/udp-gate.sh installs direct port exceptions ahead of
  catch-all NAT after ZiVPN changes and UDP Custom starts/restarts. Its
  shared lock is /run/lock/autovpn-udp-gate.lock. User/account records and
  the existing protocol listener ports do not change.
- Domain file: /etc/xray/domain (single line). Public IP cache: /etc/autoscriptvpn/cache/ip
- User records (single source of truth for metadata): /etc/vpn/users/<username>.json
  {"username": "...", "protocol": "vmess|vless|trojan|ssws|reality|ssh|wireguard|zivpn|anytls|tuic",
   "uuid": "<uuid or empty>", "expiry": "YYYY-MM-DD or \"unlimited\"",
   "data_limit_gb": 0 (=unlimited), "conn_limit": 0 (=unlimited),
   "created": "YYYY-MM-DD"}
  One record per username. For Xray users the username == client "email".
  A "reality" user is a VLESS user (same UUID, same record shape);
  it works on every VLESS inbound, including vless-reality (TCP
  8443). Reality settings live in /etc/vpn/reality.conf (600):
  REALITY_PRIVATE_KEY, REALITY_PUBLIC_KEY, REALITY_SHORT_ID,
  REALITY_DEST, REALITY_SNI, REALITY_PORT. The private key is
  never printed, never committed, and never sent anywhere.
  SSH users also have a system account and a details file /root/accounts/<user>.txt.
- Web UI config: /etc/vpn/webui.conf (mode 600), KEY=VALUE lines:
  WEBUI_USER, WEBUI_PASS_HASH (werkzeug generate_password_hash),
  WEBUI_PORT (default 18080), WEBUI_BIND (default 127.0.0.1).
- Telegram config: /etc/vpn/telegram.conf (mode 600), KEY=VALUE lines:
  BOT_TOKEN, CHAT_ID.
- Web UI secret key: /etc/vpn/webui-secret (mode 600, random 32 bytes hex).
- Xray access log: /var/log/xray/access.log (for online-user counting).
- Services (systemd unit names, exact): xray, nginx, ssh, dropbear,
  ws-dropbear, ws-stunnel, dropbear-ws, stunnel-ws, udpgw, udp-custom,
  wg-quick@wg0, zivpn, openvpn-server@server, slowdns, haproxy,
  autovpn-webui, autovpn-telegram, sing-box (AnyTLS + TUIC), hysteria-server,
  hysteria1-server, juicity-server, mita (Mieru), strongswan-starter, dns-router, slipstream,
  slowdns-xray (SlowDNS-Xray: dnstt-server on 127.0.0.1:5304 forwarding
  to the dnstt-entry inbound on 127.0.0.1:14018; its NS domain is
  /etc/vpn/slowdns-xray.conf, its keypair /etc/vpn/dnstt-xray.{key,pub},
  and dns-router is started with --dnstt-xray-domain/--dnstt-xray-backend).

## Rules for web UI and bot code

- Python 3, standard library + Flask only (web UI). The Telegram bot must use
  ONLY the Python standard library (urllib + json, long polling) — no
  python-telegram-bot, no extra pip packages.
- NO hardcoded secrets, tokens or passwords anywhere. Read them from the
  config files above (600 perms). If a config file is missing, fail with a
  clear English error message, never invent a default password.
- Every HTML page footer renders the copyright line from the backend
  (a COPYRIGHT constant in app.py passed into every template). No setting
  may hide it. Same line in the bot /start message and main menu.
- English only. No Arabic, Indonesian, Malay, Tagalog or any other language.
- The web UI and bot must shell out ONLY to: systemctl (status/start/stop/
  restart), jq, xray -test, and the shared CLI tools in
  /etc/autoscriptvpn/tools/ and /etc/autoscriptvpn/xray|ssh|wg|udp/*.sh
  when they exist; otherwise do the JSON/config edits directly in Python
  (read /etc/xray/config.json with json, edit, validate, write back, run
  `xray -test -config /etc/xray/config.json`, then `systemctl restart xray`).
  Never edit the config without validating it first; on failure restore the
  backup (/etc/xray/config.json.bak) and report the error.
- UUID validation regex (case-insensitive):
  ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$
- Username validation: ^[a-zA-Z0-9_-]{3,32}$

## Online users — real counting only (shared logic)

- SSH: `who` output — distinct usernames currently logged in via sshd.
  Per-user session count = lines in `who` for that user.
- Xray: parse /var/log/xray/access.log, last 15 minutes only. Log lines look
  like: `2026/12/07 07:00:00.123456 from tcp:1.2.3.4:12345 accepted tcp:example.com:443
  [vless-ws-tls >> direct] email: alice`. Brackets hold routing tags;
  the trailing email is the client username. Count DISTINCT emails
  from accepted connections in the window, never inbound tags.
  This counts users with traffic in the last 15 minutes — say so in the UI.
- WireGuard: `wg show wg0 latest-handshakes` — peers whose last handshake
  was within the last 180 seconds are online. Map public key to username
  from the "# <username>" comment lines in /etc/wireguard/wg0.conf.
- OpenVPN: /etc/openvpn/server/openvpn-status.log — lines starting with
  "CLIENT_LIST" give connected clients (username is field 2).
- ZiVPN / UDP Custom / BadVPN / SlowDNS: no per-user session table exists,
  so show "—" (not a number) with the note "No per-user session data".
- Total online = sum of distinct users per protocol. Never invent a number;
  show 0 honestly when nothing is connected.
