#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - install/ssh.sh
#  SSH + WebSocket + BadVPN UDPGW + UDP Custom.
#
#  Downloads: exactly the old AutoscriptXRAY methods —
#  release deps-v2 at
#  https://github.com/PacketBreaker/AutoscriptXRAY/releases/download/deps-v2/
#  (dropbear-bin_2019.78-2build1_amd64.deb, dropbear_2019.78-2build1_all.deb,
#  badvpn-udpgw, udp-custom-linux-amd64). Go WebSocket services are
#  built from internal/go in the repo, as the old script does.
#
#  Transport note: the SSH WS services implement a minimal HTTP 101
#  upgrade tunnel (the kind injector-style clients expect). They do
#  NOT implement RFC 6455 WebSocket framing.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"
installer_begin "ssh dropbear dropbear-ws stunnel-ws ws-dropbear ws-stunnel udpgw udp-custom" \
    /usr/sbin/dropbear \
    /usr/bin/dbclient \
    /usr/bin/dropbearkey \
    /etc/dropbear \
    /usr/local/sbin/autovpn-udp-gate \
    /etc/default/dropbear \
    /etc/systemd/system/dropbear.service \
    /etc/issue.net \
    /usr/local/bin/dropbearws \
    /usr/local/bin/stunnelws \
    /usr/local/bin/ws-dropbear.py \
    /usr/local/bin/ws-stunnel.py \
    /etc/systemd/system/dropbear-ws.service \
    /etc/systemd/system/stunnel-ws.service \
    /etc/systemd/system/ws-dropbear.service \
    /etc/systemd/system/ws-stunnel.service \
    /usr/local/bin/badvpn-udpgw \
    /etc/systemd/system/udpgw.service \
    /usr/local/bin/udp-custom \
    /etc/udp-custom/config.json \
    /etc/systemd/system/udp-custom.service \
    /etc/profile.d/vpn-limit.sh || exit 1

BASE_DIR="$SCRIPT_DIR"

DEPS_VERSION="deps-v2"
RELEASE_URL="https://github.com/PacketBreaker/AutoscriptXRAY/releases/download/${DEPS_VERSION}"

[[ -f "$BASE_DIR/config/issue.net" ]] || {
    err "issue.net not found in $BASE_DIR/config."
    exit 1
}

run_with_progress "Updating package lists" apt update -y || warn "apt update failed; continuing."
run_with_progress "Installing SSH dependencies" apt install -y openssh-server curl wget python3 screen git \
    libtomcrypt1 libtommath1 || warn "Some SSH dependencies failed to install."
mkdir -p /usr/local/bin || exit 1

# ---------- Dropbear (old repo's exact release files) ----------
# amd64 keeps the old repo's pinned 2019.78 .deb files exactly.
# ARM has no amd64 .deb in the old repo, and dpkg -i of an amd64
# package on ARM fails and leaves apt broken (unmet dependencies),
# which then breaks every later apt install in the whole setup.
# So on ARM, Dropbear comes from the distro (apt) instead — 2022.83
# on Ubuntu 24.04 arm64 — and the version check below accepts it.
step "Installing Dropbear..."
ARCH="$(detect_arch)"
# v2.54: the pinned 2019.78 .deb links against libtomcrypt1 / libtommath1
# which do not exist (or have other names) on newer releases (Ubuntu 24.04+,
# Debian 12/13), and it is amd64-only. Try it on amd64, VERIFY that the
# binary really runs, and on any problem fall back to the distro package.
DROPBEAR_PINNED=0
DROPBEAR_READY=0
if command -v dropbear >/dev/null 2>&1 && dropbear -V 2>&1 | grep -qiE 'dropbear v[0-9]'; then
    DROPBEAR_READY=1
    step "Reusing the working Dropbear package and its host keys."
