#!/bin/bash
# 2026//ddftwb
# Managed-file rollback for installer failures; package changes are not undone.
# Account DBs must not be included. Run account changes and installers serially.
installer_lock() {
    local lock_file="${AUTOVPN_INSTALL_LOCK_FILE:-/run/lock/autovpn-install.lock}"
    if [[ "${AUTOVPN_INSTALL_LOCK_HELD:-0}" == 1 && -e /proc/$$/fd/9 && "$lock_file" -ef /proc/$$/fd/9 ]]; then return 0; fi
    command -v flock >/dev/null 2>&1 || {
        err "flock (util-linux) is required for safe installation."
        return 1
    }
    mkdir -p "$(dirname "$lock_file")" || return 1
    exec 9>"$lock_file" || return 1
    flock -n 9 || {
        err "Another install, update or uninstall is running. Try again after it finishes."
        return 1
    }
    export AUTOVPN_INSTALL_LOCK_HELD=1
}

installer_begin() {
    local units="$1" path i unit state
    shift
    [[ $EUID -eq 0 ]] || {
        err "Run as root."
        return 1
    }
    installer_lock || return 1
    mkdir -p "${AUTOVPN_INSTALL_BACKUP_ROOT:-/etc/vpn}" || return 1
    _INSTALL_BACKUP=$(mktemp -d "${AUTOVPN_INSTALL_BACKUP_ROOT:-/etc/vpn}/.module-install.XXXXXX") || return 1
    _INSTALL_PATHS=("$@")
    _INSTALL_UNITS=()
    _INSTALL_ACTIVE=()
    _INSTALL_ENABLED=()
    _INSTALL_CLEANUP_PATHS=()
    for unit in $units; do
        state=$(systemctl is-enabled "$unit" 2>/dev/null || true)
        if [[ "$state" == masked* ]]; then
            err "Service $unit is masked. Unmask it explicitly before installing."
            rm -rf -- "$_INSTALL_BACKUP"
            return 1
        fi
        _INSTALL_UNITS+=("$unit")
        _INSTALL_ENABLED+=("$state")
        if systemctl is-active --quiet "$unit" 2>/dev/null; then _INSTALL_ACTIVE+=(1); else _INSTALL_ACTIVE+=(0); fi
        printf '%s\t%s\t%s\n' "$unit" "${_INSTALL_ACTIVE[-1]}" "$state" >>"$_INSTALL_BACKUP/services" || return 1
    done
    for i in "${!_INSTALL_PATHS[@]}"; do
        path="${_INSTALL_PATHS[$i]}"
        [[ "$path" == /* && "$path" != / && "$path" != */../* ]] || {
            err "Unsafe installer snapshot path: $path"
            rm -rf -- "$_INSTALL_BACKUP"
            return 1
        }
        printf '%s\t%s\n' "$i" "$path" >>"$_INSTALL_BACKUP/paths" || return 1
        if [[ -e "$path" || -L "$path" ]]; then
            cp -a -- "$path" "$_INSTALL_BACKUP/$i" || {
                err "Could not snapshot $path; installation was not started."
                rm -rf -- "$_INSTALL_BACKUP"
                return 1
            }
        fi
    done
    trap 'installer_finish $?' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
}

# diff checks bytes; the manifest also covers symlink destinations and mode/
# ownership changes below a directory (notably private keys inside a PKI).
_installer_path_same() {
    local saved="$1" live="$2"
    diff -qr --no-dereference -- "$saved" "$live" >/dev/null 2>&1 || return 1
    [[ "$(stat -c '%F:%a:%u:%g' "$saved")" == "$(stat -c '%F:%a:%u:%g' "$live" 2>/dev/null)" ]] || return 1
    if [[ -L "$saved" ]]; then
        [[ "$(readlink -- "$saved")" == "$(readlink -- "$live")" ]] || return 1
    elif [[ -d "$saved" ]]; then
        diff -q <(cd "$saved" && find . -printf '%P\t%y\t%m\t%U\t%G\t%l\n' | LC_ALL=C sort) \
            <(cd "$live" && find . -printf '%P\t%y\t%m\t%U\t%G\t%l\n' | LC_ALL=C sort) >/dev/null || return 1
    fi
}

installer_finish() {
    local rc="$1" i path unit state failed=0 changed=0
    trap - EXIT HUP INT TERM
    if ((rc != 0)); then
        for i in "${!_INSTALL_PATHS[@]}"; do
            path="${_INSTALL_PATHS[$i]}"
            if [[ -e "$_INSTALL_BACKUP/$i" || -L "$_INSTALL_BACKUP/$i" ]]; then
                _installer_path_same "$_INSTALL_BACKUP/$i" "$path" || changed=1
            elif [[ -e "$path" || -L "$path" ]]; then
                changed=1
            fi
        done
        for i in "${!_INSTALL_UNITS[@]}"; do
            unit="${_INSTALL_UNITS[$i]}"
            state=0
            systemctl is-active --quiet "$unit" 2>/dev/null && state=1
            [[ "$state" == "${_INSTALL_ACTIVE[$i]}" ]] || changed=1
            state=$(systemctl is-enabled "$unit" 2>/dev/null || true)
            [[ "$state" == "${_INSTALL_ENABLED[$i]}" ]] || changed=1
        done
        if ((changed)); then
            for unit in "${_INSTALL_UNITS[@]}"; do
                systemctl stop "$unit" >/dev/null 2>&1 || true
                if systemctl is-active --quiet "$unit" 2>/dev/null; then failed=1; fi
            done
            for i in "${!_INSTALL_PATHS[@]}"; do
                path="${_INSTALL_PATHS[$i]}"
                if [[ -e "$_INSTALL_BACKUP/$i" || -L "$_INSTALL_BACKUP/$i" ]]; then
                    mkdir -p -- "$(dirname "$path")" || {
                        failed=1
                        continue
                    }
                    rm -rf -- "$path" && cp -a -- "$_INSTALL_BACKUP/$i" "$path" || failed=1
                else
                    rm -rf -- "$path" || failed=1
                fi
            done
            systemctl daemon-reload >/dev/null 2>&1 || failed=1
            for i in "${!_INSTALL_UNITS[@]}"; do
                unit="${_INSTALL_UNITS[$i]}"
                case "${_INSTALL_ENABLED[$i]}" in
                    enabled) systemctl enable "$unit" >/dev/null 2>&1 || failed=1 ;;
                    enabled-runtime) systemctl enable --runtime "$unit" >/dev/null 2>&1 || failed=1 ;;
                    *)
                        state=$(systemctl is-enabled "$unit" 2>/dev/null || true)
                        [[ "$state" != enabled* ]] || systemctl disable "$unit" >/dev/null 2>&1 || failed=1
                        ;;
                esac
                if [[ "${_INSTALL_ACTIVE[$i]}" == 1 ]]; then
                    systemctl reset-failed "$unit" >/dev/null 2>&1 || true
                    systemctl start "$unit" >/dev/null 2>&1 && systemctl is-active --quiet "$unit" 2>/dev/null || failed=1
                    if [[ "$unit" == mita ]]; then mita start >/dev/null 2>&1 || failed=1; fi
                fi
            done
            if ((failed)); then
                err "Installer rollback incomplete. Private recovery files and path list: $_INSTALL_BACKUP"
            else
                warn "Previous managed files and service states restored after installer failure."
            fi
        fi
    fi
    for path in "${_INSTALL_CLEANUP_PATHS[@]}"; do rm -rf -- "$path"; done
    if ((! failed)) && [[ "${_INSTALL_KEEP_BACKUP:-0}" != 1 ]]; then rm -rf -- "$_INSTALL_BACKUP"; fi
    return "$rc"
}
