#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro - tools/backup.sh — backup & restore.
#
# v3 (AVP-068/069/070/071) — the backup/restore contract:
#   * Backup: staged to a private temp dir, sealed with a
#     MANIFEST.json (format version + per-file SHA-256 + sizes),
#     written to a temp archive name, VERIFIED (archive integrity +
#     member validation) and only then rotated into place. The
#     previous good archive is kept as .prev — a failed backup can
#     no longer destroy the only recovery point.
#   * Restore: preflight bounds (total/member/single-file size +
#     free disk) before anything is extracted; the archive is
#     extracted to a private stage, the manifest (when present) is
#     verified file-by-file, the staged Xray config is validated,
#     destination symlinks are rejected, the live state is
#     snapshotted first, and success is announced ONLY after the
#     services are verified active again. A failed Xray activation
#     rolls the snapshot back.
#   * Backups now also capture the authoritative state the old
#     backup omitted: .db protocol dirs, Mieru state, IPsec state,
#     ACME state and the system account files. System account files
#     (/etc/passwd, /etc/shadow, /etc/group) are backed up but only
#     restored on explicit confirmation — restoring them blindly
#     could lock the operator out of a rebuilt server.
#   * Format note: v3 archives add MANIFEST.json and the extra
#     state dirs under backup-autovpn-pro/. The v3 restore still
#     reads legacy (pre-v3) archives — they are validated by the
#     path rules and restored with a warning that no integrity
#     manifest was present. A v3 archive cannot be restored by a
#     pre-v3 CLI (its validator rejects the new members) — restore
#     a v3 backup with the v3 CLI. The panel restore uses its own
#     layout and is unaffected.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done

# pause is defined in lib.sh, which this tool does not source
# (AVP-048) — the old code printed "pause: command not found" at
# the end of every backup/restore. Local TTY-gated fallback: wait
# for a key on a terminal, do nothing on closed/non-TTY stdin.
pause() { if [[ -t 0 ]]; then read -n 1 -s -r -p "Press any key to continue..."; echo ""; fi; }

BACKUP_ARCHIVE="/root/backup-autovpn-pro.zip"
BACKUP_ARCHIVE_TAR="/root/backup-autovpn-pro.tar.gz"
BACKUP_PREV_ZIP="/root/backup-autovpn-pro.prev.zip"
BACKUP_PREV_TAR="/root/backup-autovpn-pro.prev.tar.gz"
# Legacy staging dir (pre-v3 backup/restore extracted here). The v3
# code stages in mktemp dirs; this is only removed at backup start
# so a stale tree never lingers.
BACKUP_STAGE_ROOT="/root/backup-autovpn-pro"
# AVP-069: expansion bounds for a restore (and for verifying a new
# backup). A legit backup is a few MB; 512 MB total / 10k members /
# 100 MB single file is far above that and still stops a zip bomb
# from filling the root filesystem.
MAX_UNCOMPRESSED=$((512 * 1024 * 1024))
MAX_MEMBERS=10000
MAX_SINGLE=$((100 * 1024 * 1024))
MIN_FREE_HEADROOM=$((100 * 1024 * 1024))

# --- backup layout: live source -> archive subdir (AVP-071) ---
# The six original dirs keep their v2 layout; the rest capture the
# authoritative state the old backup omitted.
_BACKUP_MAP=(
    "/etc/xray|xray"
    "/etc/vpn|vpn"
    "/etc/wireguard|wireguard"
    "/etc/zivpn|zivpn"
    "/etc/openvpn|openvpn"
    "/etc/nginx/conf.d|nginx-conf.d"
    "/etc/hysteria|hysteria"
    "/etc/sing-box|singbox"
    "/etc/juicity|juicity"
    "/etc/mieru|mieru"
    "/etc/mita|mita"
    "/var/lib/mita|mita-var"
    "/etc/ikev2|ikev2"
    "/root/.acme.sh|acme"
)
# --- restore layout: archive subdir -> live dir + copy mode ---
# MODE rf = cp -rf (the six original dirs, unchanged behaviour);
# MODE a  = cp -a  (new state dirs — keep perms on keys/certs).
# system/ is NOT in this map: it is restored only on confirmation.
_RESTORE_MAP=(
    "xray|/etc/xray|rf"
    "vpn|/etc/vpn|rf"
    "wireguard|/etc/wireguard|rf"
    "zivpn|/etc/zivpn|rf"
    "openvpn|/etc/openvpn|rf"
    "nginx-conf.d|/etc/nginx/conf.d|rf"
    "hysteria|/etc/hysteria|a"
    "singbox|/etc/sing-box|a"
    "juicity|/etc/juicity|a"
    "mieru|/etc/mieru|a"
    "mita|/etc/mita|a"
    "mita-var|/var/lib/mita|a"
    "ikev2|/etc/ikev2|a"
    "ipsec|/etc|a"
    "acme|/root/.acme.sh|a"
)
# Units a restore restarts (only when the unit exists) and verifies.
_RESTORE_UNITS="xray nginx wg-quick@wg0 openvpn-server@server zivpn sing-box hysteria-server juicity-server mita slowdns dns-router strongswan-starter autovpn-webui autovpn-telegram"