fi
if [[ "$ARCH" == "amd64" && "$DROPBEAR_READY" == 0 ]]; then
    DB_STAGE=$(mktemp -d) || exit 1
    _INSTALL_CLEANUP_PATHS+=("$DB_STAGE")
    cd "$DB_STAGE" || exit 1
    if download "${RELEASE_URL}/dropbear-bin_2019.78-2build1_amd64.deb" dropbear-bin.deb &&
        download "${RELEASE_URL}/dropbear_2019.78-2build1_all.deb" dropbear.deb &&
        verify_sha256 dropbear-bin.deb "dropbear-bin-amd64" &&
        verify_sha256 dropbear.deb "dropbear-all" &&
        run_with_progress "Installing Dropbear (amd64 .deb)" dpkg -i dropbear-bin.deb dropbear.deb &&
        dropbear -V 2>&1 | grep -qiE 'dropbear v[0-9]'; then
        DROPBEAR_PINNED=1
    else
        warn "The pinned Dropbear 2019.78 package is not usable on this OS — using the distro Dropbear instead."
        dpkg --remove --force-depends dropbear dropbear-bin >/dev/null 2>&1 || true
        run_with_progress "Repairing apt state" apt-get -f install -y || true
    fi
    cd "$SCRIPT_DIR" || exit 1
    rm -rf -- "$DB_STAGE"
fi
if ((DROPBEAR_READY == 0 && DROPBEAR_PINNED == 0)); then
    run_with_progress "Installing Dropbear ($ARCH, distro package)" apt install -y dropbear ||
        run_with_progress "Installing Dropbear (dropbear-bin)" apt install -y dropbear-bin ||
        {
            err "Failed to install Dropbear."
            exit 1
        }
fi
DROPBEAR_VER=$(dropbear -V 2>&1 || true)
echo "$DROPBEAR_VER" | grep -qi "dropbear" || {
    err "Dropbear binary does not run: $DROPBEAR_VER"
    exit 1
}
# The distro package may start/enable its own unit on port 22 — stop it; our unit below owns 109/143.
systemctl stop dropbear >/dev/null 2>&1 || true

mkdir -p /etc/dropbear || exit 1
[[ -f /etc/dropbear/dropbear_rsa_host_key ]] ||
    dropbearkey -t rsa -s 2048 -f /etc/dropbear/dropbear_rsa_host_key >/dev/null 2>&1 ||
    dropbearkey -t rsa -f /etc/dropbear/dropbear_rsa_host_key >/dev/null 2>&1 || exit 1
[[ -f /etc/dropbear/dropbear_ecdsa_host_key ]] ||
    dropbearkey -t ecdsa -f /etc/dropbear/dropbear_ecdsa_host_key >/dev/null 2>&1 || exit 1
for _hostkey in /etc/dropbear/dropbear_{rsa,ecdsa}_host_key; do
    dropbearkey -y -f "$_hostkey" >/dev/null 2>&1 ||
        {
            err "Invalid Dropbear host key: $_hostkey. Restore it from backup."
            exit 1
        }
done

# ---------- SSH banner ----------
cp "$BASE_DIR/config/issue.net" /etc/issue.net || exit 1
chmod 644 /etc/issue.net || exit 1

# ---------- Dropbear config + service ----------
cat >/etc/default/dropbear <<'EOF' || exit 1
NO_START=0
DROPBEAR_PORT=109
DROPBEAR_EXTRA_ARGS="-p 143 -W 65536 -b /etc/issue.net"
DROPBEAR_RECEIVE_WINDOW=65536
EOF
cat >/etc/systemd/system/dropbear.service <<'EOF' || exit 1
# 2026//ddftwb
[Unit]
Description=Dropbear SSH Server
After=network.target

[Service]
ExecStart=__DROPBEAR_BIN__ -E -F -p 109 -p 143 -W 65536 -b /etc/issue.net
Restart=always

[Install]
WantedBy=multi-user.target
EOF

# ---------- Go WebSocket services (built from internal/go, as before) ----------
step "Building Go WebSocket services..."
# v2.54: the distro Go is too old on Ubuntu 20/22 and Debian 10/11 — ensure_go
# installs an official toolchain. If the build still fails, the bundled Python
# implementation of the same two services (same ports) is used instead, so SSH
# WebSocket never ends up missing.
GO_WS_OK=0
WS_BUILD_STAGE=$(mktemp -d /usr/local/bin/.ssh-build.XXXXXX) || exit 1
_INSTALL_CLEANUP_PATHS+=("$WS_BUILD_STAGE")
if ensure_go && cd "$BASE_DIR/internal/go"; then
    export HOME="${HOME:-/root}" GOFLAGS="-buildvcs=false" CGO_ENABLED=0
    if run_with_progress "Building dropbearws" go build -ldflags="-s -w" -o "$WS_BUILD_STAGE/dropbearws" ./dropbear-ws &&
        run_with_progress "Building stunnelws" go build -ldflags="-s -w" -o "$WS_BUILD_STAGE/stunnelws" ./stunnel-ws; then
        GO_WS_OK=1
    fi
