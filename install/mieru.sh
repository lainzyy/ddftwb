#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - install/mieru.sh
#  Installs Mieru (obfuscated proxy) on TCP port 9443.
#
#  Mieru is a proxy protocol designed for the strictest
#  censorship: its traffic is obfuscated (XChaCha20-Poly1305
#  with random padding, no recognizable handshake), so DPI
#  cannot classify it as a VPN. It runs on its own high
#  port (TCP 9443) — it needs no TLS certificate, no domain
#  and no SNI, so it cannot use the Facebook-bundle SNI
#  trick (its traffic carries no SNI at all).
#
#  The server binary is `mita`, installed from the
#  official .deb (amd64/arm64). There is NO armv7 build —
#  on armv7 the installer warns and skips Mieru.
#
#  Config is CLI-managed, not a plain file: `mita` stores
#  its config at /var/lib/mita/server_config.json and it is
#  changed with `mita replace config <file>` + `mita reload`
#  (user changes do NOT disturb active connections).
#  The project's user list lives in /etc/mieru/users.db
#  (lines "username password expiry"); rebuild-config.sh
#  regenerates the full JSON from it. NOTE: Mieru itself
#  has no per-user expiry — expiry is enforced by the
#  project's own tooling (check-limits.sh removes expired
#  users), same as Hysteria2/AnyTLS.
#
#  CRITICAL: Mieru keys are time-derived (2-minute buckets).
#  Client and server clocks must agree within 4 minutes or
#  nothing connects. NTP (systemd-timesyncd) is enabled here.
#
#  Binary: enfein/mieru releases (v3.40.0), .deb packages
#  mita_3.40.0_amd64.deb / mita_3.40.0_arm64.deb.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

[[ $EUID -eq 0 ]] || { err "Run as root."; exit 1; }

ARCH="$(detect_arch)"
if [[ "$ARCH" != "amd64" && "$ARCH" != "arm64" ]]; then
    # v2.47: exit non-zero with a clear message — the old warn + exit 0
    # recorded the module DONE even though Mieru was never installed.
    warn "Mieru has no official build for $ARCH — skipping it on this server."
    exit 3
fi

step "Installing Mieru..."
run_with_progress "Updating package lists" apt-get update -y || warn "apt update failed; continuing."

# Clock sync is critical for Mieru (keys are time-derived).
# Routed through run_with_progress (stdin /dev/null + timeout +
# DEBIAN_FRONTEND=noninteractive) — a bare apt-get can hang on a
# debconf prompt nobody can see (v2.41/v2.42 lesson).
run_with_progress "Installing systemd-timesyncd" apt-get install -y systemd-timesyncd || true
timedatectl set-ntp true 2>/dev/null || true
systemctl enable --now systemd-timesyncd 2>/dev/null || true

systemctl stop mita >/dev/null 2>&1 || true

# The mita service runs as User=mita / Group=mita (see the .deb's
# unit file). The .deb's postinst normally creates that user, but
# if it is ever missing (deleted, or a reinstall that skipped the
# postinst) systemd fails every start with 217/USER and the
# service stays down — the config files are left owned by the
# orphaned UID 1001. Recreate the user/group here (UID/GID 1001
# to match the existing file ownership) and fix ownership, so a
# missing user can never silently kill Mieru again.
if ! getent group mita >/dev/null 2>&1; then
    groupadd --system --gid 1001 mita 2>/dev/null || groupadd --system mita 2>/dev/null || true
fi
if ! getent passwd mita >/dev/null 2>&1; then
    useradd --system --uid 1001 --gid mita --home-dir /nonexistent --shell /usr/sbin/nologin mita 2>/dev/null \
        || useradd --system --gid mita --home-dir /nonexistent --shell /usr/sbin/nologin mita 2>/dev/null || true
fi
chown -R mita:mita /etc/mita /var/lib/mita 2>/dev/null || true

step "Downloading Mieru (mita) binary..."
MI_VER="3.40.0"
if [[ "$ARCH" == "amd64" ]]; then
    MI_DEB="mita_${MI_VER}_amd64.deb"
else
    MI_DEB="mita_${MI_VER}_arm64.deb"
fi
MI_URL="https://github.com/enfein/mieru/releases/download/v${MI_VER}/${MI_DEB}"
TMPD="$(mktemp -d)"
download "$MI_URL" "$TMPD/$MI_DEB" \
    || { err "Failed to download the Mieru binary."; rm -rf "$TMPD"; exit 1; }
verify_sha256 "$TMPD/$MI_DEB" "mieru-$ARCH" \
    || { err "Mieru package failed SHA-256 verification."; rm -rf "$TMPD"; exit 1; }
