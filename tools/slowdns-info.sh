#!/bin/bash
# 2026//ddftwb
# Runtime source paths support both the installed tree and repo checkout.
# shellcheck disable=SC1090,SC1091
# ==========================================================
#  AutoVPN-Pro - tools/slowdns-info.sh
#  Shows the SlowDNS (DNSTT) connection details a client needs:
#  NS domain, public key, UDP port and service status, plus the
#  NS record the DNS provider must have for the tunnel to work.
#  Menu option 15 runs this instead of a bare systemctl status,
#  which never showed the domain or the public key.
# ==========================================================
for _t in /etc/autoscriptvpn/theme.sh /root/AutoVPN-Pro/theme.sh ./theme.sh; do
    [[ -f "$_t" ]] && {
        source "$_t"
        break
    }
done

clear
theme_banner "SLOWDNS (DNSTT)"

NS_DOMAIN=""
[[ -s /etc/vpn/slowdns.conf ]] && NS_DOMAIN=$(grep -oP '^NS_DOMAIN="\K[^"]+' /etc/vpn/slowdns.conf 2>/dev/null || true)
PUBKEY=""
[[ -s /etc/vpn/dnstt.pub ]] && PUBKEY=$(tr -d '[:space:]' </etc/vpn/dnstt.pub)
MAIN_DOMAIN="$(cat /root/domain 2>/dev/null | tr -d '[:space:]')"

echo ""
echo -e " Service    : $(systemctl is-active slowdns 2>/dev/null || echo unknown)"
echo -e " NS domain  : ${NS_DOMAIN:-not configured}"
echo -e " Public key : ${PUBKEY:-not generated}"
if [[ -f /etc/vpn/dnsboost.conf ]]; then
    # With DNS Boost the old tunnel moves to 5302 behind the
    # dns-router; 5300 is the router itself (see tools/update.sh).
    echo -e " UDP port   : 53 (redirected to DNSTT on 5302 via the DNS router)"
    echo -e " DNS Boost  : installed — new tunnel in menu 24 (DNS BOOST)"
else
    echo -e " UDP port   : 53 (redirected to DNSTT on 5300)"
fi
echo ""
echo " Client settings:"
echo "   Nameserver : ${NS_DOMAIN:-<ns-domain>}"
echo "   Public key : ${PUBKEY:-<public-key>}"
echo ""
echo " Required DNS record (add it at your DNS provider):"
echo "   ${NS_DOMAIN:-dns.<base-domain>}  NS  ${MAIN_DOMAIN:-<your main domain>}"
echo " Without this NS record, resolvers cannot find the tunnel"
echo " and no client can connect, even though the service is up."
echo ""
pause
exec menu
