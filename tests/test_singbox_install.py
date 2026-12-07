# 2026//ddftwb
"""Run the actual installers against remapped files and fake service commands."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SERVICE = r'''#!/usr/bin/env python3
# 2026//ddftwb
import json, os, sys
from pathlib import Path
path = Path(os.environ["INSTALL_STATE"])
state = json.loads(path.read_text())
action = sys.argv[1]
if action in ("is-active", "is-enabled"):
    sys.exit(0 if state["active" if action == "is-active" else "enabled"] else 1)
if action in ("start", "restart"): state["active"] = True
elif action == "stop": state["active"] = False
elif action == "enable": state["enabled"] = True
elif action == "disable": state["enabled"] = False
path.write_text(json.dumps(state))
'''


class SingboxInstallerTests(unittest.TestCase):
    def exercise(self, protocol, existed=True, active=True, fail=True, failure=None, enabled=None):
        with tempfile.TemporaryDirectory(prefix="singbox-install-") as directory:
            work = Path(directory)
            system = work / "system"
            project = work / "project"
            def scoped(text):
                return re.sub(r"/(?:etc|usr/local|root|tmp)(?=/|[\s\"'])", lambda m: str(system) + m[0], text)
            for name in ("etc/xray", "etc/vpn", "etc/sing-box", "etc/systemd/system", "usr/local/bin", "tmp", "root"):
                (system / name).mkdir(parents=True, exist_ok=True)
            for name in ("install", "tools", "anytls", "tuic"):
                (project / name).mkdir(parents=True, exist_ok=True)
            script = (ROOT / ("install/" + protocol + ".sh")).read_text().replace('[[ $EUID -eq 0 ]]', 'true')
            (project / "install" / (protocol + ".sh")).write_text(scoped(script))
            common = scoped((ROOT / "install/common.sh").read_text())
            common += r'''
run_with_progress() { return 0; }
detect_arch() { echo amd64; }
normalize_domain() { printf '%s' "$1"; }
download() { cp "$INSTALL_ARCHIVE" "$2"; }
verify_sha256() { return 0; }
enable_service() {
    systemctl enable "$1" && systemctl restart "$1" || return 1
    [[ "$INSTALL_FAIL" != "start" ]]
}
verify_listener() { return 0; }
'''
            (project / "install/common.sh").write_text(common)
            (project / "install/transaction.sh").write_text((ROOT / "install/transaction.sh").read_text())
            (project / "install/deploy.sh").write_text((ROOT / "install/deploy.sh").read_text())
            config = system / "etc/sing-box/config.json"
            binary = system / "usr/local/bin/sing-box"
            unit = system / "etc/systemd/system/sing-box.service"
            settings = system / "etc/vpn/anytls.conf"
            marker = system / "etc/vpn/tuic-installed"
            old = "#!/usr/bin/env bash\n# 2026//ddftwb\necho old-binary\n"
            if existed:
                binary.write_text(old)
                binary.chmod(0o755)
                config.write_text('{"old":true}\n')
                config.chmod(0o600)
                unit.write_text("# 2026//ddftwb\n# previous unit\n")
            settings.write_text("ANYTLS_DOMAIN=anytls.gate.invalid\n")
            settings.chmod(0o600)
            (system / "etc/xray/domain").write_text("gate.invalid\n")
            (system / "etc/xray/cert.crt").write_text("fixture certificate\n")
            (system / "etc/xray/private.key").write_text("fixture key\n")
            for name in ("users.db", "tuic-users.db"):
                (system / "etc/sing-box" / name).write_text("# preserved fixture account\n")
            for name in ("anytls", "tuic"):
                (project / name / "rebuild-config.sh").write_text(
                    '#!/usr/bin/env bash\n# 2026//ddftwb\necho \'{"new":true}\' > "' + str(config) + '"\n')
            (project / "tools/haproxy.sh").write_text('#!/usr/bin/env bash\n# 2026//ddftwb\n[[ "$INSTALL_FAIL" != "gate" ]]\n')
            bindir = work / "bin"
            bindir.mkdir()
            for name, content in {
                "systemctl": SERVICE,
                "cat": "#!/usr/bin/env bash\n# 2026//ddftwb\nif [[ $# == 0 && \"$INSTALL_FAIL\" == unit ]]; then exit 1; fi\nexec \"$INSTALL_REAL_CAT\" \"$@\"\n",
                "openssl": "#!/usr/bin/env bash\n# 2026//ddftwb\nexit 0\n",
                "haproxy": "#!/usr/bin/env bash\n# 2026//ddftwb\nexit 0\n",
                "ss": "#!/usr/bin/env bash\n# 2026//ddftwb\necho 'UNCONN 0 0 0.0.0.0:9443 0.0.0.0:*'\n",
                "iptables": "#!/usr/bin/env bash\n# 2026//ddftwb\nexit 0\n",
                "netfilter-persistent": "#!/usr/bin/env bash\n# 2026//ddftwb\nexit 0\n",
                "sysctl": "#!/usr/bin/env bash\n# 2026//ddftwb\nexit 0\n",
            }.items():
                tool = bindir / name
                tool.write_text(content)
                tool.chmod(0o755)
            archive = work / "singbox.tar.gz"
            new = work / "new-binary"
            new.write_text("#!/usr/bin/env bash\n# 2026//ddftwb\necho new-binary\n")
            new.chmod(0o755)
            with tarfile.open(archive, "w:gz") as package:
                package.add(new, arcname="sing-box-1.14.7-linux-amd64/sing-box")
            state = work / "state.json"
            initial = dict(active=active if existed else False, enabled=existed if enabled is None else enabled)
            state.write_text(json.dumps(initial))
            paths = (binary, config, unit, settings, marker)
            before = {p: (p.read_bytes(), p.stat().st_mode & 0o777) if p.exists() else None for p in paths}
            accounts = {p: p.read_bytes() for p in (system / "etc/sing-box").glob("*.db")}
            env = dict(os.environ, PATH=str(bindir) + os.pathsep + str(binary.parent) + os.pathsep + os.environ["PATH"],
                       AUTOVPN_INSTALL_LOCK_FILE=str(work / "install.lock"),
                       INSTALL_STATE=str(state), INSTALL_ARCHIVE=str(archive), INSTALL_REAL_CAT=shutil.which("cat"),
                       INSTALL_FAIL=(failure or ("gate" if protocol == "anytls" else "start")) if fail else "")
            result = subprocess.run(["bash", str(project / "install" / (protocol + ".sh"))],
                                    cwd=project, env=env, capture_output=True, text=True, timeout=15)
            if fail:
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                after = {p: (p.read_bytes(), p.stat().st_mode & 0o777) if p.exists() else None for p in paths}
                self.assertEqual(after, before, result.stderr)
                self.assertEqual(json.loads(state.read_text()), initial, result.stderr)
            else:
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(config.read_text(), '{"new":true}\n')
                self.assertEqual(json.loads(state.read_text()), dict(active=True, enabled=True))
            self.assertEqual({p: p.read_bytes() for p in accounts}, accounts)

    def test_failed_anytls_reinstall_restores_files_and_service(self):
        for active in (True, False):
            with self.subTest(active=active): self.exercise("anytls", active=active)

    def test_failed_tuic_reinstall_restores_config_and_marker(self):
        for active in (True, False):
            with self.subTest(active=active): self.exercise("tuic", active=active)

    def test_failed_first_install_restores_absence(self):
        for protocol in ("anytls", "tuic"):
            with self.subTest(protocol=protocol): self.exercise(protocol, existed=False)

    def test_failed_unit_write_restores_previous_state(self):
        for protocol in ("anytls", "tuic"):
            with self.subTest(protocol=protocol):
                self.exercise(protocol, existed=False, failure="unit")

    def test_reinstall_failure_keeps_disabled_service_disabled(self):
        for protocol in ("anytls", "tuic"):
            with self.subTest(protocol=protocol):
                self.exercise(protocol, active=False, enabled=False)

    def test_successful_install_keeps_new_configuration(self):
        for protocol in ("anytls", "tuic"):
            with self.subTest(protocol=protocol): self.exercise(protocol, existed=False, fail=False)


if __name__ == "__main__":
    unittest.main()