_installed_version() {
    cat /etc/autoscriptvpn/VERSION 2>/dev/null \
        || cat /root/AutoVPN-Pro/VERSION 2>/dev/null \
        || echo "unknown"
}

# _validate_backup PATH KIND — Zip Slip guard + expansion bounds +
# manifest verification (v2.52 + v3 AVP-068/069/099).
# KIND is "zip" or "tar". Exits 0 when the archive is safe to
# extract, 1 otherwise. A manifest (v3 archives) is verified
# file-by-file (SHA-256 + size); a legacy archive without one is
# accepted with a warning printed by the caller. Members must live
# under backup-autovpn-pro/<allowed>/, be regular files or
# directories only (no symlinks, FIFOs, devices), and stay within
# the size/member bounds. Free disk on /root must cover the
# uncompressed total plus headroom.
_validate_backup() {
    python3 - "$1" "$2" "$MAX_UNCOMPRESSED" "$MAX_MEMBERS" "$MAX_SINGLE" "$MIN_FREE_HEADROOM" <<'PYEOF'
import hashlib, json, shutil, sys, zipfile, tarfile
path, kind = sys.argv[1], sys.argv[2]
max_total, max_members, max_single, headroom = (int(x) for x in sys.argv[3:7])
allowed = ("backup-autovpn-pro/xray/", "backup-autovpn-pro/vpn/",
           "backup-autovpn-pro/wireguard/", "backup-autovpn-pro/zivpn/",
           "backup-autovpn-pro/openvpn/", "backup-autovpn-pro/nginx-conf.d/",
           "backup-autovpn-pro/hysteria/", "backup-autovpn-pro/singbox/",
           "backup-autovpn-pro/juicity/", "backup-autovpn-pro/mieru/",
           "backup-autovpn-pro/mita/", "backup-autovpn-pro/mita-var/",
           "backup-autovpn-pro/ikev2/", "backup-autovpn-pro/ipsec/",
           "backup-autovpn-pro/acme/", "backup-autovpn-pro/system/")
allowed_dirs = ("backup-autovpn-pro",) + tuple(p.rstrip("/") for p in allowed)
MANIFEST = "backup-autovpn-pro/MANIFEST.json"
def _bad(msg):
    print("Unsafe backup: %s" % msg, file=sys.stderr)
    sys.exit(1)
def _ok(name):
    if name.startswith("/") or ".." in name.split("/"):
        _bad("unsafe path %s" % name)
    # The integrity manifest is a top-level file of the backup
    # tree, not a member of one of the data dirs.
    if name == MANIFEST:
        return
    if name.rstrip("/") not in allowed_dirs and not name.startswith(allowed):
        _bad("member outside the backup layout: %s" % name)
def _check_manifest(names, by_name):
    # by_name: member name -> (size, read_fn). Returns the number
    # of manifest files, or False when the archive has no manifest
    # (legacy archive). Must run while the archive is still open —
    # the read functions close with it.
    if MANIFEST not in names:
        return False
    data = by_name[MANIFEST][1]()
    try:
        manifest = json.loads(data.decode("utf-8"))
    except Exception as exc:
        _bad("MANIFEST.json is not valid JSON: %s" % exc)
    if manifest.get("format") != 1:
        _bad("MANIFEST.json has an unsupported format: %r" % (manifest.get("format"),))
    for entry in manifest.get("files", []):
        p, want_sha, want_size = entry.get("path"), entry.get("sha256"), entry.get("size")
        if p not in by_name:
            _bad("MANIFEST lists %s which is missing from the archive" % p)
        size, read = by_name[p]
        if size != want_size:
            _bad("MANIFEST size mismatch for %s" % p)
        got = hashlib.sha256(read()).hexdigest()
        if got != want_sha:
            _bad("MANIFEST checksum mismatch for %s" % p)
    return len(manifest.get("files", []))
def _check_all(members, by_name):
    for name, _size, _isdir in members:
        _ok(name)
    if len(members) > max_members:
        _bad("too many members: %d (limit %d)" % (len(members), max_members))
    total = 0
    for name, size, is_dir in members:
        if not is_dir and size > max_single:
            _bad("member too large: %s (%d bytes, limit %d)" % (name, size, max_single))
        total += size
    if total > max_total:
        _bad("uncompressed total too large: %d bytes (limit %d)" % (total, max_total))
    free = shutil.disk_usage("/root").free
    if free < total + headroom:
        _bad("not enough free disk on /root: need %d bytes, have %d" % (total + headroom, free))
    nfiles = _check_manifest(set(by_name), by_name)
    if nfiles is not False:
        print("Backup validated: manifest OK (%d files, %d bytes uncompressed)."
              % (nfiles, total))
    else:
        print("Backup validated (legacy archive, no integrity manifest — contents checked by path rules only).")
try:
    if kind == "zip":
        with zipfile.ZipFile(path) as zf:
            members, by_name = [], {}
            for m in zf.infolist():
                ftype = (m.external_attr >> 16) & 0o170000
                if ftype == 0o120000:
                    _bad("symlink member %s" % m.filename)
                if ftype not in (0, 0o100000, 0o040000):
                    _bad("special member %s (type %o)" % (m.filename, ftype))
                members.append((m.filename, m.file_size, m.is_dir()))
                by_name[m.filename] = (m.file_size, lambda n=m.filename: zf.read(n))
            _check_all(members, by_name)
    else:
        with tarfile.open(path, "r:gz") as tf:
            members, by_name = [], {}
            for m in tf.getmembers():
                if m.issym() or m.islnk():
                    _bad("link member %s" % m.name)
                if not (m.isfile() or m.isdir()):
                    _bad("special member %s" % m.name)
                members.append((m.name, m.size, m.isdir()))
                by_name[m.name] = (m.size, lambda mm=m: tf.extractfile(mm).read())
            _check_all(members, by_name)
except SystemExit:
    raise
except Exception as exc:
    print("Cannot read the backup file: %s" % exc, file=sys.stderr)
    sys.exit(1)
PYEOF
}

