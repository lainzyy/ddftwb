#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  AutoVPN-Pro - install/limits.sh
#  Installs the account-limit enforcement system:
#   - /etc/cron.d/autovpn-expire : daily, removes expired users
#   - /etc/cron.d/autovpn-limits : every 10 minutes, enforces
#     data limits and connection limits
#   - /etc/cron.d/autovpn-usage  : every 5 minutes, collects
#     per-user traffic (Xray stats API + iptables counters)
#   - /etc/cron.d/autovpn-notify : every 6 hours, sends Telegram
#     alerts when a user is near a data limit or about to expire
#     (tools/notify.sh — silent until the Telegram bot is set up)
#  Enforcement is documented honestly in docs/REFERENCE.md:
#  expiry is exact (account expiry + daily removal), data is
#  measured by real counters and checked every 10 minutes,
#  connections are checked at login (profile hook) and by the
#  10-minute sweep, which kills sessions over the limit.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"
installer_begin "cron" \
    /etc/cron.d/autovpn-expire \
    /etc/cron.d/autovpn-limits \
    /etc/cron.d/autovpn-usage \
    /etc/cron.d/autovpn-notify \
    /etc/autoscriptvpn/tools/expire-accounts.sh \
    /etc/autoscriptvpn/tools/check-limits.sh \
    /etc/autoscriptvpn/tools/usage-collect.sh \
    /etc/autoscriptvpn/tools/notify.sh || exit 1

step "Installing account-limit enforcement..."

# The tool scripts must exist in the installed location.
mkdir -p /etc/autoscriptvpn/tools || exit 1
# v2.52: a missing tool used to only warn, yet the cron files were
# still written and `ok` printed unconditionally — cron then ran a
# script that does not exist. Track missing tools and fail instead.
_MISSING_TOOLS=""
for t in expire-accounts.sh check-limits.sh usage-collect.sh notify.sh; do
    if [[ -f "$SCRIPT_DIR/tools/$t" ]]; then
        install -m 755 "$SCRIPT_DIR/tools/$t" "/etc/autoscriptvpn/tools/$t" || exit 1
    else
        warn "tools/$t not found in the repo — limit enforcement is incomplete."
        _MISSING_TOOLS="$_MISSING_TOOLS $t"
    fi
done
if [[ -n "$_MISSING_TOOLS" ]]; then
    err "Missing limit-enforcement tools:${_MISSING_TOOLS} — aborting instead of installing cron jobs that call scripts that do not exist."
    exit 1
fi

cat >/etc/cron.d/autovpn-expire <<'EOF' || exit 1
# 2026//ddftwb
# AutoVPN-Pro: remove expired accounts every day at 03:00.
0 3 * * * root /etc/autoscriptvpn/tools/expire-accounts.sh >/dev/null 2>&1
EOF

cat >/etc/cron.d/autovpn-limits <<'EOF' || exit 1
# 2026//ddftwb
# AutoVPN-Pro: enforce data + connection limits every 10 minutes.
*/10 * * * * root /etc/autoscriptvpn/tools/check-limits.sh >/dev/null 2>&1
EOF

cat >/etc/cron.d/autovpn-usage <<'EOF' || exit 1
# 2026//ddftwb
# AutoVPN-Pro: collect per-user traffic every 5 minutes.
*/5 * * * * root /etc/autoscriptvpn/tools/usage-collect.sh >/dev/null 2>&1
EOF

cat >/etc/cron.d/autovpn-notify <<'EOF' || exit 1
# 2026//ddftwb
# AutoVPN-Pro: Telegram alerts every 6 hours when a user is near a
# data limit or about to expire (silent until the bot is configured).
0 */6 * * * root /etc/autoscriptvpn/tools/notify.sh >/dev/null 2>&1
EOF

chmod 644 /etc/cron.d/autovpn-expire /etc/cron.d/autovpn-limits /etc/cron.d/autovpn-usage /etc/cron.d/autovpn-notify || exit 1
# v2.52: the old `|| true` hid a failed cron restart — the new cron
# files would never run while the module still printed ok.
systemctl restart cron 2>/dev/null ||
    {
        err "Failed to restart cron — the limit-enforcement cron jobs are installed but may not run. Check 'systemctl status cron'."
        exit 1
    }

ok "Account limits installed (expiry daily 03:00, limits every 10 min, usage every 5 min, notifications every 6 h)."