fi
if ((GO_WS_OK == 1)); then
    install_binary "$WS_BUILD_STAGE/dropbearws" /usr/local/bin/dropbearws || exit 1
    install_binary "$WS_BUILD_STAGE/stunnelws" /usr/local/bin/stunnelws || exit 1
    cp "$BASE_DIR/internal/go/dropbear-ws.service" /etc/systemd/system/dropbear-ws.service || exit 1
    cp "$BASE_DIR/internal/go/stunnel-ws.service" /etc/systemd/system/stunnel-ws.service || exit 1
else
    warn "Go build unavailable — using the Python WebSocket services (ws-dropbear / ws-stunnel) on the same ports."
fi

# ---------- Python WebSocket services (fallback implementation) ----------
# Installed but NOT started by default: the Go services above already
# listen on 2082/2096. To use the Python services instead, stop
# dropbear-ws/stunnel-ws and enable ws-dropbear/ws-stunnel.
cp "$BASE_DIR/sshws/ws-dropbear.py" /usr/local/bin/ws-dropbear.py || exit 1
cp "$BASE_DIR/sshws/ws-stunnel.py" /usr/local/bin/ws-stunnel.py || exit 1
chmod +x /usr/local/bin/ws-dropbear.py /usr/local/bin/ws-stunnel.py || exit 1
cp "$BASE_DIR/sshws/ws-dropbear.service" /etc/systemd/system/ws-dropbear.service || exit 1
cp "$BASE_DIR/sshws/ws-stunnel.service" /etc/systemd/system/ws-stunnel.service || exit 1

if ((GO_WS_OK == 1)); then
    WS_DB_UNIT=dropbear-ws
    WS_ST_UNIT=stunnel-ws
else
    WS_DB_UNIT=ws-dropbear
    WS_ST_UNIT=ws-stunnel
fi
DB_BIN="$(command -v dropbear 2>/dev/null || echo /usr/sbin/dropbear)"
sed -i "s#__DROPBEAR_BIN__#$DB_BIN#" /etc/systemd/system/dropbear.service || exit 1

# ---------- BadVPN UDPGW ----------
# User-approved 2026-12-07: amd64/arm64 try Dean v0.2.0, then azziz
# v1.2.0. armv7, or failure of both Rust sources, uses the C source build.
# BadVPN and UDP Custom are optional; failures must not block core SSH.
step "Installing BadVPN UDPGW..."

# Emit "<url> <checksum-key> <kind>" in the approved fallback order.
# Update release tags and install/checksums.sha256 together.
_badvpn_rs_sources() {
    case "$1" in
        amd64)
            echo "https://github.com/Dean6767/RustBadVpnUdpgw/releases/download/v0.2.0/badvpn-udpgw-v0.2.0-x86_64-linux-musl.tar.gz badvpn-dean-amd64 tarball"
            echo "https://github.com/azziz1601/badvpn-udpgw-rs/releases/download/v1.2.0/badvpn-udpgw-linux-amd64 badvpn-azziz-amd64 raw"
            ;;
        arm64)
            echo "https://github.com/Dean6767/RustBadVpnUdpgw/releases/download/v0.2.0/badvpn-udpgw-v0.2.0-aarch64-linux-musl.tar.gz badvpn-dean-arm64 tarball"
            echo "https://github.com/azziz1601/badvpn-udpgw-rs/releases/download/v1.2.0/badvpn-udpgw-linux-arm64 badvpn-azziz-arm64 raw"
            ;;
    esac
}