# _write_manifest STAGE_DIR — write backup-autovpn-pro/MANIFEST.json
# (format version + per-file SHA-256 + sizes) into a staged tree.
# The manifest itself is written AFTER the walk, so it is not part
# of its own file list.
_write_manifest() {
    python3 - "$1" "$(_installed_version)" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(hostname)" <<'PYEOF'
import hashlib, json, os, sys
stage, version, created, hostname = sys.argv[1:5]
files = []
for root, dirs, names in os.walk(stage):
    dirs.sort()
    for n in sorted(names):
        p = os.path.join(root, n)
        rel = os.path.relpath(p, os.path.dirname(stage))
        h = hashlib.sha256()
        with open(p, "rb") as f:
            for chunk in iter(lambda: f.read(65536), b""):
                h.update(chunk)
        files.append({"path": rel, "sha256": h.hexdigest(),
                      "size": os.path.getsize(p)})
manifest = {"format": 1, "tool": "AutoVPN-Pro", "version": version,
            "created": created, "hostname": hostname, "files": files}
with open(os.path.join(stage, "MANIFEST.json"), "w") as f:
    json.dump(manifest, f, indent=2)
    f.write("\n")
PYEOF
}

# _validate_xray_config FILE -> 0 when the file is valid JSON and
# (when the xray binary exists) accepted by `xray -test`.
_validate_xray_config() {
    jq empty "$1" >/dev/null 2>&1 || return 1
    if command -v xray >/dev/null 2>&1; then
        xray -test -config "$1" >/dev/null 2>&1 || return 1
    fi
    return 0
}

