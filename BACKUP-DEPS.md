<!-- 2026//ddftwb -->
# Third-party sources used by AutoVPN-Pro — backup manifest

External sources used by the installers, including pinned versions and
explicit floating sources, for backups if an upstream becomes unavailable.

`install/checksums.sha256` maps checksum keys to hashes, not asset filenames.
The Rust UDPGW and Go toolchain downloads use hard checksum checks. UDP Custom arm64 and ZiVPN
ARM use warn-only (`soft`) checks unless `AUTOVPN_STRICT_CHECKSUMS=1`; the
Slipstream fallback has no checksum. Source clones and the acme.sh archive
are not covered by binary pins. A matching hash verifies the recorded bytes,
not authorship, safety or whether a repository is the original upstream.

## 1. Pinned GitHub releases (versioned — safe to mirror)

| # | Repo | Version | Asset (per arch) | Used by | Key in checksums |
|---|------|---------|------------------|---------|------------------|
| 1 | `XTLS/Xray-core` | v26.11.9 | `Xray-linux-64.zip` (amd64), `Xray-linux-arm64-v8a.zip` (arm64), `Xray-linux-arm32-v7a.zip` (armv7) | `install/xray.sh` | `xray-<arch>` |
| 2 | `SagerNet/sing-box` | v1.14.7 | `sing-box-1.14.7-linux-{amd64,arm64,armv7}.tar.gz` | `install/anytls.sh`, `install/tuic.sh` | `sing-box-<arch>` |
| 3 | `HyNetworks/hysteria` (apernet, renamed) | v2.14.0 | `hysteria-linux-{amd64,arm64,arm}` from `releases/download/app/v2.14.0` | `install/hysteria.sh` | `hysteria-<arch>` |
| 4 | `HyNetworks/hysteria` | v1.3.5 | `hysteria-linux-{amd64,arm64,arm}` from `releases/download/v1.3.5` | `install/hysteria1.sh` | `hysteria1-<arch>` |
| 5 | `juicity/juicity` | v0.5.0 | `juicity-linux-{x86_64,arm64,armv7}.zip` | `install/juicity.sh` | `juicity-<arch>` |
| 6 | `enfein/mieru` | v3.40.0 | `mita_3.40.0_{amd64,arm64}.deb` (no armv7) | `install/mieru.sh` | `mieru-<arch>` |
| 7 | `Mygod/slipstream-rust` | v0.1.1 | `slipstream-linux-{x86_64,arm64}.tar.gz` + matching `.sha256` | `install/slipstream.sh` | `slipstream-<arch>` |
| 8 | `acmesh-official/acme.sh` | v3.1.1 | `archive/refs/tags/3.1.1.tar.gz` | `install/common.sh` | n/a (source) |
| 9 | `Dean6767/RustBadVpnUdpgw` | v0.2.0 | `badvpn-udpgw-v0.2.0-{x86_64,aarch64}-linux-musl.tar.gz` + `.sha256` | `install/ssh.sh` — badvpn-udpgw **source 1** | `badvpn-dean-<arch>` |
| 10 | `azziz1601/badvpn-udpgw-rs` | v1.2.0 | `badvpn-udpgw-linux-{amd64,arm64}` + `SHA256SUMS-<arch>.txt` | `install/ssh.sh` — badvpn-udpgw **source 2** | `badvpn-azziz-<arch>` |
| 11 | `PacketBreaker/AutoscriptXRAY` | `deps-v2` | `dropbear-bin_2019.78-2build1_amd64.deb`, `dropbear_2019.78-2build1_all.deb`, `badvpn-udpgw` *(no longer installed)*, `udp-custom-linux-amd64`, `udp-zivpn-linux-amd64`, `SHA256SUMS` | `install/ssh.sh` (dropbear), `install/zivpn.sh` | see below |

URL pattern: `https://github.com/<owner>/<repo>/releases/download/<tag>/<asset>`

## 2. Floating / unpinned sources (highest risk if upstream vanishes)

| # | Repo | URL | Risk | Key |
|---|------|-----|------|-----|
| 12 | `zahidbd2/udp-zivpn` | `releases/latest/download/udp-zivpn-linux-{arm64,arm}` | **floating `latest`** — SHA checked `soft` (warn only) | `zivpn-arm64`, `zivpn-armv7` |
| 13 | `powermx/udp-custom-arm64` | `raw.githubusercontent.com/powermx/udp-custom-arm64/main/udp-custom-linux-arm64` | **third-party, branch `main`** (mutable), but hash IS pinned | `udp-custom-arm64` |
| 14 | `AliRezaBeigy/slipstream-rust-deploy` | `releases/latest/download/slipstream-server-linux-{amd64,arm64}` | **NO checksum at all** — fallback only, installed `UNVERIFIED` | none |