# Verify and smoke-test the staged binary before installing it.
_install_badvpn_rs() {
    local -a sources
    local line url key kind tmp src member
    mapfile -t sources < <(_badvpn_rs_sources "$ARCH")
    for line in "${sources[@]}"; do
        [[ -n "$line" ]] || continue
        read -r url key kind <<<"$line"
        tmp="$(mktemp -d)" || return 1
        src=""
        if download "$url" "$tmp/asset" && verify_sha256 "$tmp/asset" "$key"; then
            if [[ "$kind" == "tarball" ]]; then
                member="${url##*/}"
                member="${member%.tar.gz}/badvpn-udpgw"
                if tar -xzf "$tmp/asset" -C "$tmp" "$member" 2>/dev/null; then
                    src="$tmp/$member"
                fi
            else
                src="$tmp/asset"
            fi
            if [[ -n "$src" && -f "$src" ]] && chmod 755 "$src" &&
                timeout 10 "$src" --help >/dev/null 2>&1 &&
                install_binary "$src" /usr/local/bin/badvpn-udpgw; then
                rm -rf "$tmp"
                step "badvpn-udpgw installed from $key."
                return 0
            fi
        fi
        rm -rf "$tmp"
        warn "badvpn-udpgw source '$key' failed download, verification, execution or installation — trying the next one."
    done
    return 1
}

_install_badvpn() {
    if [[ "$ARCH" == "amd64" || "$ARCH" == "arm64" ]]; then
        _install_badvpn_rs && return 0
        warn "Both Rust badvpn-udpgw sources failed for $ARCH — building from source (ambrop72/badvpn) instead."
    else
        warn "BadVPN UDPGW has no prebuilt $ARCH build — building from source (ambrop72/badvpn)..."
    fi
    run_with_progress "Installing BadVPN build tools" apt-get install -y cmake build-essential git || return 1
    local build_stage
    build_stage=$(mktemp -d) || return 1
    _INSTALL_CLEANUP_PATHS+=("$build_stage")
    git clone --depth 1 https://github.com/ambrop72/badvpn.git "$build_stage/source" || return 1
    # CMAKE_POLICY_VERSION_MINIMUM: CMake 4.x (Debian 13 / Ubuntu 26) refuses the
    # old cmake_minimum_required(2.8) of BadVPN without it.
    (cd "$build_stage/source" && mkdir -p build && cd build &&
        cmake -DBUILD_NOTHING_BY_DEFAULT=1 -DBUILD_UDPGW=1 -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DCMAKE_C_FLAGS="-Wno-error" .. &&
        make -j"$(nproc)") || return 1
    install_binary "$build_stage/source/build/udpgw/badvpn-udpgw" /usr/local/bin/badvpn-udpgw || return 1
    rm -rf -- "$build_stage"
    return 0
}
if _install_badvpn; then
    cp "$BASE_DIR/sshws/udpgw.service" /etc/systemd/system/udpgw.service || exit 1
else
    warn "BadVPN UDPGW could not be installed — skipping it (SSH keeps working; re-run install/ssh.sh later to retry)."
    # The staged attempt leaves an existing binary and unit intact.
    [[ ! -f /usr/local/bin/badvpn-udpgw ]] || step "Retaining the previous UDPGW binary."
fi

