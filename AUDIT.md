<!-- 2026//ddftwb -->
# Installation and service lifecycle audit — 2026-12-08

Scope: CLI and Telegram account integration, installer failure/retry/resume,
reinstall, config rebuild, updater, uninstall and managed service startup.
3x-ui and its bundled/default Xray are outside this integration.

## Changes and recovery guarantees

| Flow | Checked behaviour |
| --- | --- |
| Optional addons | OpenVPN and IKEv2 are excluded from default setup/resume/reinstall. CLI menus 14/23 install them explicitly; existing accounts and service management remain available. |
| Interactive setup | Domain labels/lengths and SlowDNS values are validated. Invalid main/AnyTLS input can be corrected; EOF fails without looping when no valid main domain exists. Resume synchronizes main-domain aliases with recovery if a write fails. DNS Boost/Slipstream reject invalid saved domains before generating configs. Full yes/no words work; AnyTLS retains a chosen subdomain across module retries. Closed custom-resolver prompts stop before persisting a partial choice. |
| Domain changes | CLI, Web UI and Telegram invoke tools/domain.sh. The installer lock and inherited gateway lock cover managed snapshots, domain/site edits and certificate deployment. Reported failures restore managed identity, TLS copies and prior service state; incomplete recovery retains its private snapshot. Existing client files, DNS tunnel delegations and IKEv2 RSA identity are not rewritten. |
| Management credentials | Telegram validates token/chat syntax and authenticates before replacing settings, with installer rollback on startup failure. Credential cancellation preserves prior settings. Web UI generated passwords are private and never logged; incomplete existing credentials and failed secret generation fail explicitly. |
| Installation concurrency | setup, managed module transactions, update and uninstall share an inherited flock. Child installers reuse the lock; independent operations fail before mutation. |
| Module failure/retry | Managed paths and prior active/enabled service states are snapshotted privately before modification. Normal failures restore bytes, modes, ownership and symlinks; failed recovery retains its backup and reports its location. Exit 3 is unsupported, not success. |
| Downloads/builds | Replacement binaries are staged before promotion. Working Dropbear and host keys are reused. Failed optional UDP downloads retain existing binaries/units. |
| Reinstall identity | WireGuard peers and private key, OpenVPN CA/PKI and DNSTT keypairs are reused. Incomplete existing identity state fails instead of silently rotating client trust. OpenVPN reinstall republishes the CRL and retains revocation enforcement. |
| Protocol rebuild | Hysteria1/2, Juicity, ZiVPN, Mieru and IKEv2 reject malformed/duplicate records. Config candidates are private; apply/restart failures restore previous configs. Account DBs remain unchanged by the rebuild. |
| Account deletion/expiry | Legacy DB deletes stage both active and parked DB rows; failed rebuild restores the exact DBs and keeps metadata/usage. Expiry applies one rebuild per DB protocol and retains failed batches for retry. WireGuard CLI/bot deletion and expiry stage full peer sections and retain client files/metadata until restart succeeds. OpenVPN retries CRL publication after partial revocation and propagates revoke/reload failures. |
| Mieru runtime | Native default config is /etc/mita/server.conf.pb, confirmed against upstream v3.40.0 pkg/appctl/server.go. JSON export is used to change users while retaining other settings. A bounded ExecStartPost helper starts and checks TCP 9443 after daemon starts/restarts. |
| Setup deployment | Complete script/template tree is staged before promotion. Menus/tools link to the installed tree. Root profile additions are marked and idempotent. Failed modules produce a nonzero setup result. |
| Update | One private clone, inherited lock, retained recovery snapshot, checked deployment and service restarts. Same-version changes apply; VERSION is published last. Gateway regeneration changes disk config without starting stopped services; listener checks follow direct/gated topology. Stopped services remain stopped and source checkouts are not reset. Missing protocols require explicit setup/menu installation. |
| Uninstall | Uses the same lock, refuses to remove files for services that remain active, cleans Mieru hooks and recognisable VPN firewall rules, retains unrelated/unattributable NAT and Unix accounts. Firewall cleanup runs before deleting managed unit/config files. |
| DNS tunnel domains | The four NS domains (SlowDNS, DNS Boost, Slipstream, SlowDNS-Xray) are validated against each other: a candidate equal to, or nested under, a name another tunnel already answers for is refused before anything is written (`ns_domain_conflict` in `install/common.sh`). A tunnel never conflicts with its own saved domain, so re-runs and resumes stay idempotent. SlowDNS-Xray additionally probes the NS record after install and reports OK/MISSING/MISMATCH without failing the module. |

