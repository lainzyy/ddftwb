#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# AutoVPN-Pro - ssh/trialssh.sh — 1-hour trial SSH account.
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done
for _l in /etc/autoscriptvpn/lib.sh /root/AutoVPN-Pro/lib.sh ./lib.sh; do
    [[ -f "$_l" ]] && {
        source "$_l"
        break
    }
done

clear
theme_banner "TRIAL SSH ACCOUNT"
echo ""

user="trial$(date +%H%M%S)"
# v2.48: loop until the generated trial name is absent — two
# trials in the same second (date-based) or a random collision
# used to overwrite an existing trial account.
while [[ -f "/etc/vpn/users/$user.json" ]] || id "$user" &>/dev/null 2>&1; do
    user="trial$(date +%H%M%S)"
done
pass=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 10)
# v2.47: the old EXP was today's date, so useradd -e expired the
# account at the start of today — dead on arrival. Expiry is
# tomorrow (the account must survive the day); the 1-hour window is
# enforced at login by /etc/profile.d/vpn-limit.sh from the .trial
# marker below, and the daily expire-accounts sweep removes the
# account the next day.
EXP=$(date -d "tomorrow" +%Y-%m-%d)
# /bin/bash, like addssh.sh: /bin/false is not in /etc/shells, so
# Dropbear refuses the login.
useradd -e "$EXP" -m -s /bin/bash "$user" 2>/dev/null ||
    {
        theme_err "Failed to create the trial user."
        exit 1
    }
echo "$user:$pass" | chpasswd -c SHA512 || {
    theme_err "Failed to set the password."
    userdel -f "$user" 2>/dev/null || true
    exit 1
}
# A failed record must abort here (and remove the orphan system
# user): without this the script printed a working-looking trial
# account that has no record, so list/renew/expire never see it.
user_record "$user" "ssh" "" "$EXP" "1" "1" ||
    {
        theme_err "Failed to save the user record."
        userdel -f "$user" 2>/dev/null || true
        exit 1
    }
# iptables accounting: count this trial user's outbound bytes so
# the 1 GB trial limit is actually enforced (same block as
# addssh.sh — without it the limit exists only on paper).
if command -v iptables >/dev/null 2>&1; then
    iptables -N VPNACCT 2>/dev/null || true
    iptables -C OUTPUT -j VPNACCT 2>/dev/null || iptables -A OUTPUT -j VPNACCT 2>/dev/null || true
    uid=$(id -u "$user")
    iptables -C VPNACCT -m owner --uid-owner "$uid" -j RETURN 2>/dev/null ||
        iptables -A VPNACCT -m owner --uid-owner "$uid" -j RETURN 2>/dev/null || true
    netfilter-persistent save >/dev/null 2>&1 || true
fi
# 1-hour trial marker (creation epoch) for the login guard.
printf '%s\n' "$(date +%s)" >"/etc/vpn/users/$user.trial" 2>/dev/null ||
    {
        theme_err "Failed to write the trial marker — the 1-hour login guard would not be enforced."
        userdel -f "$user" 2>/dev/null || true
        rm -f "/etc/vpn/users/$user.json"
        exit 1
    }
chmod 600 "/etc/vpn/users/$user.trial" 2>/dev/null || true

DOMAIN=$(cat /etc/xray/domain 2>/dev/null || get_public_ip)
echo "Username       : $user"
echo "Password       : $pass"
echo "Expires        : $EXP (trial: 1 GB, 1 connection)"
echo "Domain         : $DOMAIN"
echo "SSH WS (no TLS): $DOMAIN:2082@$user:$pass (also port 80; path /)"
echo "SSH WSS (TLS)  : $DOMAIN:2096@$user:$pass (also port 443; path / or /ssh-wss; SNI $DOMAIN)"
echo ""
pause
exec m-ssh
