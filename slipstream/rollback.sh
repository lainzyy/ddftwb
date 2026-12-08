#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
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
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done

echo "Rolling back Slipstream — old SlowDNS + DNS Boost only..."

systemctl stop slipstream 2>/dev/null || true
systemctl disable slipstream 2>/dev/null || true

# Strip the Slipstream flags one at a time: the old single sed
# assumed the exact "--slip-domain X --slip-backend Y" order and
# silently no-opped when the line differed.
if grep -q -- "--slip-domain" /etc/systemd/system/dns-router.service 2>/dev/null; then
    sed -i -E -e 's| --slip-domain [^ ]+||g' -e 's| --slip-backend [^ ]+||g' \
        /etc/systemd/system/dns-router.service
    chmod 644 /etc/systemd/system/dns-router.service
    if grep -q -E -- "--slip-domain|--slip-backend" /etc/systemd/system/dns-router.service 2>/dev/null; then
        echo "WARNING: could not remove the Slipstream branch from the DNS router — check /etc/systemd/system/dns-router.service."
    else
        echo "Slipstream branch removed from the DNS router."
    fi
fi

systemctl daemon-reload 2>/dev/null || true
systemctl restart dns-router 2>/dev/null || true

echo ""
# Verify the actual end state: the router must be active AND its
# unit must no longer carry the Slipstream branch.
if systemctl is-active --quiet dns-router 2>/dev/null &&
    ! grep -q -- "--slip-domain" /etc/systemd/system/dns-router.service 2>/dev/null; then
    echo "Rollback done: dns-router is ACTIVE (old + new branches only)."
else
    echo "WARNING: dns-router is not active, or its unit still contains --slip-domain — check 'systemctl status dns-router'."
fi
echo "Slipstream is off. Re-install any time with: bash /etc/autoscriptvpn/install/slipstream.sh"
