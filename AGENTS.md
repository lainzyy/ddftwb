<!-- 2026//ddftwb -->
# AGENTS.md — AutoVPN-Pro

Bash/Go/Python VPN installer for Debian/Ubuntu VPS (improved copy of
AutoscriptXRAY). Focused Go/Python transport tests; no CI or lint config.

## Read first

`CONTRACT.md` is binding. Highest-impact rules it enforces:

Docs layout: `README.md` is the short front page (features,
requirements, quick install, doc index); `INSTALL.md` is the
step-by-step VPS deployment guide; `docs/CHANGELOG.md` holds all
version history; `docs/PROTOCOLS.md` the protocol and port tables;
`docs/REFERENCE.md` the counters, limits, downloads, transports,
gateway and debugging. Keep new prose in the matching file instead
of growing the README.

- **English only** everywhere; copyright line in EVERY file
  (`2026//ddftwb`).
  `verify_copyright()` in `install/common.sh` auto-restores it.
- **Sourcing rule**: never swap an upstream or change a release URL
  without explicit user approval. User-approved exceptions so far:
  Slipstream (2026-12-03) and the badvpn-udpgw swap (2026-12-07).
  Read `BACKUP-DEPS.md` before changing download URLs; it records current
  sources, versions, checksum coverage and floating/unverified exceptions.
  Follow the approved exceptions recorded in CONTRACT.md.
- Exact Xray inbound tags, ports, systemd unit names, config paths, and
  online-user/usage accounting rules. Copy them from CONTRACT.md; do not
  invent or renumber.

## Verification

The shell inventory is 179 files and includes the extensionless menus
(`m-*`, `tools-menu`) — a bare `-name '*.sh'` misses them. Keep a
newline-delimited list and feed it with `xargs -a`; this shell does not
word-split unquoted variables, so `shfmt -d $flags` silently reports zero
diffs if the list ends up as one word.

```bash
# 2026//ddftwb
find . \( -name '*.sh' -o -name 'm-*' -o -name tools-menu \) \
  -not -path './.git/*' -not -path './deps/*' -print0 \
  | xargs -0 -n1 bash -n

xargs -a shell-files.txt shellcheck -S error     # must be 0
xargs -a shell-files.txt shfmt -d -i 4 -ci       # must be 0 diffs
python3 -m py_compile webui/app.py webui/telegram_bot.py

# bundled SSH HTTP-upgrade transports
(cd internal/go && go test -count=1 -timeout=30s ./... && go vet ./...)
python3 -m unittest discover -s sshws -p 'test_*.py' -v
```

`shellcheck` over the whole tree must stay at **zero findings at every
severity**, not just `-S error`. Write `$var[[:space:]]` as
`${var}[[:space:]]` (SC1087) — shellcheck reads the former as array
indexing. That pattern is common in the `users.db` grep/sed lines, so
check it when touching those files.

shfmt runs with `-i 4 -ci` only: four-space indent, nested `case` arms.
Do not add `-bn` (rewrites 54 more files) and do not use the default tab
indent. Note that shfmt canonicalises redirections — `cat > /path` becomes
`cat >/path` — so any test that regex-matches shell source must allow
both forms.

This workspace is Termux/Android: the installer needs root + systemd on a
real VPS, so nothing here can be executed end-to-end. Real verification is
static review plus a fresh-VPS install (`screen -S setup ./setup.sh`).

## Architecture

- `setup.sh` — installer entry. Deliberately `set -u` and **no `set -e`**;
  failures are handled by `run_module()`. Runs modules in a fixed order
  (see the `run_module` block ~line 290) then installs the menu.
- `install/common.sh` — shared helpers (`run_module`, `download`,
  `verify_sha256`, `verify_listener`, `heal_services`, `detect_arch`).
  `install/<module>.sh` are the modules; one per protocol/feature.
- `menu.sh` + `theme.sh` + `lib.sh` — CLI menu, palette, shared logic.
  Installed to `/etc/autoscriptvpn/` and symlinked: `menu` / `vpn`.
- `webui/app.py` (Flask) and `webui/telegram_bot.py` (stdlib only) —
  they shell out only to the allowlisted tools in CONTRACT.md.
- Protocol dirs (`xray/`, `ssh/`, `udp/`, `hysteria1/`, …) hold the
  per-user scripts (add/del/list/rebuild + an extensionless `m-<proto>`
  submenu).

Exit-code contract for any module you write: `0` = done, `3` = not
supported on this server (recorded SKIPPED, not retried), anything else =
FAILED and retried up to 3× with `repair_environment` in between.

## Gotchas that will bite you

- **Repo checkouts lose the exec bit.** Gate on `-f`, never `-x`, for
  scripts (`run_module` invokes them via `bash`). This exact bug left a
  real install with a menu and zero services.
- **Scripts run from two locations**: the repo checkout and the installed
  copy under `/etc/autoscriptvpn/`. Every script starts with the
  theme/lib fallback loop (`for _t in /etc/autoscriptvpn/theme.sh
  /root/AutoVPN-Pro/theme.sh ./theme.sh; …`) — keep that pattern when
  adding a script.
- **`install/checksums.sha256`**: every downloaded binary needs a pinned
  64-char hash keyed `<binary>-<arch>` (`amd64|arm64|armv7` from
  `detect_arch()`). `verify_sha256` fails loudly on mismatch; `TODO <key>`
  warns and installs unverified. A truncated hash has broken installs
  twice (v2.56/v2.57 ZiVPN) — always paste the full 64 chars.
- **New module checklist**: add the `run_module` line in `setup.sh`, bump
  `MODULE_TOTAL` if it's a base module, add the dir to the `cp -rf` and
  `chmod 755` lists, and add a protocol dir + `m-<proto>` submenu.
- **`deps/` is an untracked local cache** of the AutoscriptXRAY `deps-v2`
  release assets (added manually). No script reads it — installers
  download from the release URL directly. Not gitignored; don't commit it.
- **`VERSION` has no trailing newline** (`2.59`). `theme.sh` reads it for
  the banner, so bump it together with the newest section in `docs/CHANGELOG.md`.
- Extensionless scripts (`m-*`, `tools-menu`) are installed to `/usr/bin`
  by name in `setup.sh` — renaming one means editing that loop.
- Hysteria1 (UDP 2005, `hysteria1-server`, JSON config) is a completely
  separate protocol from Hysteria2 (UDP 443, YAML). Don't cross the two.
