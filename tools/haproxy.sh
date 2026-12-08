#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# Shared transactional gateway/certificate entry point.
set -u
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
python3 "$SCRIPT_DIR/gateway.py" "$@"
_rc=$?
if [[ -t 0 && $# -eq 0 ]]; then
    if command -v pause >/dev/null 2>&1; then pause; else
        read -n 1 -s -r -p "Press any key to continue..."
        echo ""
    fi
    exec menu
fi
exit "$_rc"
