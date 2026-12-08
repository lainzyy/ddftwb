#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - tools/speedtest.sh — VPS speed test.
# No arguments; prints the speedtest-cli simple format:
#   Ping: X ms / Download: Y Mbit/s / Upload: Z Mbit/s
# (the web UI flashes that output, so the format is kept even
# when the Ookla binary is the one installed).
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done

clear
theme_banner "SPEEDTEST VPS"
echo ""
if ! command -v speedtest &>/dev/null; then
    echo "speedtest-cli is not installed — installing..."
    apt-get update -y >/dev/null 2>&1
    apt-get install -y speedtest-cli >/dev/null 2>&1 || true
fi
if ! command -v speedtest &>/dev/null; then
    theme_err "speedtest-cli could not be installed."
    pause
    exec menu
fi
echo "Testing connection... please wait..."
# Two different programs share the `speedtest` name and take
# different flags: speedtest-cli (apt) accepts --simple, while
# Ookla's official binary rejects it. Detect which one is
# installed and use the matching arguments.
if speedtest --version 2>/dev/null | grep -qi 'ookla'; then
    # Ookla binary: --format=json, then re-print in the same
    # Ping / Download / Upload lines speedtest-cli --simple uses.
    _json=$(speedtest --format=json 2>/dev/null || true)
    if [[ -n "$_json" ]] && command -v python3 >/dev/null 2>&1; then
        printf '%s' "$_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("Ping: %.3f ms" % d["ping"]); print("Download: %.2f Mbit/s" % (d["download"]["bandwidth"]*8/1e6)); print("Upload: %.2f Mbit/s" % (d["upload"]["bandwidth"]*8/1e6))' 2>/dev/null ||
            speedtest
    else
        # No python3 to reformat the JSON: fall back to the
        # Ookla human-readable output (same numbers, other layout).
        speedtest
    fi
else
    speedtest --simple
fi
echo ""
theme_ok "Done."
pause
exec menu
