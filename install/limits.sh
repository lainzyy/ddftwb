#!/bin/bash
# 2026//ddftwb
# ==========================================================
#  ddftwb - install/limits.sh
#  Installs the account-limit enforcement system:
#   - /etc/cron.d/ddftwb-expire : daily, removes expired users
#   - /etc/cron.d/ddftwb-limits : every 10 minutes, enforces
#     data limits and connection limits
#   - /etc/cron.d/ddftwb-usage  : every 5 minutes, collects
#     per-user traffic (Xray stats API + iptables counters)
#   - /etc/cron.d/ddftwb-notify : every 6 hours, sends Telegram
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
    /etc/cron.d/ddftwb-expire \
    /etc/cron.d/ddftwb-limits \
    /etc/cron.d/ddftwb-usage \
    /etc/cron.d/ddftwb-notify \
    /etc/ddftwb/tools/expire-accounts.sh \
    /etc/ddftwb/tools/check-limits.sh \
    /etc/ddftwb/tools/usage-collect.sh \
    /etc/ddftwb/tools/notify.sh || exit 1

step "Installing account-limit enforcement..."

# The tool scripts must exist in the installed location.
mkdir -p /etc/ddftwb/tools || exit 1
# v2.52: a missing tool used to only warn, yet the cron files were
# still written and `ok` printed unconditionally — cron then ran a
# script that does not exist. Track missing tools and fail instead.
_MISSING_TOOLS=""
for t in expire-accounts.sh check-limits.sh usage-collect.sh notify.sh; do
    if [[ -f "$SCRIPT_DIR/tools/$t" ]]; then
        install -m 755 "$SCRIPT_DIR/tools/$t" "/etc/ddftwb/tools/$t" || exit 1
    else
        warn "tools/$t not found in the repo — limit enforcement is incomplete."
        _MISSING_TOOLS="$_MISSING_TOOLS $t"
    fi
done
if [[ -n "$_MISSING_TOOLS" ]]; then
    err "Missing limit-enforcement tools:${_MISSING_TOOLS} — aborting instead of installing cron jobs that call scripts that do not exist."
    exit 1
fi

cat >/etc/cron.d/ddftwb-expire <<'EOF' || exit 1
# 2026//ddftwb
# ddftwb: remove expired accounts every day at 03:00.
0 3 * * * root /etc/ddftwb/tools/expire-accounts.sh >/dev/null 2>&1
EOF

cat >/etc/cron.d/ddftwb-limits <<'EOF' || exit 1
# 2026//ddftwb
# ddftwb: enforce data + connection limits every 10 minutes.
*/10 * * * * root /etc/ddftwb/tools/check-limits.sh >/dev/null 2>&1
EOF

cat >/etc/cron.d/ddftwb-usage <<'EOF' || exit 1
# 2026//ddftwb
# ddftwb: collect per-user traffic every 5 minutes.
*/5 * * * * root /etc/ddftwb/tools/usage-collect.sh >/dev/null 2>&1
EOF

cat >/etc/cron.d/ddftwb-notify <<'EOF' || exit 1
# 2026//ddftwb
# ddftwb: Telegram alerts every 6 hours when a user is near a
# data limit or about to expire (silent until the bot is configured).
0 */6 * * * root /etc/ddftwb/tools/notify.sh >/dev/null 2>&1
EOF

chmod 644 /etc/cron.d/ddftwb-expire /etc/cron.d/ddftwb-limits /etc/cron.d/ddftwb-usage /etc/cron.d/ddftwb-notify || exit 1
# v2.52: the old `|| true` hid a failed cron restart — the new cron
# files would never run while the module still printed ok.
systemctl restart cron 2>/dev/null ||
    {
        err "Failed to restart cron — the limit-enforcement cron jobs are installed but may not run. Check 'systemctl status cron'."
        exit 1
    }

ok "Account limits installed (expiry daily 03:00, limits every 10 min, usage every 5 min, notifications every 6 h)."
