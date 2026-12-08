<!-- 2026//ddftwb -->
# AutoVPN-Pro — Installation Guide

Complete installation guide for a fresh VPS. Read it once before you start.

## 0. Before you start — pre-flight checklist

Everything here is cheaper to fix before the install than after it.

- [ ] **Fresh VPS**: Ubuntu 22.04 / 24.04 or Debian 11 / 12, 64-bit,
      KVM or VMware (OpenVZ / LXC is refused by the installer),
      1 GB RAM minimum, 10 GB free disk, root SSH access.
- [ ] **Main domain A record** already points at the VPS public IP and
      has propagated — `dig +short A vpn.example.com` returns the IP.
      Without it the Let’s Encrypt certificate fails and every TLS
      protocol stays down.
- [ ] **NS names planned**, one per DNS tunnel (`dns.`, `v2dns.`,
      `slip.`, `dnstt.`), never shared with each other and never nested
      under one another. You may add the NS records during or after the
      install; the affected tunnel just stays unreachable until you do.
- [ ] **Cloud firewall / security group open**: TCP 22, 80, 443, 109,
      143, 2082, 2096, 8443, 9443 and UDP 53, 443, 500, 1194, 2005,
      4500, 8443, 9443, 51820, 5667, 36712, 16491-16493. Oracle Cloud
      must allow **all UDP (1-65535)** — the script routes UDP itself
      with iptables. The installer prints this same list at the end.
- [ ] **Nothing else owns TCP 80/443 or UDP 53**: no second web server
      and no local resolver in front of the installer
      (`systemd-resolved` must be stopped before the SlowDNS module —
      the installer says so when it matters). Another panel such as
      3x-ui may coexist because it keeps its own Xray, but not on those
      three ports.
- [ ] **`screen` or `tmux`** available so a dropped SSH session cannot
      kill the install (the commands in section 2 install `screen`).
- [ ] **Clock correct** (`timedatectl`) — a wrong clock breaks
      certificate validation and client handshakes.
- [ ] **Plan for 10-25 minutes**: the installer downloads and builds
      every protocol binary, then issues the certificate. Its full
      output is saved to `/root/log-install.txt`.

## 1. Fresh VPS requirements

