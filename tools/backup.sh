#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - tools/backup.sh — backup & restore.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done

# _validate_backup PATH KIND — Zip Slip guard for restore (v2.52).
# A crafted backup could otherwise write anywhere as root
# (absolute paths, ".." members, symlinks) and the cp steps below
# would follow planted symlinks. Members must live under
# backup-autovpn-pro/{xray,vpn,wireguard,zivpn,openvpn,
# nginx-conf.d}/ — the layout backup option 1 creates. Same
# allowlist + no-symlink + ".." rules as the panel restore
# (webui/app.py), adapted to this backup's layout.
_validate_backup() {
    python3 - "$1" "$2" <<'PYEOF'
import sys, zipfile, tarfile
path, kind = sys.argv[1], sys.argv[2]
allowed = ("backup-autovpn-pro/xray/", "backup-autovpn-pro/vpn/",
           "backup-autovpn-pro/wireguard/", "backup-autovpn-pro/zivpn/",
           "backup-autovpn-pro/openvpn/", "backup-autovpn-pro/nginx-conf.d/")
# Directory entries themselves must pass too — tar stores them
# without a trailing slash (backup-autovpn-pro/vpn), zip with one —
# so compare slash-stripped against the allowed directories
# (including the backup root itself).
allowed_dirs = ("backup-autovpn-pro",) + tuple(p.rstrip("/") for p in allowed)
def _bad(name):
    print("Unsafe backup member: %s" % name, file=sys.stderr)
    sys.exit(1)
def _ok(name):
    if name.startswith("/") or ".." in name.split("/"):
        _bad(name)
    if name.rstrip("/") not in allowed_dirs and not name.startswith(allowed):
        _bad(name)
try:
    if kind == "zip":
        with zipfile.ZipFile(path) as zf:
            for m in zf.infolist():
                _ok(m.filename)
                if (m.external_attr >> 16) & 0o170000 == 0o120000:
                    _bad(m.filename)
    else:
        with tarfile.open(path, "r:gz") as tf:
            for m in tf.getmembers():
                _ok(m.name)
                if m.issym() or m.islnk():
                    _bad(m.name)
except SystemExit:
    raise
except Exception as exc:
    print("Cannot read the backup file: %s" % exc, file=sys.stderr)
    sys.exit(1)
PYEOF
}

clear
theme_banner "BACKUP & RESTORE"
theme_item "1" "Backup Data"
theme_item "2" "Restore Data"
theme_item "x" "Back to menu"
theme_footer
read -rp "Select option: " opt

backup_folder="/root/backup-autovpn-pro"
mkdir -p "$backup_folder"

case $opt in
    1)
        echo ""
        echo "Creating backup..."
        rm -rf "$backup_folder"
        mkdir -p "$backup_folder"
        cp -r /etc/xray "$backup_folder/" 2>/dev/null || true
        cp -r /etc/vpn "$backup_folder/" 2>/dev/null || true
        cp -r /etc/wireguard "$backup_folder/" 2>/dev/null || true
        cp -r /etc/zivpn "$backup_folder/" 2>/dev/null || true
        cp -r /etc/openvpn "$backup_folder/" 2>/dev/null || true
        cp -r /etc/nginx/conf.d "$backup_folder/nginx-conf.d" 2>/dev/null || true
        cd /root || exit 1
        rm -f backup-autovpn-pro.zip
        zip -r backup-autovpn-pro.zip backup-autovpn-pro >/dev/null 2>&1 ||
            tar -czf backup-autovpn-pro.tar.gz backup-autovpn-pro
        echo ""
        theme_ok "Backup completed!"
        ls -lh /root/backup-autovpn-pro.* 2>/dev/null
        echo "Keep this file to restore later."
        ;;
    2)
        read -rp "Enter the path of the backup file (.zip or .tar.gz): " path
        if [[ -f "$path" ]]; then
            echo ""
            echo "Restoring data..."
            case "$path" in
                *.zip) _bk_kind=zip ;;
                *.tar.gz) _bk_kind=tar ;;
                *)
                    echo "Unknown backup format."
                    exit 1
                    ;;
            esac
            # Validate BEFORE extracting — a crafted archive must never
            # reach the filesystem (see _validate_backup above).
            _validate_backup "$path" "$_bk_kind" ||
                {
                    echo "Restore aborted: the backup file failed validation."
                    exit 1
                }
            # Drop any stale extracted tree first: a previous restore could
            # have left a planted symlink behind for the cp steps to follow.
            rm -rf /root/backup-autovpn-pro
            case "$path" in
                *.zip) unzip -o "$path" -d /root >/dev/null 2>&1 || {
                    theme_err "Could not extract the backup archive."
                    exit 1
                } ;;
                *.tar.gz) tar -xzf "$path" -C /root >/dev/null 2>&1 || {
                    theme_err "Could not extract the backup archive."
                    exit 1
                } ;;
                *)
                    echo "Unknown backup format."
                    exit 1
                    ;;
            esac
            # v2.52: verify the extracted backup before copying anything —
            # a wrong or empty archive used to "restore" nothing and still
            # print "Restore completed!".
            if [[ ! -d /root/backup-autovpn-pro ]]; then
                theme_err "Backup folder 'backup-autovpn-pro' not found in the archive — not an AutoVPN-Pro backup."
                exit 1
            fi
            for _d in xray vpn; do
                if [[ ! -d "/root/backup-autovpn-pro/$_d" ]]; then
                    theme_err "Backup is incomplete: missing '$_d' — restore aborted, nothing changed."
                    exit 1
                fi
            done
            cp -rf /root/backup-autovpn-pro/xray/* /etc/xray/ 2>/dev/null || true
            cp -rf /root/backup-autovpn-pro/vpn/* /etc/vpn/ 2>/dev/null || true
            cp -rf /root/backup-autovpn-pro/wireguard/* /etc/wireguard/ 2>/dev/null || true
            cp -rf /root/backup-autovpn-pro/zivpn/* /etc/zivpn/ 2>/dev/null || true
            cp -rf /root/backup-autovpn-pro/openvpn/* /etc/openvpn/ 2>/dev/null || true
            cp -rf /root/backup-autovpn-pro/nginx-conf.d/* /etc/nginx/conf.d/ 2>/dev/null || true
            # v2.52: restart every service whose files a restore touches, not
            # just Xray — restored WireGuard/OpenVPN/panel configs do not take
            # effect until those services restart.
            systemctl restart xray nginx 2>/dev/null || true
            systemctl restart wg-quick@wg0 2>/dev/null || true
            systemctl restart openvpn-server@server 2>/dev/null || true
            systemctl restart autovpn-webui autovpn-telegram 2>/dev/null || true
            echo ""
            theme_ok "Restore completed!"
        else
            theme_err "Backup file not found!"
        fi
        ;;
    x) exec menu ;;
    *)
        echo "Invalid option!"
        sleep 1
        exec bash "$0"
        ;;
esac
echo ""
pause
exec menu