# _snapshot_live SNAP_PATH -> 0 on success. Tars every live state
# dir a restore can overwrite (only those that exist), so a failed
# restore can be rolled back. The caller rotates older snapshots.
_snapshot_live() {
    local _snap="$1" _item
    local _items=()
    for _item in /etc/xray /etc/vpn /etc/wireguard /etc/zivpn /etc/openvpn \
                 /etc/nginx/conf.d /etc/hysteria /etc/sing-box /etc/juicity \
                 /etc/mieru /etc/mita /var/lib/mita /etc/ikev2 \
                 /etc/ipsec.conf /etc/ipsec.secrets /etc/ipsec.d \
                 /root/.acme.sh /etc/passwd /etc/shadow /etc/group; do
        [[ -e "$_item" ]] && _items+=("${_item#/}")
    done
    [[ ${#_items[@]} -gt 0 ]] || return 1
    tar -czf "$_snap" -C / "${_items[@]}" 2>/dev/null || return 1
    chmod 600 "$_snap" 2>/dev/null || return 1
    return 0
}

# _check_dest_symlinks TREE — abort if any live path a staged file
# would overwrite is a symlink (AVP-083: a planted symlink in the
# live tree would redirect the copy outside the target dir).
_check_dest_symlinks() {
    local _tree="$1" _entry _sub _rest _live _src _f _rel _dest
    for _entry in "${_RESTORE_MAP[@]}" "system|/etc|rf"; do
        _sub="${_entry%%|*}"; _rest="${_entry#*|}"; _live="${_rest%%|*}"
        _src="$_tree/$_sub"
        [[ -d "$_src" ]] || continue
        if [[ -L "$_live" ]]; then
            echo "ERROR: refusing to restore — live directory $_live is a symlink." >&2
            return 1
        fi
        while IFS= read -r -d '' _f; do
            _rel="${_f#$_src/}"
            _dest="$_live/$_rel"
            if [[ -L "$_dest" ]]; then
                echo "ERROR: refusing to restore — destination $_dest is a symlink." >&2
                return 1
            fi
        done < <(find "$_src" -print0 2>/dev/null)
    done
    return 0
}

# _copy_stage_dir TREE SUB LIVE MODE — copy one staged dir into its
# live location (MODE rf = cp -rf, a = cp -a). Returns 1 when the
# staged dir is missing (new dirs are optional) or the copy fails.
_copy_stage_dir() {
    local _tree="$1" _sub="$2" _live="$3" _mode="$4" _src="$_tree/$_sub"
    [[ -d "$_src" ]] || return 1
    mkdir -p "$_live" 2>/dev/null || return 1
    if [[ "$_mode" == "a" ]]; then
        cp -a "$_src/." "$_live/" 2>/dev/null || return 1
    else
        cp -rf "$_src/." "$_live/" 2>/dev/null || return 1
    fi
    return 0
}

# _restart_units — restart every restore unit that exists, then
# report one ACTIVE/FAILED line per unit. Returns 0 only when every
# restarted unit is active. Xray is checked by the caller (it is
# the rollback trigger); this helper reports the rest.
_restart_units() {
    local _failed="" _u
    for _u in $_RESTORE_UNITS; do
        systemctl cat "$_u" >/dev/null 2>&1 || continue
        systemctl restart "$_u" 2>/dev/null || true
    done
    for _u in $_RESTORE_UNITS; do
        systemctl cat "$_u" >/dev/null 2>&1 || continue
        if systemctl is-active --quiet "$_u" 2>/dev/null; then
            echo "  $_u: ACTIVE"
        else
            echo "  $_u: FAILED"
            _failed="$_failed $_u"
        fi
    done
    [[ -z "$_failed" ]]
}

clear
theme_banner "BACKUP & RESTORE"
theme_item "1" "Backup Data"
theme_item "2" "Restore Data"
theme_item "x" "Back to menu"
theme_footer
read -rp "Select option: " opt

case $opt in
1)
  echo ""
  echo "Creating backup..."
  # The legacy staging dir is regenerated every run; clear it so a
  # stale tree never lingers (the recovery point is the archive).
  rm -rf "$BACKUP_STAGE_ROOT"
  _stage_root=$(mktemp -d /root/.backup-stage.XXXXXX) || { theme_err "Could not create a staging directory."; exit 1; }
  chmod 700 "$_stage_root"
  _tree="$_stage_root/backup-autovpn-pro"
  mkdir -p "$_tree"
  for _entry in "${_BACKUP_MAP[@]}"; do
      _src="${_entry%%|*}"; _dst="${_entry#*|}"
      [[ -e "$_src" ]] || continue
      mkdir -p "$_tree/$_dst"
      cp -a "$_src/." "$_tree/$_dst/" 2>/dev/null || echo "WARNING: could not back up $_src (skipped)." >&2
  done
  # IPsec state: two files + one dir, staged together (AVP-071).
  if [[ -e /etc/ipsec.conf || -e /etc/ipsec.secrets || -d /etc/ipsec.d ]]; then
      mkdir -p "$_tree/ipsec"
      [[ -e /etc/ipsec.conf ]] && cp -a /etc/ipsec.conf "$_tree/ipsec/" 2>/dev/null || true
      [[ -e /etc/ipsec.secrets ]] && cp -a /etc/ipsec.secrets "$_tree/ipsec/" 2>/dev/null || true
      [[ -d /etc/ipsec.d ]] && cp -a /etc/ipsec.d/. "$_tree/ipsec/ipsec.d/" 2>/dev/null || true
  fi
  # System account files (AVP-071). They are backed up so a rebuild
  # can recover the managed SSH password hashes; the restore only
  # applies them on explicit confirmation.
  mkdir -p "$_tree/system"
  for _sf in /etc/passwd /etc/shadow /etc/group; do
      [[ -e "$_sf" ]] && cp -a "$_sf" "$_tree/system/" 2>/dev/null || true
  done
  _write_manifest "$_tree" || { theme_err "Could not write the backup manifest."; rm -rf "$_stage_root"; exit 1; }
  cd "$_stage_root" || exit 1
  _new_archive=""; _kind=""
  if command -v zip >/dev/null 2>&1 && zip -r -q "/root/backup-autovpn-pro.new.zip" backup-autovpn-pro; then
      _new_archive="/root/backup-autovpn-pro.new.zip"; _kind="zip"
  elif tar -czf "/root/backup-autovpn-pro.new.tar.gz" backup-autovpn-pro; then
      _new_archive="/root/backup-autovpn-pro.new.tar.gz"; _kind="tar"
  else
      theme_err "Could not create the backup archive."
      rm -rf "$_stage_root"; exit 1
  fi
  # Verify the new archive BEFORE it replaces anything: archive
  # integrity first, then the full member/manifest validation.
  _verify_ok=1
  if [[ "$_kind" == "zip" ]]; then
      unzip -t "$_new_archive" >/dev/null 2>&1 || _verify_ok=0
  else
      gzip -t "$_new_archive" 2>/dev/null && tar -tzf "$_new_archive" >/dev/null 2>&1 || _verify_ok=0
  fi
  if [[ "$_verify_ok" == "1" ]]; then
      _validate_backup "$_new_archive" "$_kind" || _verify_ok=0
  fi
  rm -rf "$_stage_root"
  if [[ "$_verify_ok" != "1" ]]; then
      theme_err "The new backup FAILED verification — the previous backup was NOT touched."
      rm -f "$_new_archive"; exit 1
  fi
  # Rotate: the previous good archive becomes .prev (one recovery
  # point is always kept); only then does the new archive take the
  # main name. A failed backup can no longer destroy the only copy.
  if [[ "$_kind" == "zip" ]]; then
      [[ -f "$BACKUP_ARCHIVE" ]] && mv -f "$BACKUP_ARCHIVE" "$BACKUP_PREV_ZIP"
      mv -f "$_new_archive" "$BACKUP_ARCHIVE"
      chmod 600 "$BACKUP_ARCHIVE" 2>/dev/null || true
      _final="$BACKUP_ARCHIVE"
  else
      [[ -f "$BACKUP_ARCHIVE_TAR" ]] && mv -f "$BACKUP_ARCHIVE_TAR" "$BACKUP_PREV_TAR"
      mv -f "$_new_archive" "$BACKUP_ARCHIVE_TAR"
      chmod 600 "$BACKUP_ARCHIVE_TAR" 2>/dev/null || true
      _final="$BACKUP_ARCHIVE_TAR"
  fi
  echo ""
  theme_ok "Backup completed!"
  ls -lh "$_final" 2>/dev/null
  [[ -f "$BACKUP_PREV_ZIP" ]] && echo "Previous backup kept at: $BACKUP_PREV_ZIP"
  [[ -f "$BACKUP_PREV_TAR" ]] && echo "Previous backup kept at: $BACKUP_PREV_TAR"
  echo "Keep this file to restore later."
  echo "v3 format: includes an integrity manifest (MANIFEST.json) and extra state (.db dirs, Mieru, IPsec, ACME, system accounts) — restore it with the v3 CLI."
  ;;
2)
  read -rp "Enter the path of the backup file (.zip or .tar.gz): " path
  if [[ -f "$path" ]]; then
    echo ""
    echo "Restoring data..."
    case "$path" in
      *.zip) _bk_kind=zip ;;
      *.tar.gz) _bk_kind=tar ;;
      *) echo "Unknown backup format."; exit 1 ;;
    esac
    # Validate BEFORE extracting — a crafted or corrupt archive
    # must never reach the filesystem (bounds + members + manifest
    # + free disk, see _validate_backup).
    if ! _validate_backup "$path" "$_bk_kind"; then
        echo "Restore aborted: the backup file failed validation."; exit 1
    fi
    # Extract to a private stage (mktemp, 0700), never a fixed path
    # another local user could pre-place or swap.
    _stage=$(mktemp -d /root/.autovpn-restore.XXXXXX) || { theme_err "Could not create a restore stage."; exit 1; }
    chmod 700 "$_stage"
    case "$path" in
      *.zip) unzip -o "$path" -d "$_stage" >/dev/null 2>&1 || { theme_err "Could not extract the backup archive."; rm -rf "$_stage"; exit 1; } ;;
      *.tar.gz) tar -xzf "$path" -C "$_stage" >/dev/null 2>&1 || { theme_err "Could not extract the backup archive."; rm -rf "$_stage"; exit 1; } ;;
      *) echo "Unknown backup format."; rm -rf "$_stage"; exit 1 ;;
    esac
    _tree="$_stage/backup-autovpn-pro"
    # v2.52: verify the extracted backup before copying anything —
    # a wrong or empty archive used to "restore" nothing and still
    # print "Restore completed!".
    if [[ ! -d "$_tree" ]]; then
        theme_err "Backup folder 'backup-autovpn-pro' not found in the archive — not an AutoVPN-Pro backup."
        rm -rf "$_stage"; exit 1
    fi
    for _d in xray vpn; do
        if [[ ! -d "$_tree/$_d" ]]; then
            theme_err "Backup is incomplete: missing '$_d' — restore aborted, nothing changed."
            rm -rf "$_stage"; exit 1
        fi
    done
    if [[ ! -f "$_tree/MANIFEST.json" ]]; then
        echo "NOTE: legacy backup (no integrity manifest) — contents were checked by path rules only."
    fi
    # Validate the staged Xray config before it touches the live
    # one — a corrupt config must fail here, not after the copy.
    if [[ -f "$_tree/xray/config.json" ]]; then
        if ! _validate_xray_config "$_tree/xray/config.json"; then
            theme_err "The backup's Xray config is invalid — restore aborted, nothing changed."
            rm -rf "$_stage"; exit 1
        fi
    fi
    # Reject planted symlinks in the live destinations (AVP-083).
    if ! _check_dest_symlinks "$_tree"; then
        rm -rf "$_stage"; exit 1
    fi
    # System account files are opt-in: restoring them blindly could
    # replace the current root password with a stale one.
    _restore_system=0
    if [[ -d "$_tree/system" ]]; then
        echo ""
        echo "This backup contains system account files (/etc/passwd, /etc/shadow, /etc/group)."
        echo "Restore them ONLY if you are recovering the same server and want the old SSH passwords back."
        read -rp "Restore system account files? [y/N]: " _ans
        case "$_ans" in y|Y) _restore_system=1 ;; *) _restore_system=0 ;; esac
    fi
    # Snapshot the live state FIRST — a failed restore rolls back
    # to this. Keep only the newest snapshot.
    rm -f /root/backup-autovpn-pro.pre-restore-*.tar.gz
    _snap="/root/backup-autovpn-pro.pre-restore-$(date +%Y%m%d-%H%M%S).tar.gz"
    if ! _snapshot_live "$_snap"; then
        theme_err "Could not snapshot the current state — restore aborted, nothing changed."
        rm -rf "$_stage"; exit 1
    fi
    echo "Snapshot of the current state saved to: $_snap"
    # Commit: copy every staged dir into place. A dir that is
    # absent from the archive is skipped — an old backup legitimately
    # lacks dirs whose source did not exist at backup time. Only a
    # real copy failure aborts to the rollback below.
    _copy_failed=""
    for _entry in "${_RESTORE_MAP[@]}"; do
        _sub="${_entry%%|*}"; _rest="${_entry#*|}"; _live="${_rest%%|*}"; _mode="${_rest##*|}"
        [[ -d "$_tree/$_sub" ]] || continue
        if ! _copy_stage_dir "$_tree" "$_sub" "$_live" "$_mode"; then
            _copy_failed="$_copy_failed $_sub"
        fi
    done
    if [[ "$_restore_system" == "1" && -d "$_tree/system" ]]; then
        _copy_stage_dir "$_tree" "system" "/etc" "a" || _copy_failed="$_copy_failed system"
    fi
    if [[ -n "$_copy_failed" ]]; then
        theme_err "Failed to copy:${_copy_failed} — rolling back from the snapshot."
        tar -xzf "$_snap" -C / 2>/dev/null || true
        _restart_units >/dev/null 2>&1 || true
        rm -rf "$_stage"; exit 1
    fi
    # Restored secrets must be root-only (a copy can leave them
    # world-readable when the archive stored loose perms).
    chmod 600 /etc/xray/config.json 2>/dev/null || true
    chmod 600 /etc/vpn/dnstt.key /etc/vpn/reality.conf /etc/vpn/webui.conf /etc/vpn/telegram.conf 2>/dev/null || true
    chmod 600 /etc/vpn/users/*.json 2>/dev/null || true
    # Restart every service whose files a restore touches, and
    # verify they actually came back — success is announced only
    # after verification (AVP-068).
    echo ""
    echo "Restarting services..."
    _units_ok=1
    _restart_units || _units_ok=0
    _xray_ok=1
    if ! _validate_xray_config /etc/xray/config.json; then
        _xray_ok=0
    fi
    if ! systemctl is-active --quiet xray 2>/dev/null; then
        _xray_ok=0
    fi
    if [[ "$_xray_ok" != "1" ]]; then
        echo ""
        theme_err "Xray did not come back healthy after the restore — rolling back from the snapshot."
        tar -xzf "$_snap" -C / 2>/dev/null || true
        _restart_units >/dev/null 2>&1 || true
        if systemctl is-active --quiet xray 2>/dev/null && _validate_xray_config /etc/xray/config.json; then
            echo "Rollback complete: the previous state was restored and Xray is running again."
        else
            theme_err "Rollback FAILED — the snapshot is at $_snap. Restore it manually: tar -xzf $_snap -C / ; systemctl restart xray nginx"
        fi
        rm -rf "$_stage"; exit 1
    fi
    rm -rf "$_stage"
    echo ""
    if [[ "$_units_ok" == "1" ]]; then
        theme_ok "Restore completed! Xray config validated and all services verified active."
    else
        theme_ok "Restore completed, but some services failed to start (see FAILED lines above) — Xray is healthy. Check the failed services manually."
    fi
  else
    theme_err "Backup file not found!"
  fi
  ;;
x) exec menu ;;
*) echo "Invalid option!"; sleep 1; exec bash "$0" ;;
esac
echo ""
pause
exec menu