## 3. Source clones (build from source)

| # | Repo | Clone command | Used by |
|---|------|---------------|---------|
| 15 | `ambrop72/badvpn` | `git clone --depth 1 https://github.com/ambrop72/badvpn.git` | `install/ssh.sh` — **armv7 BadVPN, and the fallback for amd64/arm64 when both Rust sources fail** |
| 16 | DNSTT (David Fifield) | `git clone https://www.bamsoftware.com/git/dnstt.git` | `install/slowdns.sh`, `install/dnsboost.sh`, `install/slowdns-xray.sh` (reuses the binary SlowDNS builds — no new URL) — **no `--depth`** (dumb-HTTP server rejects shallow) |

> **badvpn-udpgw sourcing (changed 2026-12-07, user-approved).** amd64 and
> arm64 now install the Rust drop-in rewrite instead of the `deps-v2`
> binary / C build, tried in this order: **Dean6767 → azziz1601 → C build**.
> armv7 has no Rust build, so it goes straight to the C build. The
> `deps-v2` copy stays in the backup list in case the Rust upstreams
> vanish before this is reverted. Neither Rust repo has a usable armv7
> asset, and `azziz1601` ships no `LICENSE` file (license declared only
> in `Cargo.toml`: BSD-3-Clause).

## 4. Toolchain / distro (large, but needed)

| # | Source | URL | Notes |
|---|--------|-----|-------|
| 17 | Go toolchain | `https://go.dev/dl/<ver>.linux-<arch>.tar.gz`, mirror `https://dl.google.com/go/...` | pinned `go1.27.4`, latest stable verified 2026-12-07 against official release metadata; keys `go-{amd64,arm64,armv7}`. arch: amd64→`amd64`, arm64→`arm64`, armv7→`armv6l`. Distro fallback must meet the same minimum |
| 18 | Debian archive | `http://archive.debian.org/debian` (+ `buster-backports`) | EOL Debian only (`install/wg.sh`, `install/common.sh`) |
| 19 | apt / PyPI | distro packages, `Flask>=2.2` via `python3 -m pip` | `python3-flask` preferred, pip is fallback |

## 5. Runtime APIs (not binaries — no mirror needed, listed for completeness)

- `https://api.telegram.org` — bot + notifications
- Public-IP: `api.ipify.org`, `ifconfig.me/ip`, `icanhazip.com`, `ipv4.icanhazip.com`, `checkip.amazonaws.com`
- ISP lookup: `ip-api.com`, `ipwho.is`, `ipinfo.io`, `freeipapi.com`, `ipapi.co`
- `https://www.bing.com/` — probe URL in Hysteria configs only
- ACME CAs behind acme.sh: Let's Encrypt / ZeroSSL

## Quick mirror script

Run this with Bash from the AutoVPN-Pro repository root. Downloads or
checksum failures stop the script with a nonzero status. Existing source
clone directories must be handled before running it again. The script
checks the four Rust UDPGW assets against local pins; verify the other
assets separately using the mapping above.

