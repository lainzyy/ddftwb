#!/bin/bash
# 2026//ddftwb
# systemd ExecStartPost: restore Mieru's runtime proxy after every daemon start.
set -u
for _i in {1..10}; do
    if /usr/bin/mita start >/dev/null 2>&1 || /usr/bin/mita status 2>/dev/null | grep -qi RUNNING; then
        ss -tln 2>/dev/null | grep -q ':9443 ' && exit 0
    fi
    sleep 1
done
echo "Mieru did not start its TCP 9443 proxy." >&2
exit 1