# ---------- UDP Custom (old repo's exact release file) ----------
# amd64: the old repo ships an x86-64 binary. Upstream
# (http-custom/udp-custom) is closed-source and publishes amd64 only.
# ARM: there is no official arm64 build. The only arm64 build is an
# unverified third-party one (powermx/udp-custom-arm64) — used here
# because there is no official alternative. It was verified working
# on Oracle Ampere ARM64 (v2.21). Use at your own risk.
step "Installing UDP Custom..."
_install_udp_custom() {
    local url key soft=""
    if [[ "$ARCH" == "amd64" ]]; then
        url="${RELEASE_URL}/udp-custom-linux-amd64"
        key="udp-custom-amd64"
    elif [[ "$ARCH" == "arm64" ]]; then
        warn "UDP Custom has no official $ARCH build — using third-party arm64 build (powermx/udp-custom-arm64, unverified)..."
        url="https://raw.githubusercontent.com/powermx/udp-custom-arm64/main/udp-custom-linux-arm64"
        key="udp-custom-arm64"
        soft="soft"
    else
        warn "UDP Custom has no build for $ARCH — skipping it."
        return 1
    fi
    # v2.55 (E5): download() sends curl's stderr to /dev/null in non-TTY
    # mode, so a transient download failure used to surface only as the
    # generic "could not be installed" warning with no cause (attempt 2
    # of the v2.54 install). Log curl's exit code and the URL so the
    # failure is diagnosable (6=DNS, 7=connect, 22=HTTP error, 28=timeout,
    # 35=SSL). verify_sha256 already logs a mismatch itself.
    local _dl_rc=0
    download_verified_binary "$url" /usr/local/bin/udp-custom "$key" "$soft" || _dl_rc=$?
    if ((_dl_rc != 0)); then
        warn "UDP Custom download failed (curl exit $_dl_rc) from $url."
        return 1
    fi
    chmod +x /usr/local/bin/udp-custom || return 1
    mkdir -p /etc/udp-custom || return 1
    if [[ ! -f /etc/udp-custom/config.json ]]; then
        cp "$BASE_DIR/config/udp-custom.json" /etc/udp-custom/config.json || return 1
    fi
    jq empty /etc/udp-custom/config.json >/dev/null || return 1
    chmod 644 /etc/udp-custom/config.json || return 1
    cp "$BASE_DIR/sshws/udp-custom.service" /etc/systemd/system/udp-custom.service || return 1
}
if ! _install_udp_custom; then
    warn "UDP Custom could not be installed — skipping it (SSH keeps working)."
    [[ ! -f /usr/local/bin/udp-custom ]] || step "Retaining the previous UDP Custom binary and config."
fi

# ---------- permissions (644: services must be able to read them) ----------
# udpgw / udp-custom service files are installed on every arch now
# (amd64 from the old repo, ARM from source / third-party build).
chmod 644 /etc/systemd/system/dropbear.service /etc/systemd/system/ws-dropbear.service \
    /etc/systemd/system/ws-stunnel.service || exit 1
[[ ! -f /etc/systemd/system/dropbear-ws.service ]] || chmod 644 /etc/systemd/system/dropbear-ws.service || exit 1
[[ ! -f /etc/systemd/system/stunnel-ws.service ]] || chmod 644 /etc/systemd/system/stunnel-ws.service || exit 1
[[ ! -f /etc/systemd/system/udpgw.service ]] || chmod 644 /etc/systemd/system/udpgw.service || exit 1
[[ ! -f /etc/systemd/system/udp-custom.service ]] || chmod 644 /etc/systemd/system/udp-custom.service || exit 1

# ---------- SSH login guard (limits hook — see tools/check-limits.sh) ----------
# Non-root interactive logins run /etc/profile.d/vpn-limit.sh, which
# blocks the login when the account is over its connection limit.
# (Root is never blocked.)
cat >/etc/profile.d/vpn-limit.sh <<'EOF' || exit 1
#!/bin/bash
# 2026//ddftwb
# AutoVPN-Pro login guard: enforces the per-account connection limit.
[[ "$USER" == "root" ]] && return
LIMIT_FILE="/etc/vpn/users/$USER.json"
[[ -f "$LIMIT_FILE" ]] || return
# Trial accounts (ssh/trialssh.sh) live for 1 hour only: a
# /etc/vpn/users/<user>.trial marker holds the creation epoch (v2.47).
TRIAL_FILE="/etc/vpn/users/$USER.trial"
if [[ -f "$TRIAL_FILE" ]]; then
    TRIAL_START=$(tr -d '[:space:]' < "$TRIAL_FILE" 2>/dev/null)
    if [[ "$TRIAL_START" =~ ^[0-9]+$ ]] && (( $(date +%s) - TRIAL_START > 3600 )); then
        echo ""
        echo "Trial account $USER expired (1-hour trial)."
        echo ""
        sleep 2
        exit 1
    fi