```bash
#!/bin/bash
# 2026//ddftwb
# Fetch every pinned release asset into ./mirror/. Verify with checksums.sha256.
set -euo pipefail
REPO="$PWD"
[[ -f "$REPO/install/checksums.sha256" ]] || { echo "Run from the repository root." >&2; exit 1; }
OUT="$REPO/mirror"; mkdir -p "$OUT"
dl() {
  echo "Downloading $2"
  if curl -fSL --retry 3 --connect-timeout 20 --max-time 600 -o "$OUT/$2.part" "$1"; then
    mv -f "$OUT/$2.part" "$OUT/$2"
  else
    rm -f "$OUT/$2.part"
    echo "Download failed: $1" >&2
    return 1
  fi
}

X=https://github.com/XTLS/Xray-core/releases/download/v26.11.9
dl "$X/Xray-linux-64.zip"           Xray-linux-64.zip
dl "$X/Xray-linux-arm64-v8a.zip"    Xray-linux-arm64-v8a.zip
dl "$X/Xray-linux-arm32-v7a.zip"    Xray-linux-arm32-v7a.zip

S=https://github.com/SagerNet/sing-box/releases/download/v1.14.7
for a in amd64 arm64 armv7; do dl "$S/sing-box-1.14.7-linux-$a.tar.gz" "sing-box-1.14.7-linux-$a.tar.gz"; done

H=https://github.com/HyNetworks/hysteria/releases/download/app/v2.14.0
for a in amd64 arm64 arm; do dl "$H/hysteria-linux-$a" "hysteria2-linux-$a"; done
H1=https://github.com/HyNetworks/hysteria/releases/download/v1.3.5
for a in amd64 arm64 arm; do dl "$H1/hysteria-linux-$a" "hysteria1-linux-$a"; done

J=https://github.com/juicity/juicity/releases/download/v0.5.0
for a in x86_64 arm64 armv7; do dl "$J/juicity-linux-$a.zip" "juicity-linux-$a.zip"; done

M=https://github.com/enfein/mieru/releases/download/v3.40.0
for a in amd64 arm64; do dl "$M/mita_3.40.0_$a.deb" "mita_3.40.0_$a.deb"; done

SL=https://github.com/Mygod/slipstream-rust/releases/download/v0.1.1
for a in x86_64 arm64; do
  dl "$SL/slipstream-linux-$a.tar.gz" "slipstream-linux-$a.tar.gz"
  dl "$SL/slipstream-linux-$a.sha256" "slipstream-linux-$a.sha256"
done

AC=https://github.com/acmesh-official/acme.sh/archive/refs/tags/3.1.1.tar.gz
dl "$AC" acme.sh-3.1.1.tar.gz

# badvpn-udpgw - the Rust sources (Dean6767 first, azziz1601 second)
for a in x86_64 aarch64; do
  dl "https://github.com/Dean6767/RustBadVpnUdpgw/releases/download/v0.2.0/badvpn-udpgw-v0.2.0-$a-linux-musl.tar.gz" "badvpn-udpgw-v0.2.0-$a-linux-musl.tar.gz"
  dl "https://github.com/Dean6767/RustBadVpnUdpgw/releases/download/v0.2.0/badvpn-udpgw-v0.2.0-$a-linux-musl.tar.gz.sha256" "badvpn-udpgw-v0.2.0-$a-linux-musl.tar.gz.sha256"
done
for a in amd64 arm64; do
  dl "https://github.com/azziz1601/badvpn-udpgw-rs/releases/download/v1.2.0/badvpn-udpgw-linux-$a" "badvpn-udpgw-linux-$a"
  dl "https://github.com/azziz1601/badvpn-udpgw-rs/releases/download/v1.2.0/SHA256SUMS-$a.txt" "SHA256SUMS-$a.txt"
done

# Verify the badvpn downloads against the repo's own install/checksums.sha256.
# The pin file uses KEY names (badvpn-dean-amd64), not the asset filenames,
# so map them explicitly instead of running a blind sha256sum -c.
pin() { awk -v k="$1" '$2 == k && $1 != "TODO" { print $1 }' "$REPO/install/checksums.sha256" | head -n1; }
check() {  # check <downloaded-file> <pin-key>
  local want got; want="$(pin "$2")"; got="$(sha256sum "$OUT/$1" | awk '{print $1}')"
  if [ -n "$want" ] && [ "$want" = "$got" ]; then echo "  OK  $1"
  else echo "  FAIL $1 (want $want got $got)" >&2; return 1; fi
}
check badvpn-udpgw-v0.2.0-x86_64-linux-musl.tar.gz badvpn-dean-amd64
check badvpn-udpgw-v0.2.0-aarch64-linux-musl.tar.gz badvpn-dean-arm64
check badvpn-udpgw-linux-amd64 badvpn-azziz-amd64
check badvpn-udpgw-linux-arm64  badvpn-azziz-arm64

DX=https://github.com/PacketBreaker/AutoscriptXRAY/releases/download/deps-v2
for f in dropbear-bin_2019.78-2build1_amd64.deb dropbear_2019.78-2build1_all.deb \
         badvpn-udpgw udp-custom-linux-amd64 udp-zivpn-linux-amd64 SHA256SUMS; do
  dl "$DX/$f" "$f"
done

# Floating (verify manually — hash may drift)
dl "https://github.com/zahidbd2/udp-zivpn/releases/latest/download/udp-zivpn-linux-arm64" udp-zivpn-linux-arm64
dl "https://github.com/zahidbd2/udp-zivpn/releases/latest/download/udp-zivpn-linux-arm"    udp-zivpn-linux-arm
dl "https://raw.githubusercontent.com/powermx/udp-custom-arm64/main/udp-custom-linux-arm64" udp-custom-linux-arm64

# Source repos (need history for reproducibility)
git clone https://github.com/ambrop72/badvpn.git            "$OUT/badvpn"
git clone https://www.bamsoftware.com/git/dnstt.git         "$OUT/dnstt"

echo; echo "Downloaded to: $OUT"
```
