#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - dnsboost/rollback.sh
#  One-command rollback: DNS Boost off, old SlowDNS tunnel back
#  on UDP 5300 exactly as it was before v2.34.
#
#  Stops + disables dns-router and slowdns2, puts the old
#  dnstt-server back on :5300 in slowdns.service, restarts it.
#  The iptables REDIRECT (UDP 53 -> 5300) is left in place — it
#  never changed. The v2dns keypair, dnsboost.conf and the Xray
#  SOCKS inbound are kept, so re-installing DNS Boost later is a
#  single installer run (install/dnsboost.sh is idempotent).
#
#  Run: bash /etc/autoscriptvpn/dnsboost/rollback.sh
# ==========================================================
set -u
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done

echo "Rolling back DNS Boost — old SlowDNS tunnel only..."

systemctl stop dns-router slowdns2 2>/dev/null || true
systemctl disable dns-router slowdns2 2>/dev/null || true

# Move the old tunnel back to :5300. The match is on the -udp
# port only, not the whole ExecStart line: an exact-match sed
# silently no-opped when the line carried extra flags.
if grep -q -- "-udp " /etc/systemd/system/slowdns.service 2>/dev/null; then
    sed -i -E 's|(-udp[[:space:]]+[^[:space:]]*:)5302|\15300|' \
        /etc/systemd/system/slowdns.service
    chmod 644 /etc/systemd/system/slowdns.service
    if grep -q -- ":5302" /etc/systemd/system/slowdns.service 2>/dev/null; then
        echo "WARNING: could not move the old SlowDNS tunnel back to :5300 — check /etc/systemd/system/slowdns.service."
    else
        echo "Old SlowDNS tunnel moved back to :5300."
    fi
fi

# The REDIRECT must still be there (it was never removed), but
# re-assert it so a half-done uninstall cannot leave port 53 dead.
iptables -t nat -C PREROUTING -p udp --dport 53 -j REDIRECT --to-ports 5300 2>/dev/null ||
    iptables -t nat -I PREROUTING 1 -p udp --dport 53 -j REDIRECT --to-ports 5300 2>/dev/null || true
netfilter-persistent save >/dev/null 2>&1 || true

systemctl daemon-reload 2>/dev/null || true
systemctl restart slowdns 2>/dev/null || true

echo ""
# Verify the actual end state, not just the unit: slowdns must be
# listening on UDP 5300, or the old path is not restored.
if systemctl is-active --quiet slowdns 2>/dev/null &&
    ss -uln 2>/dev/null | grep -q ':5300 '; then
    echo "Rollback done: slowdns is ACTIVE on UDP 5300 (old path restored)."
else
    echo "WARNING: slowdns is not active on UDP 5300 — check 'systemctl status slowdns' and 'ss -uln'."
fi
echo "DNS Boost is off. Re-install any time with: bash /etc/autoscriptvpn/install/dnsboost.sh"
