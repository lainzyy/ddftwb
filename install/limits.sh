#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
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
#  Enforcement is documented honestly in README.md:
#  expiry is exact (account expiry + daily removal), data is
#  measured by real counters and checked every 10 minutes,
#  connections are checked at login (profile hook) and by the
#  10-minute sweep, which kills sessions over the limit.
# ==========================================================
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/install/common.sh"

step "Installing account-limit enforcement..."

# The tool scripts must exist in the installed location.
mkdir -p /etc/autoscriptvpn/tools
for t in expire-accounts.sh check-limits.sh usage-collect.sh notify.sh; do
    if [[ -f "$SCRIPT_DIR/tools/$t" ]]; then
        install -m 755 "$SCRIPT_DIR/tools/$t" "/etc/autoscriptvpn/tools/$t"
    else
        warn "tools/$t not found in the repo — limit enforcement is incomplete."
    fi
done

cat > /etc/cron.d/autovpn-expire <<'EOF'
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro: remove expired accounts every day at 03:00.
0 3 * * * root /etc/autoscriptvpn/tools/expire-accounts.sh >/dev/null 2>&1
EOF

cat > /etc/cron.d/autovpn-limits <<'EOF'
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro: enforce data + connection limits every 10 minutes.
*/10 * * * * root /etc/autoscriptvpn/tools/check-limits.sh >/dev/null 2>&1
EOF

cat > /etc/cron.d/autovpn-usage <<'EOF'
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro: collect per-user traffic every 5 minutes.
*/5 * * * * root /etc/autoscriptvpn/tools/usage-collect.sh >/dev/null 2>&1
EOF

cat > /etc/cron.d/autovpn-notify <<'EOF'
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# AutoVPN-Pro: Telegram alerts every 6 hours when a user is near a
# data limit or about to expire (silent until the bot is configured).
0 */6 * * * root /etc/autoscriptvpn/tools/notify.sh >/dev/null 2>&1
EOF

chmod 644 /etc/cron.d/autovpn-expire /etc/cron.d/autovpn-limits /etc/cron.d/autovpn-usage /etc/cron.d/autovpn-notify
systemctl restart cron 2>/dev/null || true

ok "Account limits installed (expiry daily 03:00, limits every 10 min, usage every 5 min, notifications every 6 h)."