Snapshots are recovery for reported command/validation/startup failures, not
an ACID transaction across the machine. Package-manager state, external ACME
orders/registration, sysctl changes and live firewall changes are not undone.
A power loss or SIGKILL can interrupt promotion/recovery. Inspect the reported
private snapshot before repairing an incomplete operation.

Account databases and mutable account metadata are deliberately excluded from
installer snapshots. Run installation/domain changes and account operations
serially. The sing-box account backend has its own shared user lock; legacy
Xray and other protocol writers are not all serialised with installer work.
Legacy add/renew/quota scripts do not all share the new deletion recovery
path. A failed operation there can still require account-level recovery even
when the previous service config was restored; inspect the DB and retry the
rebuild. Do not infer full legacy account-transaction coverage from installer
or sing-box rollback tests.

The updater's retained paths manifest maps numbered snapshot entries to their
original paths; a missing entry means that path was absent at backup time.
The services manifest records prior active/enabled state. Snapshots contain
private keys/configuration: keep them root-only and restore only after stopping
concurrent management operations. Never copy an entire snapshot into the script
tree or overwrite newer accounts with old account backups.

## Automated coverage

- tests/test_interactive_setup.py exercises actual prompt/domain scripts
  with remapped files and fake services, including invalid input/EOF,
  cancellation, resume aliases, inherited gateway locking, AnyTLS retry,
  certificate/service rollback and credential failures. Extracted Web UI
  and Telegram handlers verify delegation to the same domain transaction.
- tests/test_install_lifecycle.py executes the real transaction/deployment
  helpers and rebuild/updater scripts with filesystem remapping and fake
  services. Cases include missing/changed paths, nested key permissions,
  symlink targets, inherited locking, restart failure, malformed/tab-separated
  DB records, failed deployment/migration, same-version updates, direct/gated
  NGINX listeners, stopped gateway state, DB deletion/expiry retries, IKEv2
  secret reload failure, OpenVPN CRL retry and uninstall failure ordering.
- tests/test_singbox_install.py covers fresh/reinstall failure and service
  state recovery for AnyTLS/TUIC installers.
- tests/test_firewall_cleanup.py ensures unrelated/unscoped NAT survives and
  checks VPN pool/IKEv2 rules on nonstandard interfaces.
- Existing tests cover shared sing-box CLI/bot/expiry operations, Xray users,
  UDP rule ordering, gateway/certificate rollback and native routing probes.
- Go and Python SSH transport suites cover framing limits, TLS, payload
  forwarding, deadlines and connection lifetime behaviour.
- tests/test_protocol_menus.py drives the real protocol submenu entry
  points (EOF at selection, failed and successful restart, inactive
  units, log/back navigation, account dispatch) and all 28 Xray
  option/protocol combinations, with theme rendering stubbed out.
  The SlowDNS-Xray submenu is part of that set (9 menu tests total).
- tests/test_protocol_menus.py also covers the SlowDNS-Xray transport
  front (menu 29): closed-stdin exit, failed/successful restart of
  `slowdns-xray dns-router`, inactive-unit reporting, log/back
  navigation, and the client-config export — it must print the
  `dnstt-client` command and decode to VMess WS/TCP links bound to
  127.0.0.1:10000 for an account that already exists, and it must
  refuse to invent links when the module is not installed.
- tests/test_account_lifecycle.py covers account operations whose
  failure used to report success: ZiVPN add/trial rebuild rollback,
  ZiVPN renew abort with the old expiry retained, SSH edit at EOF
  (never generating or applying an unseen password) and WireGuard peer
  rollback on both client-write and restart failure.

Run from the repository root:

```bash
# 2026//ddftwb
python3 -m unittest discover -s tests -v
python3 -m unittest discover -s sshws -p 'test_*.py' -v
(cd internal/go && go test -count=1 -timeout=30s ./... && go vet ./...)
find . -type f \( -name '*.sh' -o -name 'm-*' -o -name tools-menu \) -not -path './.git/*' -not -path './deps/*' -print0 | xargs -0 -n1 bash -n
find . -type f \( -name '*.sh' -o -name 'm-*' -o -name tools-menu \) -not -path './.git/*' -not -path './deps/*' -print0 | xargs -0 shellcheck -S error
find . -type f \( -name '*.sh' -o -name 'm-*' -o -name tools-menu \) -not -path './.git/*' -not -path './deps/*' -print0 | xargs -0 shfmt -d -i 4 -ci
python3 -m py_compile webui/app.py webui/telegram_bot.py tools/firewall-cleanup.py
git diff --check
```

