#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - slipstream/rollback.sh
#  One-command rollback: Slipstream off, its branch removed
#  from the DNS router. The old SlowDNS tunnel and DNS Boost
#  keep working exactly as before.
#
#  Stops + disables slipstream, strips --slip-domain and
#  --slip-backend from the dns-router.service ExecStart,
#  restarts the router. The cert, key, reset-seed and
#  slipstream.conf are kept, so re-installing Slipstream later
#  is a single installer run (install/slipstream.sh is
#  idempotent).
#
#  Run: bash /etc/autoscriptvpn/slipstream/rollback.sh
# ==========================================================
set -u
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && { source "$_t"; break; }
done

echo "Rolling back Slipstream — old SlowDNS + DNS Boost only..."

systemctl stop slipstream 2>/dev/null || true
systemctl disable slipstream 2>/dev/null || true

if grep -q -- "--slip-domain" /etc/systemd/system/dns-router.service 2>/dev/null; then
    sed -i -E 's| --slip-domain [^ ]+ --slip-backend [^ ]+||' \
        /etc/systemd/system/dns-router.service
    chmod 644 /etc/systemd/system/dns-router.service
    echo "Slipstream branch removed from the DNS router."
fi

systemctl daemon-reload 2>/dev/null || true
systemctl restart dns-router 2>/dev/null || true

echo ""
if systemctl is-active --quiet dns-router 2>/dev/null; then
    echo "Rollback done: dns-router is ACTIVE (old + new branches only)."
else
    echo "WARNING: dns-router is not active — check 'systemctl status dns-router'."
fi
echo "Slipstream is off. Re-install any time with: bash /etc/autoscriptvpn/install/slipstream.sh"
