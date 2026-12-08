#!/bin/bash
# 2026//ddftwb
# Stage a complete installed script tree before replacing the live directory.
# Called by setup and update; the caller holds the installer lock.
deploy_script_tree() {
    local source="$1" defer="${2:-}" target=/etc/autoscriptvpn stage candidate name
    local -a directories=(ssh xray wg udp openvpn hysteria hysteria1 anytls juicity mieru tuic ikev2 dnsboost dnstt reality slipstream tools webui install config internal/go sshws)
    local -a files=(theme.sh lib.sh menu.sh uninstall.sh VERSION)
    [[ "$source" != "$target" ]] || {
        err "Run setup/update from a separate source checkout."
        return 1
    }
    stage=$(mktemp -d /etc/.autovpn-deploy.XXXXXX) || return 1
    candidate="$stage/new"
    mkdir -p "$candidate" || {
        rm -rf -- "$stage"
        return 1
    }
    if [[ -d "$target" ]] && ! cp -a "$target/." "$candidate/"; then
        err "Could not stage the current script tree; the live install is unchanged."
        rm -rf -- "$stage"
        return 1
    fi
    for name in "${directories[@]}"; do
        if [[ ! -d "$source/$name" ]] || ! mkdir -p "$candidate/$name" ||
            ! cp -a "$source/$name/." "$candidate/$name/"; then
            err "Could not stage $name; the live install is unchanged."
            rm -rf -- "$stage"
            return 1
        fi
    done
    for name in "${files[@]}"; do
        if [[ ! -s "$source/$name" ]]; then
            err "Required source file is missing or empty: $name"
            rm -rf -- "$stage"
            return 1
        fi
        [[ "$name" != VERSION || "$defer" != --defer-version ]] || continue
        cp -p "$source/$name" "$candidate/$name" || {
            rm -rf -- "$stage"
            return 1
        }
    done
    if ! find "$candidate" -type f \( -name '*.sh' -o -name 'm-*' -o -name tools-menu \) -exec chmod 755 {} + ||
        ! chmod 644 "$candidate/theme.sh" "$candidate/lib.sh" ||
        ! chmod 755 "$candidate"; then
        rm -rf -- "$stage"
        return 1
    fi
    if [[ -e "$target" ]] && ! mv -- "$target" "$stage/previous"; then
        rm -rf -- "$stage"
        return 1
    fi
    if ! mv -- "$candidate" "$target"; then
        if [[ -d "$stage/previous" ]] && ! mv -- "$stage/previous" "$target"; then
            err "Script tree promotion failed. Recover the previous install from $stage/previous."
            return 1
        fi
        rm -rf -- "$stage"
        return 1
    fi
    rm -rf -- "$stage"
}

# Use links for every entry point so an update never leaves stale copied menus.
install_menu_links() {
    local m d src t
    ln -sf /etc/autoscriptvpn/menu.sh /usr/bin/menu || return 1
    ln -sf /etc/autoscriptvpn/menu.sh /usr/local/bin/vpn || return 1
    for m in m-ssh m-vmess m-vless m-trojan m-ssws m-wg m-zivpn m-openvpn m-hysteria m-hysteria1 m-anytls m-juicity m-mieru m-tuic m-ikev2 m-dnsboost m-dnstt m-reality m-slipstream tools-menu; do
        src=""
        for d in ssh xray wg udp openvpn hysteria hysteria1 anytls juicity mieru tuic ikev2 dnsboost dnstt reality slipstream tools; do
            [[ ! -f "/etc/autoscriptvpn/$d/$m" ]] || src="/etc/autoscriptvpn/$d/$m"
        done
        [[ -n "$src" ]] || {
            err "Missing menu entry: $m"
            return 1
        }
        ln -sf "$src" "/usr/bin/$m" || return 1
    done
    for t in backup.sh speedtest.sh domain.sh running.sh list-users.sh online.sh; do
        [[ -f "/etc/autoscriptvpn/tools/$t" ]] || return 1
        ln -sf "/etc/autoscriptvpn/tools/$t" "/usr/bin/$t" || return 1
    done
}

install_mieru_start() {
    install -m 755 "$1/tools/mieru-start.sh" /usr/local/sbin/autovpn-mieru-start || return 1
    mkdir -p /etc/systemd/system/mita.service.d || return 1
    cat >/etc/systemd/system/mita.service.d/autovpn-start.conf <<'EOF' || return 1
# 2026//ddftwb
[Service]
ExecStartPost=/usr/local/sbin/autovpn-mieru-start
EOF
    # Superseded by ExecStartPost, which also runs on an ordinary restart.
    systemctl disable --now mita-start.service >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/mita-start.service || return 1
    systemctl daemon-reload
}