| Requirement | Details |
| ----------- | ------- |
| OS | Ubuntu 22.04 / 24.04 or Debian 11 / 12 (64-bit). Fresh install, nothing else on it. Both x86_64 (amd64) and ARM64 (aarch64, e.g. Oracle Ampere) are supported (v2.21). |
| RAM | Minimum 1 GB (2 GB recommended if you enable the Web UI). |
| CPU | 1 vCPU is enough for a small server. |
| Disk | Minimum 10 GB free. |
| Access | Root SSH access (log in as `root`, or as a sudo user and switch with `sudo -i`). |
| Virtualization | KVM or VMware. OpenVZ is **not** supported. |
| Network | A public IPv4 address. Ports 22, 53, 80, 443 (TCP + UDP), 1194, 2005, 51820, 5667 and 36712 must be reachable (check your provider's firewall / security group). Port 443 is shared: TCP 443 is the HAProxy front door (V2Ray WS TLS + SSH stunnel), UDP 443 is Hysteria2 (QUIC) — same number, different protocol, no conflict. On Oracle Cloud the security list must allow **all UDP** (1-65535) — the script routes UDP ports itself with iptables, so a restricted list blocks UDP Custom / ZiVPN / Hysteria2 / Hysteria1 (see Troubleshooting). |

## 2. One-command install

```bash
apt update -y && apt upgrade -y
apt install git curl screen sudo -y

git clone https://github.com/PacketBreaker/AutoVPN-Pro.git
cd AutoVPN-Pro

chmod +x setup.sh
screen -S setup ./setup.sh
```

(`screen` keeps the install running if your SSH session drops. Reattach
with `screen -r setup`.)

The installer:

1. Checks root access and rejects OpenVZ.
2. Installs base packages.
3. Asks for your **main domain** (see section 3).
4. Asks whether to install the Web UI and the Telegram bot.
5. Runs the protocol modules, including Nginx, Xray + certificate, SSH
   WS/WSS + stunnel, WireGuard, ZiVPN, SlowDNS, DNS Boost,
   Slipstream, SlowDNS-Xray, Hysteria1/2, sing-box AnyTLS/TUIC,
   Juicity and Mieru,
   followed by HAProxy and the selected management services.
   Unsupported modules are recorded as skipped.
6. Installs the menu (`menu` / `vpn`) and all sub-menus and tools.

OpenVPN and IKEv2 are optional addons. Setup, resume and `--force` do not
install them. After setup, open `menu` → **14 (OpenVPN Addon)** or
**23 (IKEv2 Addon)** → **i (Install / Reinstall)**. The submenu reports
installation failures and allows retry. Existing addons and accounts remain
available; they are not removed when setup is rerun.

A failed module prints a warning and installation continues through the
remaining modules. The final deployment stages the menu and script tree;
failed modules or deployment errors produce a nonzero exit status. Read the
final report before rebooting, and re-run the matching
`install/<module>.sh` script to retry a failed module.

When the install finishes, a reboot is recommended:

```bash
reboot
```

Then log in again — the menu opens automatically — or run `menu` any time.

### Verify the deployment

Run this after the installer reports DONE (and after the reboot). Every
row must print what the "Expected" column says — anything else means the
deployment is not finished, so fix it before handing out accounts. The
last column points at the matching troubleshooting entry.

| # | Check | Command | Expected | If not |
| - | ----- | ------- | -------- | ------ |
| 1 | Core services | `systemctl is-active nginx xray haproxy stunnel4 dropbear ssh` | `active` on every line | [A service is OFFLINE](#a-service-is-offline-in-the-menu) |
| 2 | Front door | `ss -tlnp \| grep -E ":(80\|443) "` | one HAProxy listener on 80 and 443 | [HAProxy fails to start](#haproxy-fails-to-start) |
| 3 | Gateway chain | `ss -tln \| grep -E ":(10080\|10443\|10444\|10445) "` | all four loopback listeners present | `journalctl -u nginx -n 50`, then section 10 |
| 4 | Certificate | `echo \| openssl s_client -connect vpn.example.com:443 -servername vpn.example.com 2>/dev/null \| openssl x509 -noout -subject -dates` | `subject = vpn.example.com` and a future `notAfter` | [Certificate failed to issue](#certificate-failed-to-issue) |
| 5 | Panel over TLS | `curl -sI https://vpn.example.com/panel/ \| head -1` | `HTTP/2 200` or a 30x redirect | [Web UI](#4-web-ui--first-login-and-password-change) |
| 6 | Xray config | `xray -test -config /etc/xray/config.json` | `Configuration file is valid.` | `journalctl -u xray -n 50` |
| 7 | Usage API | `ss -tln \| grep 10085` | Xray stats API on 127.0.0.1:10085 | [Usage shows 0.00 GB](#usage-shows-000-gb-for-everyone) |
| 8 | DNS router | `ss -uln \| grep -E ":5300 \|:530[1-4] "` and `iptables -t nat -L PREROUTING -n \| grep 5300` | router on 5300, tunnels behind it, UDP 53 redirected | [SlowDNS](#slowdns-does-not-answer) / [DNS Boost](#dns-boost-does-not-answer) |
| 9 | NS delegation | `dig +short NS dns.example.com` (after you add the record) | `vpn.example.com.` | the record is missing or wrong — section 3 |
| 10 | The menu | `menu` | banner, service table, numbered menu | [A tool is "not found"](#the-menu-says-a-tool-is-not-found) |

Then create one test account of each kind you plan to sell (section 6)
and connect once from a real client before creating the rest: a link
that does not connect now will not connect for a customer either.


## 3. Domain setup

### Main domain

You need a domain name whose **A record points at the VPS public IP**.
Example: `vpn.example.com` → `203.0.113.10`.

- The installer asks for it once and saves it to `/root/domain`,
  `/etc/xray/domain` and `/etc/v2ray/domain`.
- The Let's Encrypt certificate is issued for this domain automatically
  (webroot method, through Nginx). If the certificate fails, check that
  the domain really resolves to the VPS (`ping vpn.example.com`) and
  run `bash /etc/autoscriptvpn/tools/cert-renew.sh`.
- To change the domain later: menu → Tools → Change XRAY Domain
  (this also re-issues the certificate).
  CLI, Web UI and Telegram use the same locked domain tool. On reported
  certificate or service failures it restores the previous managed domain,
  site, live TLS files and service state. If recovery itself fails, retain
  the private recovery directory named in the diagnostic.
- Input accepts mixed case, a trailing dot and pasted HTTP(S) URLs in the
  CLI. Invalid names are rejected; setup allows correction at the same
  prompt. Resume synchronizes the three main-domain files.
- Changing the main domain does not rewrite existing client files or saved
  DNS tunnel delegations. Update DNS records and client endpoints yourself.
  AnyTLS retains its dedicated SNI. IKEv2 retains its separate RSA identity;
  reinstall that addon for the new domain before changing IKEv2 clients.

Setup accepts `y`/`yes` and `n`/`no` for management choices, ignoring case.
Empty input or closed stdin uses the displayed default. A fresh main-domain
prompt fails on closed stdin if no valid saved domain exists. SlowDNS may
use its displayed valid default.

Telegram configuration requires a token and numeric chat ID. The token is
hidden during entry and authenticated before settings are saved. Cancelling
Tools → Telegram Settings or a reported authentication/startup failure keeps
the previous settings. Empty token input during initial setup skips bot
configuration; configure it later from Tools. A noninteractive Web UI setup
saves its generated password privately in
`/root/accounts/webui-admin-password.txt`; it is not printed in the log.

### SlowDNS NS domain

SlowDNS (DNSTT) needs a **second domain (or subdomain) used only for DNS
tunnelling**, for example `dns.example.com`.

1. In your DNS provider, create an **NS record** for it pointing at the
   main domain: `dns.example.com  NS  vpn.example.com`.
   (Or an A record for the NS host pointing at the VPS IP — the NS
   record must ultimately resolve to this VPS.)
2. During the install, when asked for the SlowDNS NS domain, enter
   `dns.example.com` (the default offered is `dns.<your-main-domain>`).
3. The DNSTT public key is saved to `/etc/vpn/dnstt.pub` — clients need
   it. Show it with: `cat /etc/vpn/dnstt.pub`.
4. SlowDNS listens on UDP 5300; iptables redirects UDP 53 to it.
   If UDP 53 is already used by another DNS service on the VPS
   (for example `systemd-resolved` on port 53), stop it first:
   `systemctl stop systemd-resolved; systemctl disable systemd-resolved`.
5. **The NS name is yours alone.** DNS Boost, Slipstream and
   SlowDNS-Xray each need their own name (`v2dns.`, `slip.`,
   `dnstt.`); the router on 5300 picks the tunnel by name suffix, so
   a shared name (or a name nested under another tunnel's name) sends
   every query to the wrong tunnel. The installers refuse such a
   name. Verify the delegation any time with:
   `dig +short NS dns.example.com`.

### DNS Boost NS domain

DNS Boost is a second DNSTT tunnel that carries V2Ray (SOCKS) instead
of SSH, for users whose SIM leaves only UDP 53 open. It needs its own
NS subdomain, for example `v2dns.example.com`.

1. In your DNS provider, create an **NS record** for it pointing at the
   main domain: `v2dns.example.com  NS  vpn.example.com`.
2. The installer uses `v2dns.<your-main-domain>` by default and saves it
   in `/etc/vpn/dnsboost.conf` — it never asks during an update.
3. The second DNSTT public key is saved to `/etc/vpn/dnstt2.pub` —
   clients need it. Show it with: `cat /etc/vpn/dnstt2.pub`.
4. How it works: iptables still redirects UDP 53 to 5300, where a small
   router (`dns-router`) forwards each query to the right tunnel by its
   domain name — `dns.<domain>` to the old SSH tunnel (now on 5302),
   `v2dns.<domain>` to the new tunnel (5301, forwarding to the Xray
   SOCKS inbound on 127.0.0.1:10808). The old tunnel is unchanged:
   same binary, domain, keypair and SSH target.
5. The speed comes from **parallel tunnels on the phone**: run one
   dnstt-client per resolver (carrier DNS, 8.8.8.8, 1.1.1.1, 9.9.9.9),
   all for the same v2dns domain. Each resolver rate-limits on its own,
   so the total speed scales with the resolver count. Use a client that
   supports parallel DNS tunnels (Hiddify) — a single-tunnel client
   (SlowDNS / SSH Custom) uses one tunnel only and will NOT go faster
   than the old 1-4.5 Mbps. Menu 24 → Show Client Config prints the
   ready Hiddify JSON (domain and public key filled in, `auto` resolver
   discovery so it finds the SIM DNS by itself) in the same boxed
   style as the V2Ray accounts — copy it into Hiddify with + >
   Clipboard, or import the saved file
   `/root/accounts/dnsboost-hiddify.json` with + > File. A template
   is at `/etc/autoscriptvpn/dnsboost/client-config-sample.json`.
6. The speed gain is **not tested live yet** — test it from a phone
   before promising a number. Menu 24 (DNS BOOST) shows the tunnel
   status, the client config and the query counters. To go back to the
   old tunnel only: menu 24 → Rollback, or run
   `bash /etc/autoscriptvpn/dnsboost/rollback.sh`.

## 4. Web UI — first login and password change

The Web UI is installed at `https://<your-domain>/panel/`
(Nginx proxies `/panel/` to the panel on 127.0.0.1:18080).

1. During the install you are asked for an **admin username**
   (default `admin`) and an **admin password**. There is no default
   password — if you skipped the Web UI at install time, run
   `bash install/webui.sh` from the repo folder.
2. Open `https://<your-domain>/panel/` in a browser and log in.
3. **Change the password right after the first login.** In the panel,
   go to Tools > Change Web UI Password, enter the current password
   and a new one (at least 8 characters) twice. It takes effect
   immediately — no restart needed, and you stay logged in. (If the
   panel is unreachable, the manual fallback is: generate a hash with
   `python3 -c "from werkzeug.security import generate_password_hash; print(generate_password_hash('NEW-PASSWORD'))"`,
   put it in `/etc/vpn/webui.conf` as `WEBUI_PASS_HASH=<hash>`, then
   `systemctl restart autovpn-webui`.)
4. The panel controls everything the menu does: users (create / delete /
   renew / edit UUID), SSH limits, services (start / stop / restart /
   enable / disable), online users, usage monitoring (GB limit / used /
   remaining per client, with GB-limit mode), and tools (ports,
   certificate, speed test, banner, Telegram settings, domain, backup).
5. If the panel shows an error page, check:
   `systemctl status autovpn-webui` and `journalctl -u autovpn-webui -n 50`.

## 5. Telegram bot setup

1. Talk to [@BotFather](https://t.me/BotFather) in Telegram, send
   `/newbot`, follow the questions, and copy the **bot token**.
2. Talk to [@userinfobot](https://t.me/userinfobot) and copy your
   **chat ID** (a number).
3. During the install you are asked for the token and the chat ID.
   They are stored in `/etc/vpn/telegram.conf` (mode 600). To set or
   change them later, use the menu instead of editing the file:
   menu → `8` (TOOLS) → `9` (Telegram Settings). It prompts for the
   token and chat ID, saves them, enables and starts the bot, and
   verifies it is ACTIVE. (Editing `/etc/vpn/telegram.conf` by hand
   and running `systemctl restart autovpn-telegram` still works.)
4. **Open the bot in Telegram and press `/start`.** This is required:
   until you do, Telegram answers "chat not found" and no notification
   or button can reach you. `/start` is the only command — everything
   else is inline buttons (menus, Back/Refresh, Confirm/Cancel for
   destructive actions, multi-step create-user flows).
5. The bot only answers the configured chat ID. Messages from any other
   chat are ignored.
6. If the bot does not answer: `systemctl status autovpn-telegram`,
   then check the token and chat ID in `/etc/vpn/telegram.conf`.

## 6. First users

- **SSH:** menu → `1` (SSH) → `1` (Add SSH Account). You are asked for
  a username, password (empty = generate one), expiry in days
  (0 = unlimited), data limit in GB (0 = Unlimited) and max
  simultaneous connections (0 = Unlimited).
- **V2Ray:** menu → `2`/`3`/`4`/`5` (VMess/VLESS/Trojan/Shadowsocks) →
  `1` (Add Account). The menu prints the connection links.
- **Change a UUID later:** the same protocol menu → `5` (Edit UUID).
- **Check who is online:** menu → `16` (Online Users), or the web UI
  Online page. **Check usage:** menu → `17` (Usage), or the web UI
  Usage page.

### First connection smoke test

Do this once per protocol you intend to use, right after the first
account exists:

1. Copy the link the menu printed (or run the menu again and use
   Show Client Config / Account-Link).
2. Import it into a real client on a phone or laptop — Hiddify,
   v2rayNG, NekoBox, Streisand, Shadowrocket, the official Mieru app,
   or the native IKEv2 dialog (which needs no app).
3. Connect, then browse to any HTTP site.
4. Confirm the server sees it: menu → `16` (Online Users) lists the
   username, and after about 5 minutes menu → `17` (Usage) shows a
   non-zero GB figure (the collector runs every 5 minutes — see
   section 10, "Usage shows 0.00 GB for everyone").
5. Disconnect and confirm the user disappears from Online Users (SSH
   sessions drop immediately; Xray counts activity in the last
   15 minutes, so it may linger a little).

If step 3 fails, the problem is almost always one of four things: the
link was copied truncated, the client uses the wrong SNI or port, the
cloud firewall blocks that port, or the certificate does not cover the
SNI. Work through section 10 in that order before changing any config.


## 7. Updating, notifications and Hysteria2

### Updating to the latest version

From the main menu: **Tools (8) → Update AutoVPN-Pro (10)**.
It downloads the current main branch to a private temporary directory and
backs up managed files under `/root/autovpn-update-backups/.module-install.*`.
Scripts, SSH transports, gateway listeners and certificate deployment hooks
are refreshed; account DBs are retained. Changes apply even when VERSION
is unchanged. VERSION is published only after the update's service checks.
Previously stopped services stay stopped; source checkouts are not reset.
Install missing protocols explicitly through setup or their menu action.

Reported failures restore the managed files and previous service states.
The retained private snapshot has a `paths` manifest mapping numbered
entries to original paths and a `services` manifest of prior active/enabled
states. Missing numbered entries mean the original path did not exist.
Do not copy the whole snapshot into `/etc/autoscriptvpn`, and do not restore
old account DBs over newer account changes. Package-manager, external ACME
and live firewall effects are not reversed. See [AUDIT.md](AUDIT.md).

If the server is on an older version that does not have the Update
command yet, bootstrap it with one command (no reinstall needed):

```bash
curl -fsSL https://raw.githubusercontent.com/PacketBreaker/AutoVPN-Pro/main/tools/update.sh -o /etc/autoscriptvpn/tools/update.sh && chmod +x /etc/autoscriptvpn/tools/update.sh && bash /etc/autoscriptvpn/tools/update.sh
```

This downloads the latest updater and runs it; after that, the
Update command is in the menu (Tools → 10) for every future update.

### Telegram notifications (usage limits and expiry)

Every 6 hours the server checks all users and sends the admin a
Telegram message when one of these happens (at most one message per
user per condition per day):

- a user reached **80%** of their data limit ("almost reached");
- a user reached **100%** of their data limit ("limit reached");
- a user's account expires in **3 days or less** ("expiring soon");
- a user's account already **expired**.

This needs the Telegram bot configured (section 5) — until then the
checker exits silently. The state of what was already sent is kept
in `/etc/vpn/notify-state/`.

### Hysteria2 (QUIC/UDP, port 443 UDP)

Hysteria2 is installed by default (menu option **18**). It is a
QUIC-based protocol, so it is UDP-only and does **not** conflict with
HAProxy/nginx on TCP 443. It reuses the same Let's Encrypt
certificate as Xray. Add users from the Hysteria2 menu; each user
gets a `hysteria2://` link to import into Hiddify, NekoBox,
Streisand or Shadowrocket. On the cloud firewall, UDP 443 must be
reachable (on Oracle Cloud the all-UDP rule already covers it).

### Hysteria1 (QUIC/UDP, port 2005 UDP, Salamander obfs)

Hysteria1 is installed by default (menu option **28**). It is the
original Hysteria v1 protocol (v1.3.5), a separate protocol from
Hysteria2 — different binary (`hysteria1`), different service
(`hysteria1-server`), different config (JSON, not YAML). It runs
on UDP 2005 with Salamander obfuscation enabled (the same
camouflage ZiVPN uses: every packet is scrambled into seemingly
random bytes), so it is harder to fingerprint than plain QUIC.
It reuses the same Let's Encrypt certificate as Xray. Add users
from the Hysteria1 menu; each user gets a `hysteria://` link
(the v1 scheme — `hysteria2://` is the v2 protocol) to import
into Hiddify or NekoBox. Note: v1 authenticates by password
only — the username is for management (menu, expiry, records)
and is never sent to the server; there is no per-user usage
counter, so GB limits cannot be enforced for Hysteria1 (shown
as `n/a`, like ZiVPN). On the cloud firewall, UDP 2005 must be
reachable (on Oracle Cloud the all-UDP rule already covers it).

### AnyTLS (TLS, port 443 TCP, dedicated subdomain)

AnyTLS is installed by default (menu option **19**, server:
sing-box). It is a TLS-based protocol that shares TCP port 443 with
V2Ray and SSH through HAProxy. A distinct subdomain SNI, for example
`anytls.<domain>`, selects TLS passthrough to sing-box before the shared
HTTP/SSH dispatcher. The main domain cannot serve as the AnyTLS SNI. During installation
the script asks for the AnyTLS domain (default `anytls.<domain>`);
create a DNS A record for it pointing at the server first, and the
installer expands the Let's Encrypt certificate to cover it. HAProxy
routes that SNI to sing-box on 127.0.0.1:14443; all other SNIs are
unaffected. Add users from the AnyTLS menu; each user gets an
`anytls://` link for sing-box, NekoBox, Shadowrocket or Hiddify.
The client SNI must match the subdomain certificate; unrelated front-domain
names cannot provide a valid TLS identity or guarantee a specific data bundle.
Data-bundle eligibility depends on the mobile operator and plan.

### Juicity (QUIC/UDP, port 8443 UDP)

Juicity is installed by default (menu option **20**). It is a
QUIC-based proxy like Hysteria2, but simpler and lighter. It is
UDP-only on port 8443 (Hysteria2 already occupies UDP 443), reuses
the same Let's Encrypt certificate as Xray, and authenticates with
a per-user UUID + password. Add users from the Juicity menu; each
user gets a `juicity://` link to import into **Shadowrocket,
NekoBox or Stash** (it does NOT work in DarkTunnel, sing-box or
Clash Meta). Note: upstream Juicity is dormant (latest v0.5.0,
June 2025, no commits since) — the binary still works, but do not
expect upstream fixes. The SNI must match the server certificate
(the main domain). Carrier billing depends on the operator and plan.

### Mieru (obfuscated, port 9443 TCP)

Mieru is installed by default (menu option **21**, server binary
`mita`). It is an obfuscation protocol whose traffic looks like
random data. It runs on TCP port 9443 and needs no TLS certificate,
domain or SNI. This does not guarantee resistance to traffic analysis
or establish eligibility for a carrier-specific data bundle.
Add users from the Mieru menu; each user gets a `mierus://` link
to import into the **official Mieru app or Clash Meta**. Note:
Mieru keys are time-derived — the client and server clocks must
agree within 4 minutes or nothing connects, so the installer
enables NTP (systemd-timesyncd). Mieru has no official armv7
build; on armv7 servers the installer skips it.

### TUIC (QUIC/UDP, port 9443 UDP)

TUIC is installed by default (menu option **22**). It is a
QUIC-based proxy (v5) implemented as a sing-box inbound — the same
sing-box instance and Let's Encrypt certificate as AnyTLS, just a
second inbound on UDP 9443. It authenticates with a per-user UUID
+ password. Add users from the TUIC menu; each user gets a
`tuic://` link to import into **Hiddify, NekoBox, sing-box,
Clash Meta, Streisand or Shadowrocket** (it does NOT work in
DarkTunnel). The SNI must match the server certificate (the main
domain). Carrier billing depends on the operator and plan.

### OpenVPN addon (UDP 1194)

OpenVPN is optional. Open `menu` → **14 (OpenVPN Addon)** → **i** to install
it manually. After installation, the same submenu provides account creation,
trial, renewal, deletion and `.ovpn` export. Allow UDP 1194 through the cloud
firewall when using this addon. Reinstall preserves the existing CA/PKI and
revocation list; incomplete identity state requires recovery.

### IKEv2/IPsec addon (UDP 500 + 4500, no app needed)

IKEv2 is optional: open `menu` → **23 (IKEv2 Addon)** → **i** to install
it manually (server: StrongSwan). It is the only protocol here that needs
**no app at all**: iOS, Android, Windows and macOS all have a native IKEv2
client built in — add the VPN in the system settings with the
server domain, a Remote ID equal to the domain, and the username
+ password from the menu. Auth is server certificate +
EAP-MSCHAPv2 username/password (no PSK). Note: iOS rejects ECDSA
certificates, and the main Let's Encrypt cert is ECC, so the
installer issues a **separate RSA certificate** for the same
domain and installs it for StrongSwan (with a renewal hook).
IKEv2 has no TLS SNI; carrier billing depends on the operator and plan.
Client pool: 10.10.10.0/24.

### VLESS / VMess over mKCP (UDP 16491 / 16492)

mKCP is a UDP transport for VMess and VLESS that simulates TCP
with fast retransmits — it trades extra bandwidth for lower
latency, so it is best on lossy networks. It is built into Xray:
every VMess/VLESS user is automatically available over mKCP too
(the same UUID works on the WS, gRPC and mKCP inbounds), and the
account display prints the mKCP link alongside the others.
VMess-mKCP is UDP **16491**, VLESS-mKCP is UDP **16492**, both with
TLS (reusing the Let's Encrypt cert) and a shared mask password
(stored in `/etc/vpn/mkcp.conf`). Import the link in **v2rayNG,
v2rayN or Hiddify** (it does NOT work in DarkTunnel, NekoBox or
sing-box). Note: mKCP uses noticeably more data than TCP/WS for
the same transfer — use it as a second endpoint next to a TCP one,
not the only one.

### VLESS over XHTTP-H3 (QUIC, UDP 16493)

XHTTP stream-one + HTTP/3 is Xray's replacement for the old
standalone QUIC transport, which was **removed from Xray in
v24.9.30** — a plain `type=quic` inbound does not exist in Xray
26.x. HTTP/3 *is* QUIC under the hood, so this is still a QUIC
transport, wrapped in HTTP/3. It is built into Xray: every VLESS
user is automatically available over XHTTP-H3 too (UDP **16493**,
TLS with the Let's Encrypt cert, ALPN h3), and the account display
prints the link. Import it in **v2rayNG, v2rayN or Hiddify** (it
does NOT work in DarkTunnel, NekoBox or sing-box). Note: this is
the least-tested transport here — the official example terminates
QUIC in nginx, but this server lets Xray listen directly on the
UDP port. If a client cannot connect over H3, use the WS or mKCP
link for the same user.

### VLESS Reality (TLS, TCP 8443)

REALITY is the strongest DPI evasion Xray has. Unlike the WS/TLS
inbounds, the server does not present any certificate of its own:
it answers a TLS handshake that looks exactly like a connection
to the destination site (default **www.google.com**) — the same
TLS fingerprint, the same SNI, the same handshake — so DPI sees
an ordinary connection to a popular website and cannot tell a
proxy is running there at all. Only a client that knows the
server's X25519 public key gets through; anyone else is answered
exactly as the destination site would answer them.

It runs on its own dedicated port, TCP **8443** (HAProxy owns 443
as the front door for SSH/V2Ray/AnyTLS, so Reality cannot share
it). Every VLESS user is automatically available over Reality
too (the same UUID works on the WS, gRPC, mKCP, XHTTP-H3 and
Reality inbounds), and the account display prints the Reality
link alongside the others. Menu 25 (REALITY) adds, renews and
deletes Reality users and shows their links.

- **Keys:** generated once by `install/xray.sh` (or
  `install/reality.sh` on an update) and stored in
  `/etc/vpn/reality.conf` (600) — `REALITY_PRIVATE_KEY`,
  `REALITY_PUBLIC_KEY`, `REALITY_SHORT_ID`, `REALITY_DEST`,
  `REALITY_SNI`, `REALITY_PORT`. The private key is never
  printed and never leaves the server; the link carries only the
  public key. Reinstalling keeps the same keys, so existing
  Reality links keep working.
- **Dest / SNI:** the default dest is `www.google.com:443`
  (SNI `www.google.com`). To make Reality traffic count against
  a Facebook-only data bundle, set `REALITY_DEST` to a Facebook
  domain (for example `www.facebook.com:443`) and `REALITY_SNI`
  to `www.facebook.com` in `/etc/vpn/reality.conf`, then restart
  Xray — the dest must answer a real TLS handshake, which both
  www.google.com and www.facebook.com do (verified). Changing
  the dest invalidates existing links (they carry the SNI), so
  tell users to get a fresh link from the menu afterwards.
- **Port:** TCP 8443 must be open in the cloud firewall too. On
  Oracle Cloud add a TCP 8443 ingress rule (0.0.0.0/0, stateful)
  to the Default Security List — the all-UDP rule does not cover
  TCP, and no server-side iptables rule is needed (INPUT is
  ACCEPT and the udp-custom DNAT is UDP-only). Juicity uses UDP
  8443; TCP and UDP on the same number coexist without conflict.
- **Clients:** import the link in **Hiddify, v2rayNG, NekoBox or
  Streisand** (security `reality`, no flow — plain Reality). It
  does NOT work in DarkTunnel. The links deliberately omit the
  `xtls-rprx-vision` flow: with Vision the handshake fails on this
  server (client sends ClientHello, server never answers), while
  plain Reality connects fine. Verified end-to-end 2026-12-03 with
  a real Xray client (HTTP 200 through the tunnel). If you have an
  old link that still carries `flow=xtls-rprx-vision`, get a fresh
  link from menu 25 — the old one will not connect.

### Slipstream (QUIC over DNS, third DNS tunnel)

Slipstream (Mygod/slipstream-rust) carries QUIC packets (TLS 1.3)
inside DNS queries and responses — a different, faster tunnel than
classic DNSTT (KCP+Noise). Upstream benchmarks: ~5x the speed of
DNSTT. It is a third DNS tunnel next to SlowDNS and DNS Boost,
not a replacement: the DNS router on UDP 5300 forwards
`*.slip.<domain>` to the slipstream server on 127.0.0.1:5303,
which forwards to the Xray SOCKS inbound on 127.0.0.1:10808
(the same one DNS Boost uses), so the traffic inside is V2Ray.

- **Binary:** prebuilt `slipstream-server` from the Mygod
  releases (v0.1.1, `slipstream-linux-arm64.tar.gz` on ARM64,
  `slipstream-linux-x86_64.tar.gz` on amd64, SHA256-checked),
  fallback to the AliRezaBeigy prebuilt build. Installed to
  `/usr/local/bin/slipstream-server` by `install/slipstream.sh`.
- **Cert / key / seed:** a self-signed TLS cert + key and a
  16-byte reset-seed, generated once and stored in
  `/etc/vpn/slipstream/` (600) — the client does not verify the
  cert against a public CA (use `--cert` to pin it if wanted).
  Config in `/etc/vpn/slipstream.conf` (600).
- **Router:** `install/slipstream.sh` adds `--slip-domain` and
  `--slip-backend 127.0.0.1:5303` to the dns-router.service
  ExecStart and restarts the router. `install/dnsboost.sh` keeps
  those args when it rewrites the unit, so a DNS Boost reinstall
  never drops the slip branch. Roll back with
  `slipstream/rollback.sh` (stops slipstream, strips the branch
  from the router; old + new tunnels untouched).
- **DNS record:** the user must add `slip.<domain>` NS
  `<main domain>` at the DNS provider (printed by the installer
  and by menu 26). Without it, no client can reach the tunnel.
- **Clients:** the Hero app or the DNSTT-Client app, protocol
  Slipstream, domain `slip.<domain>` — no public key is needed.
  Desktop: `slipstream-client --tcp-listen-port 7000 --resolver
  8.8.8.8:53 --domain slip.<domain>` (SOCKS on 127.0.0.1:7000).
  Menu 26 (SLIPSTREAM) shows the client config and saves it to
  `/root/accounts/slipstream-client.txt`.
- **Ports:** no new firewall port — only UDP 53, already open.
- **Note:** Slipstream is a NEW upstream (Mygod/slipstream-rust),
  not from the old AutoscriptXRAY repo — the user approved it
  (2026-12-03), same as Hysteria2/AnyTLS/Juicity before it. The
  speed gain is NOT tested live yet — add the NS record first,
  then test from a phone.

### SlowDNS-Xray (Xray over a DNSTT DNS tunnel)

SlowDNS-Xray puts Xray itself behind a DNSTT DNS tunnel, so a client
on a network that only lets UDP 53 through can still reach every
VMess / VLESS / Trojan / Shadowsocks account. It is a fourth tunnel
next to SlowDNS, DNS Boost and Slipstream, not a replacement for any
of them, and it creates no new accounts.

- **Topology:** the DNS router on UDP 5300 forwards `dnstt.<domain>`
  queries to a `dnstt-server` on 127.0.0.1:5304, which forwards to the
  loopback VLESS entry inbound `dnstt-entry` (127.0.0.1:14018). That
  entry demultiplexes by HTTP path — `/vless` -> 14016, `/vmess` ->
  23456, `/trojan-ws` -> 25432, `/ss-ws` -> 30300 — and falls back to
  `dnstt-vmess` (127.0.0.1:23458, plain VMess TCP) for a raw stream.
- **Module:** `install/slowdns-xray.sh` runs by default from `setup.sh`
  (module 20) and needs Xray, `dnstt-server` (from SlowDNS) and
  `dns-router.py` (from DNS Boost) already present — setup installs
  those earlier, so a fresh install is fine. Unit:
  `slowdns-xray.service`.
- **Files:** keypair `/etc/vpn/dnstt-xray.key` (600) + `/etc/vpn/dnstt-xray.pub`
  (644, never rotated by a reinstall), settings
  `/etc/vpn/slowdns-xray.conf` (600).
- **DNS record:** add `dnstt.<domain> NS <main domain>` at your DNS
  provider. The installer prints it and refuses an NS domain that
  SlowDNS, DNS Boost or Slipstream already answers for (two
  `dnstt-server` instances on one name means one never gets a query).
  At the end of the install it runs `dig +short NS dnstt.<domain>`
  and reports OK / MISSING / MISMATCH — a missing record is only a
  warning, because the record lives at your DNS provider and the
  installer cannot create it. Check again any time from menu 29
  (SLOWDNS-XRAY) -> 3 (Status), which prints the same result.
- **Clients:** run `dnstt-client -privkey <pubkey> dnstt.<domain> 127.0.0.1:10000`
  on the device and leave it running, then point a normal profile at
  `127.0.0.1:10000`. Menu 29 (SLOWDNS-XRAY) -> Show Client Config
  prints ready-to-paste links for an existing account and saves them
  to `/root/accounts/dnstt-xray-<user>.txt`.
- **Limits:** Trojan and Shadowsocks work over WebSocket here only (a
  raw TCP fallback has no HTTP path, and one inbound allows one
  default fallback destination). Raw VMess TCP and raw VLESS TCP work
  natively. Not live-tested yet.
- **Ports:** no new public port — only UDP 53, already open. The new
  listeners are loopback only (5304, 14018, 23458).

## 8. New in v2.39 — gRPC HTTP/2 fix, TUIC test user

### V2Ray gRPC fixed
gRPC (VMess/VLESS/Trojan/Shadowsocks over gRPC on port 443) did
not work on any client. Root cause: the nginx TLS listener had
no HTTP/2 enabled, so it never negotiated h2 and gRPC — which
requires HTTP/2 — could not start. The client TLS handshake
failed outright when it offered h2 only, and no gRPC request
ever reached nginx (zero entries in the access log). Fixed by
adding `http2` to the TLS listen lines in the nginx template
(`config/xray.conf`: `listen 443 ssl http2;`) and to the
port-move sed commands in `install/xray.sh` and
`tools/haproxy.sh` (enable and disable, both directions), so
the fix survives a reinstall and a HAProxy disable/enable
cycle. Note: this nginx is 1.24.0 (Ubuntu), so the `ssl http2`
listen-parameter syntax applies — the `http2 on;` directive
only exists in nginx 1.25.1+. Verified end-to-end with a real
Xray client: VLESS-gRPC returns HTTP 200, and the server
access log shows `[vless-grpc >> direct]`.

### TUIC test user restored
The TUIC test user `abdo` was missing from
`/etc/sing-box/tuic-users.db` (only `abdelrahman` was present),
so the TUIC link handed out for testing could never
authenticate. The user was re-created on the live server with
the same UUID/password as the link already given, and the
sing-box config was rebuilt — the link now works. The
`tuic/add-tuic.sh` script itself was correct; the user had
simply never been created.

## 9. New in v2.38 — DNS, Torrent, Services, Install Resume

### Change Server DNS (Tools → `11`)
Pick a resolver from a numbered list: AdGuard Ad Blocking
(94.140.14.14 / 94.140.15.15), AdGuard Family Protection
(94.140.14.15 / 94.140.15.16), Cloudflare (1.1.1.1), Google
(8.8.8.8), Quad9 (9.9.9.9), or a Custom DNS (type one or two IPv4
addresses). The choice is saved in `/etc/vpn/dns.conf` and applied
to the server itself (via systemd-resolved) and to the DNS pushed to
VPN clients (WireGuard peer configs and OpenVPN). With an AdGuard
preset, everyone connected to the server gets ad-blocking. Connected
clients must reconnect (WireGuard: re-import the updated config;
OpenVPN: reconnect) to pick up the new DNS. New WireGuard accounts
use the saved DNS automatically.

### Torrent Support toggle (Tools → `12`)
Enable or disable torrent downloading. When disabled, iptables rules
(tagged `autovpn-torrent-block`) block the BitTorrent ports
6881–6889 and the BitTorrent handshake for VPN clients. The setting
is saved in `/etc/vpn/torrent.conf` and survives reboot. Note: this
is best-effort filtering — encrypted/obfuscated torrent traffic
cannot be fully blocked by port/string rules.

### Manage Services (main menu → `27`)
Every service is listed numbered with its real ONLINE/OFFLINE
state. Pick one to restart it, disable it (stop + disable), or
enable + start it. Disabling the web UI asks for confirmation first,
since the panel stops with it.

### Install Resume
If the installer stops mid-way (SSH drops, reboot, Ctrl-C), just run
`./setup.sh` again — it resumes where it left off. Completed modules
are skipped; only failed or never-run steps run again. Progress is
tracked in `/etc/vpn/install-state`. To start over from scratch
instead, run `./setup.sh --force`. The end-of-install table now lists
every service with its real ACTIVE/OFFLINE state, so a failed service
is visible immediately.

## 10. Troubleshooting

### The menu shows `(unknown)` for ISP
The ISP lookup tries five free APIs with short timeouts and caches the
answer for 7 days. `(unknown)` means all five failed or were
rate-limited (or the VPS has no outgoing internet). It clears itself
on the next lookup after the cache expires. Delete the cache to retry
immediately: `rm -f /etc/autoscriptvpn/cache/isp`.

### Certificate failed to issue
- The domain must resolve to the VPS IP (`ping <domain>`).
- Port 80 must be free for Nginx (`ss -tlnp | grep ':80'`).
- Retry: `bash /etc/autoscriptvpn/tools/cert-renew.sh`.
- The certificate is issued with the Let's Encrypt CA and the webroot
  method. The old `--standalone` method fails when Nginx owns port 80.

### A service is OFFLINE in the menu
```bash
systemctl status <service> --no-pager
journalctl -u <service> -n 50 --no-pager
```
Common causes: a port already in use (check with `ss -tulpn`), or a
config error (check with `nginx -t` / `xray -test -config
/etc/xray/config.json`).

### The menu says a tool is "not found"
The installed tool scripts lost their executable bit (repo checkouts
do this). Fix it:
```bash
chmod 755 /etc/autoscriptvpn/tools/*.sh /etc/autoscriptvpn/*/*.sh
```

### Telegram notifications say "chat not found"
Open the bot in Telegram and press `/start` (see section 5, step 4).

### SlowDNS does not answer
- Check the service: `systemctl status slowdns`.
- Check the NAT redirect: `iptables -t nat -L PREROUTING -n | grep 5300`.
- Check that the NS record for the SlowDNS domain points at this VPS:
  `dig NS dns.example.com`.
- The DNSTT public key is in `/etc/vpn/dnstt.pub`.

### DNS Boost does not answer
- Check the three services: `systemctl status dns-router slowdns2 slowdns`.
- The router must own UDP 5300 and both tunnels must listen behind it:
  `ss -uln | grep -E ':530[012] '` (5300 router, 5301 new tunnel,
  5302 old tunnel) and `ss -tln | grep 10808` (Xray SOCKS).
- Check the NS record for the Boost domain: `dig NS v2dns.example.com`.
- The second DNSTT public key is in `/etc/vpn/dnstt2.pub`.
- Router counters (queries per tunnel): `cat /run/dns-router-stats.json`.
- If the new tunnel breaks the old one, roll back to the old tunnel
  only: `bash /etc/autoscriptvpn/dnsboost/rollback.sh` — the old
  SlowDNS path is then exactly as it was before v2.34.

### HAProxy fails to start
Validate the config: `haproxy -c -f /etc/haproxy/haproxy.cfg`.
If it reports "incompatible tcp backend", a backend used by the HTTP
frontend is missing `mode http` — regenerate it:
`bash /etc/autoscriptvpn/tools/haproxy.sh regen`.
To give ports 80/443 back to Nginx: `bash /etc/autoscriptvpn/tools/haproxy.sh disable`.

### WS, WSS and TLS SNI

WS means no TLS; WSS means TLS. SSH WS accepts TCP 80 or 2082 with path
`/`. SSH WSS accepts TCP 443 or 2096; on 443 both `/` and
`/ssh-wss` work. Direct 2096 requires TLS too. Both SSH upgrade services
relay raw SSH after HTTP 101, so use a compatible injector-style client;
these SSH services do not implement RFC 6455 framing.

Use the real certificate domain as SNI. HAProxy decrypts ordinary TLS and
inspects HTTP/1, HTTP/2 or raw SSH bytes; absence of ALPN does not force WSS
to the SSH backend. The dedicated AnyTLS name takes its own passthrough
route first. An unrelated SNI such as facebook.com will fail normal
certificate verification and does not guarantee a carrier-specific bundle.

### UDP Custom / ZiVPN do not connect (Oracle Cloud / ARM)

Two separate causes were found on Oracle Ampere ARM64 (v2.21):

1. **Cloud firewall too narrow.** The script routes UDP itself
   with iptables (a catch-all DNAT to udp-custom plus REDIRECTs
   for SlowDNS and ZiVPN), so the cloud security list must let
   **all UDP (1-65535)** reach the VM. On Oracle Cloud, add one
   ingress rule: UDP, destination 1-65535, source 0.0.0.0/0,
   stateful. (Hostinger allows all UDP by default, which is why
   the same setup works there without this rule.) If UDP traffic
   never reaches the server at all, check this first — run
   `tcpdump -i any -n "udp port 36712 or udp port 5667"` on the
   server while connecting; zero packets means the cloud firewall
   is blocking it, not the script.
2. **Service ports swallowed by the udp-custom DNAT.** The
   catch-all DNAT covers UDP 1:7299 and 7301:65535, which includes
   ZiVPN 5667, WireGuard 51820, OpenVPN 1194 and Hysteria2 443.
   The installer now adds an ACCEPT rule for each of those ports
   before the DNAT, so they reach their own service. If you
   upgraded from an older version, run these once (then
   `netfilter-persistent save`):
   `iptables -t nat -I PREROUTING 1 -p udp --dport 5667 -j ACCEPT`,
   `iptables -t nat -I PREROUTING 1 -p udp --dport 51820 -j ACCEPT`,
   `iptables -t nat -I PREROUTING 1 -p udp --dport 1194 -j ACCEPT`,
   `iptables -t nat -I PREROUTING 1 -p udp --dport 443 -j ACCEPT`.

Note on ARM: UDP Custom has no official arm64 build (upstream is
amd64-only, closed source), so the installer uses the only arm64
build available (powermx/udp-custom-arm64, unverified third-party).
BadVPN UDPGW has no arm64 binary either, so it is built from the
open-source BadVPN code on ARM. Both were verified working on
Oracle Ampere ARM64.

### Usage shows 0.00 GB for everyone
Usage is collected every 5 minutes by cron
(`/etc/cron.d/autovpn-usage`). Wait 5 minutes after creating a user,
or run the collector once by hand:
`bash /etc/autoscriptvpn/tools/usage-collect.sh`
and check `/etc/vpn/usage/*.json`. Xray usage needs the statistics API
inbound (port 10085) — check that `xray` is active.

### I want to remove everything
```bash
bash /etc/autoscriptvpn/uninstall.sh
```
It confirms full removal and separately offers to delete the source folder.
The shared installer lock prevents overlap with setup/update. It stops managed
services, removes project configurations and recognised firewall rules,
cleans Mieru startup hooks, restores an available Nginx default and removes
the marked login-menu block while retaining other root profile settings.
Unscoped MASQUERADE rules cannot be attributed safely and are retained when
not already removed by wg-quick. Existing input allowances may also remain.
Unix user accounts, including trials, are retained; remove known VPN users
explicitly with `userdel -f <username>`. Source checkouts and private update
recovery snapshots are retained unless removed separately.

## License

2026//ddftwb