fi
LIMIT=$(grep -o '"conn_limit"[[:space:]]*:[[:space:]]*[0-9]*' "$LIMIT_FILE" | grep -o '[0-9]*$')
[[ -z "$LIMIT" || "$LIMIT" == "0" ]] && return
COUNT=$(who 2>/dev/null | awk -v u="$USER" '$1 == u' | wc -l)
if (( COUNT > LIMIT )); then
    echo ""
    echo "Connection limit reached for $USER (limit: $LIMIT)."
    echo "Too many simultaneous sessions. Disconnect one and try again."
    echo ""
    sleep 2
    exit 1
fi
EOF
chmod +x /etc/profile.d/vpn-limit.sh || exit 1

# The restart hook must exist before UDP Custom starts.
configure_udp_gate "$@" || {
    err "Could not install the UDP routing helper."
    exit 1
}

# ---------- start services ----------
# udpgw / udp-custom are installed on every arch now.
SSH_SERVICES=(ssh dropbear "$WS_DB_UNIT" "$WS_ST_UNIT")
[[ -f /etc/systemd/system/udpgw.service ]] && SSH_SERVICES+=(udpgw)
[[ -f /etc/systemd/system/udp-custom.service ]] && SSH_SERVICES+=(udp-custom)
# Only one implementation may own each WS/WSS port after reinstall.
if ((GO_WS_OK)); then
    systemctl disable --now ws-dropbear ws-stunnel >/dev/null 2>&1 || true
else
    systemctl disable --now dropbear-ws stunnel-ws >/dev/null 2>&1 || true
fi
systemctl daemon-reload || exit 1
for svc in "${SSH_SERVICES[@]}"; do
    enable_service "$svc" || exit 1
done
sleep 2
for svc in "${SSH_SERVICES[@]}"; do
    systemctl is-active --quiet "$svc" || {
        err "Service $svc is not active."
        exit 1
    }
done
# Verify the listeners — a service can report active while not
# bound (bind failure, missing dep). One retry per service, then
# fail loudly instead of printing ok for a dead SSH path.
# Ports: ssh 22, dropbear 109, dropbear-ws (Go) 2082,
# stunnel-ws (Go) 2096, udpgw 7300, udp-custom 36712.
# v2.55 (E5): the Go WS services bind the dual-stack wildcard (*:2082 /
# *:2096), so a 127.0.0.1 pattern can never match — check the port on any
# interface, like ssh/dropbear above. udpgw is a TCP service (it listens
# on 127.0.0.1:7300 TCP), so it needs -tln, not -uln.
_SSH_FAILED=""
_chk_listen() { # $1=unit $2=ss flags $3=pattern
    systemctl cat "$1" >/dev/null 2>&1 || return 0
    systemctl is-active --quiet "$1" && ss "$2" 2>/dev/null | grep -qE "$3" && return 0
    systemctl restart "$1" >/dev/null 2>&1 || true
    sleep 2
    ss "$2" 2>/dev/null | grep -qE "$3" && return 0
    _SSH_FAILED="$_SSH_FAILED $1"
}
_chk_listen ssh -tln ':22 '
_chk_listen dropbear -tln ':109 '
_chk_listen "$WS_DB_UNIT" -tln ':2082 '
_chk_listen "$WS_ST_UNIT" -tln ':2096 '
_chk_listen udpgw -tln ':7300 '
_chk_listen udp-custom -uln ':36712 '
if [[ -n "$_SSH_FAILED" ]]; then
    warn "These SSH services are not listening after a restart:${_SSH_FAILED} — check 'systemctl status <service>'."
    exit 1
fi

# v2.52: hold the pinned amd64 .deb versions ONLY on amd64. On ARM
# Dropbear comes from the distro (apt), and holding it there blocked
# its security updates.
if ((DROPBEAR_PINNED == 1)); then
    apt-mark hold dropbear dropbear-bin >/dev/null 2>&1 || true
fi

cat >>/root/log-install.txt <<'EOF'

----------------------------------------
SSH PANEL
----------------------------------------
OpenSSH             : 22
Dropbear            : 109,143
SSH WS (no TLS)     : 80,2082
SSH WSS (TLS)       : 443,2096
BadVPN UDPGW        : 7300
UDP Custom          : 1-65535
----------------------------------------
EOF

ok "SSH + WebSocket + UDPGW + UDP Custom installed."
ss -tulnp 2>/dev/null | grep -E '22|109|143|2082|2096|7300|36712' || true
