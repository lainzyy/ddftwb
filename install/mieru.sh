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
    warn "Mieru has no official build for $ARCH — skipping Mieru install."
    exit 0
fi

step "Installing Mieru..."
run_with_progress "Updating package lists" apt-get update -y || warn "apt update failed; continuing."

# Clock sync is critical for Mieru (keys are time-derived).
apt-get install -y systemd-timesyncd >/dev/null 2>&1 || true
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
dpkg -i "$TMPD/$MI_DEB" 2>/dev/null || apt-get install -f -y >/dev/null 2>&1 || true
rm -rf "$TMPD"
command -v mita >/dev/null 2>&1 || { err "Mieru (mita) binary missing after install."; exit 1; }
MI_VER_OUT=$(mita --version 2>/dev/null | head -n1 || echo "unknown")

if ss -tlnp 2>/dev/null | grep -q ":9443 "; then
    warn "Something already listens on TCP 9443 — Mieru may fail to bind."
fi

mkdir -p /etc/mieru
touch /etc/mieru/users.db
# No default user is created; a fresh install starts empty.

# Write the base config (users are filled in by rebuild-config.sh).
if [[ -x "$SCRIPT_DIR/mieru/rebuild-config.sh" ]]; then
    bash "$SCRIPT_DIR/mieru/rebuild-config.sh" 2>/dev/null \
        || warn "rebuild-config.sh failed — writing a minimal config."
fi
# Fallback: if the config is still not applied (rebuild script absent
# or failed), apply a minimal one directly so the service can start.
# An empty users list is valid — the proxy runs, but nobody can
# authenticate until a user is added.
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

systemctl enable mita 2>/dev/null || true
systemctl start mita 2>/dev/null || true
mita start 2>/dev/null || true

enable_service mita
ok "Mieru installed ($MI_VER_OUT). TCP port 9443 | Users: /etc/mieru/users.db"