run_with_progress "Installing Mieru (mita) package" dpkg -i "$TMPD/$MI_DEB" \
    || run_with_progress "Fixing Mieru dependencies" apt-get install -f -y || true
rm -rf "$TMPD"
command -v mita >/dev/null 2>&1 || { err "Mieru (mita) binary missing after install."; exit 1; }
MI_VER_OUT=$(mita --version 2>/dev/null | head -n1 || echo "unknown")

if ss -tlnp 2>/dev/null | grep -q ":9443 "; then
    warn "Something already listens on TCP 9443 — Mieru may fail to bind."
fi

mkdir -p /etc/mieru
touch /etc/mieru/users.db
chmod 600 /etc/mieru/users.db 2>/dev/null || true  # v2.48: user DB holds passwords — root-only
# v2.55 (E6): mita refuses to start its server proxy when the user
# list is empty ("start mita server proxy failed: ... no user found")
# — a fresh install with no Mieru user failed all 3 start attempts
# and TCP 9443 never listened. Same as Hysteria2's empty userpass
# map. So when users.db is empty, add a placeholder user with a
# random password nobody knows, BEFORE the config is built and
# before the first `mita start` below.
if ! grep -q '[^[:space:]]' /etc/mieru/users.db 2>/dev/null; then
    _MI_PH_PASS="$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 32)"
    printf 'placeholder %s 2099-01-01\n' "$_MI_PH_PASS" >> /etc/mieru/users.db
fi

# Write the base config (users are filled in by rebuild-config.sh).
# v2.55 (E1): -f, not -x — a fresh `git clone` leaves the builder mode 664.
if [[ -f "$SCRIPT_DIR/mieru/rebuild-config.sh" ]]; then
    bash "$SCRIPT_DIR/mieru/rebuild-config.sh" 2>/dev/null \
        || warn "rebuild-config.sh failed — writing a minimal config."
fi
# Fallback: if the config is still not applied (rebuild script absent
# or failed), apply a minimal one directly so the service can start.
# NOTE (v2.55/E6): an empty users list does NOT start the proxy —
# mita refuses with "no user found". The :9443 check below still
# fails loudly if the proxy never starts.
if ! mita describe config 2>/dev/null | grep -q "portBindings"; then
    cat > /tmp/mita.json <<'EOF'
{
  "portBindings": [{ "port": 9443, "protocol": "TCP" }],
  "users": [],
  "loggingLevel": "INFO"
}
EOF
    mita replace config /tmp/mita.json 2>/dev/null || true
    rm -f /tmp/mita.json
fi

# Start the daemon first, THEN start the server, then verify.
# `mita start` is a runtime RPC command: it tells the running
# daemon to start the proxy server, but the "started" state does
# not survive a daemon restart. The old order ran `mita start`
# and then enable_service (which does `systemctl restart mita`),
# so the restart wiped the started state and the server ended
# up STOPPED with no listener on :9443 — even though the daemon
# was up and the install reported success (found live on a fresh
# Hostinger install, v2.44). So the start must come AFTER the
# final daemon (re)start, and the listener must be verified.
# Portable: only the `mita` CLI and the :9443 listener are used
# — no provider or architecture assumptions.
enable_service mita
_MI_OK=0
for _i in 1 2 3; do
    mita start 2>/dev/null || true
    sleep 2
    if ss -tln 2>/dev/null | grep -q ':9443 '; then
        _MI_OK=1
        break
    fi
done
if (( _MI_OK == 0 )); then
    warn "Mieru server is not listening on TCP 9443 after 3 attempts. mita status:"
    mita status 2>&1 | head -5 >&2 || true
    # NOTE (v2.55/E6): a missing :9443 listener here is a real start
    # failure. The old v2.48 note claimed an empty users list was
    # valid — disproven live: mita refuses to start with no users
    # ("no user found"), which is why users.db now always holds at
    # least the placeholder (see above).
    exit 1
fi
# v2.52: `mita start` is runtime-only state — a daemon restart (or a
# reboot) wipes it, so the Mieru server stays down until it is
# re-run. A oneshot unit runs it at boot, after the daemon is up;
# tools/update.sh and the panel/bot re-run it after every restart.
cat > /etc/systemd/system/mita-start.service <<'EOF'
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
[Unit]
Description=Start the Mieru server (runtime state lost on daemon restart)
After=mita.service
Wants=mita.service

[Service]
Type=oneshot
ExecStart=/usr/bin/mita start
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
chmod 644 /etc/systemd/system/mita-start.service
systemctl daemon-reload 2>/dev/null || true
systemctl enable mita-start.service 2>/dev/null || true
ok "Mieru installed ($MI_VER_OUT). TCP port 9443 | Users: /etc/mieru/users.db"