Native gateway tests require GATE_NATIVE_BIN_DIR for HAProxy/NGINX/stunnel
and XRAY_TEST_BINARY for Xray. GATE_SLOW_TEST=1 includes the >60-second
idle connection probe. Without these inputs the corresponding tests skip;
a skipped test is not proof of interoperability.

Validation for this audit: the complete native-enabled suite passed
**202 tests**, including authenticated Xray WS/WSS/gRPC and the 65-second
idle probe. The protocol-menu suite passed 9 tests and the account
lifecycle suite 7 tests. Go tests/vet, 32 Python SSH transport tests,
whole-tree Bash syntax, `shfmt -d -i 4 -ci` and ShellCheck at every
severity (0 findings across all 179 tracked shell scripts) passed, as did
`git diff --check`.

shfmt runs with `-i 4 -ci`: this repo indents four spaces and nests
`case` arms. Default tabs would rewrite every file, and `-bn` would
rewrite 54 more (trailing `&& \` continuations), so neither is used.
Formatting is not cosmetic here — `shfmt` canonicalises redirections
(`cat > /path` becomes `cat >/path`), which is why the native gateway
fixture now matches `cat >+\s*/etc/stunnel/stunnel.conf` instead of
requiring a space.

Full runs occasionally returned HTTP 502 from the native gateway
tests (`test_tunnel_survives_more_than_sixty_seconds_idle`,
`test_ws_and_wss_paths_with_and_without_alpn`); the isolated native
class (9 tests) passed every time. The idle test prints
`nginx-error.log` on a handshake failure, and that capture showed
`connect() failed (111: Connection refused) ... upstream:
http://127.0.0.1:<port>/vmess` — nginx proxying to an upstream socket
that had already closed, next to stray bytes from unrelated local
traffic on this shared Android/Termux dev host hitting the test's
PROXY-protocol listener. The 502 was therefore a port/startup race in
the fixture (a port picked by bind-to-0 and immediately released could
be taken by another process before the real listener bound), not a
gateway config regression; it reproduced only under full-suite load.
The fixture now holds every reserved port until its listener binds
(`reserve()`/`release()` in `setUpClass`, and the holders are dropped
right before each process starts), which closes that window. Nothing
above concerns the deployed server: the target is a fresh Ubuntu/Debian
VPS with no such local traffic.

## Required fresh-VPS checks

1. Install on fresh Debian/Ubuntu amd64 and arm64 with a real domain, DNS
   delegation and valid certificate. Capture setup exit status and unit logs.
2. Force a download failure, bad config and failed restart; retry/resume and
   confirm prior services, config modes, account DBs and client keys survive.
3. Create accounts through CLI and Telegram; connect real clients, then renew,
   delete and expire them. Verify the original 3x-ui core is unchanged.
4. Reinstall with existing WireGuard peers, OpenVPN clients and DNSTT keys;
   compare identities and connect existing clients again.
5. Restart/reboot Mieru; verify its proxy and TCP 9443, not just systemd state.
6. Test direct/public WS/WSS, raw SSH TLS, gRPC, AnyTLS and TUIC. Repeat with
   UDP Custom restarted and ZiVPN rerun; inspect actual kernel NAT ordering.
7. Exercise certificate renewal/failure and confirm all active consumers use
   the resulting certificate; test failed gateway backend validation.
8. Apply same-version update with a deliberately stopped service. Confirm the
   service remains stopped, recovery snapshot exists and checkout stays intact.
9. Uninstall in a disposable VPS with unrelated NAT and custom root profile;
   confirm unrelated rules/settings and Unix accounts remain.

Termux cannot validate root/systemd/package-manager installation, ACME/DNS,
cloud firewall behaviour, kernel forwarding or external client compatibility.
Native AnyTLS/TUIC client/server interoperability and per-user traffic/session
counters remain unverified. Do not claim unified cross-core quota enforcement.
