#!/bin/bash
# 2026//ddftwb
# Rebuild the shared sing-box config under the CLI/bot account lock.
# Preserve other inbounds and settings; validate before replacing live files.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for _backend in "$SCRIPT_DIR/../tools/singbox-users.py" /etc/autoscriptvpn/tools/singbox-users.py; do
    if [[ -f "$_backend" ]]; then
        exec python3 "$_backend" rebuild anytls "$@"
    fi
done
echo "ERROR: tools/singbox-users.py is missing. Update the CLI tools first." >&2
exit 1
