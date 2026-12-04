#!/bin/bash
# Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved.
# ==========================================================
#  AutoVPN-Pro - ikev2/deploy-cert.sh
#  Split the RSA cert chain into separate CA files and reload
#  strongSwan. Called by acme.sh on every RSA cert renewal
#  (via --install-cert --reloadcmd) and once during install.
#
#  WHY: strongSwan only loads the FIRST certificate from a
#  multi-cert file. The Let's Encrypt "Generation Y" chain
#  (leaf <- YR2 <- Root YR, cross-signed by ISRG Root X1)
#  has TWO CA certs, so a combined ca.pem leaves Root YR
#  unloaded and the server sends an incomplete chain
#  (leaf + YR2 only). Clients then fail with
#  "no trusted RSA public key found" because they cannot
#  chain to ISRG Root X1. One file per CA cert fixes it:
#  after the split, `ipsec listcacerts` shows both YR2
#  and Root YR, and the server sends the full chain.
# ==========================================================
set -u
FULLCHAIN=/etc/ipsec.d/certs/fullchain.pem
CADIR=/etc/ipsec.d/cacerts

[[ -f "$FULLCHAIN" ]] || exit 0
mkdir -p "$CADIR"
rm -f "$CADIR"/issuer-*.pem "$CADIR"/ca.pem

_tmp=$(mktemp -d)
trap 'rm -rf "$_tmp"' EXIT
awk 'BEGIN{c=0} /-----BEGIN CERTIFICATE-----/{c++} {print > "'$_tmp'/part-" c ".pem"}' "$FULLCHAIN"
_n=0
for _f in "$_tmp"/part-*.pem; do
    _n=$((_n+1))
    # part 1 is the end-entity cert (belongs in certs/, not cacerts/)
    if [ "$_n" -gt 1 ]; then
        cp "$_f" "$CADIR/issuer-$((_n-1)).pem"
    fi
done
chmod 644 "$CADIR"/issuer-*.pem 2>/dev/null || true
systemctl reload strongswan-starter 2>/dev/null || systemctl restart strongswan-starter 2>/dev/null || true
