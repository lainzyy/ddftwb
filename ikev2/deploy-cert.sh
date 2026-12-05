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
    # part-1.pem is always the leaf (first BEGIN CERTIFICATE) and
    # belongs in certs/, not cacerts/. part-0.pem only exists when
    # junk precedes the first certificate and holds no cert at all.
    # Skipping by filename (not by count) keeps the numbering right
    # even then: part-2.pem -> issuer-1.pem, part-3.pem -> issuer-2.pem.
    case "$_f" in
        */part-0.pem|*/part-1.pem) continue ;;
    esac
    _n=$((_n+1))
    cp "$_f" "$CADIR/issuer-$_n.pem"
done
chmod 644 "$CADIR"/issuer-*.pem 2>/dev/null || true
systemctl reload strongswan-starter 2>/dev/null || systemctl restart strongswan-starter 2>/dev/null || true
