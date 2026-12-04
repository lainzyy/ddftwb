<!-- Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved. -->
# AutoVPN-Pro — License System (v2.50)

How the code-protection + subscription system works, how the admin
issues license codes, and what it can and cannot stop.

## The idea in one paragraph

Installing AutoVPN-Pro requires a **license code** that only the
admin can create. The code is signed with the admin's **private key**
(Ed25519), which is never in the repo and never on any server. The
installer embeds only the **public key** (`install/license.pub`) and
verifies the signature offline, then checks the expiry date the
admin chose (1, 3, 6 or 12 months). A forged code — made without the
private key — cannot pass verification, and no license server or
internet connection is needed at install time.

## What a license code is

```
AVP1-NT2G-7NK3-PR7N-...-DRQA-U
```

- `AVP1` — format version prefix.
- The rest is base32 (RFC 4648, `A-Z2-7` — no ambiguous `0/1/8/9`),
  grouped in fours with dashes so it can be copied, pasted, or read
  out loud. The full code is 141 characters: long, but it is meant
  to be copy-pasted, not memorised.
- Decoded, it is 68 bytes: a **4-byte big-endian expiry Unix
  timestamp**, followed by the **64-byte Ed25519 signature** over
  those 4 bytes. The expiry is *inside* the signed payload, so it
  cannot be extended by editing the code — any change breaks the
  signature.

## How verification works (installer side)

`install/license.sh` (`license_verify()`), called by `setup.sh`
through `license_gate()` at the very start of the install — before
any module runs, before the domain prompt, before any package is
installed:

1. Normalise the code (strip dashes/spaces, uppercase, drop `AVP1-`).
2. Base32-decode it (python3, standard library only) and check the
   size is exactly 68 bytes.
3. Verify the Ed25519 signature with the embedded public key
   (`openssl pkeyutl -verify -rawin`). Only codes signed with the
   admin's private key pass.
4. Check the expiry timestamp against the current date.
5. On success, print the expiry date and record it in
   `/etc/vpn/license.conf` (expiry + SHA-256 of the code only — never
   the code itself), so a resumed install (`./setup.sh` run again)
   does not ask for the code again.

Only `openssl` and `python3` are used — both are present on a fresh
Ubuntu 24.04. No extra packages, no network. Portable across
x86_64 (Hostinger) and ARM64 (Oracle Ampere).

If the code is invalid or expired, `setup.sh` exits 1 with a clear
error and installs nothing.

## How the user enters the code

At the start of the install the installer asks:

```
Enter your AutoVPN-Pro license code:
```

Non-interactive installs can pass it instead:

```bash
./setup.sh --license AVP1-XXXX-XXXX-...
# or
AUTOVPN_LICENSE=AVP1-XXXX-XXXX-... ./setup.sh
```

Precedence: `--license` argument, then `AUTOVPN_LICENSE`, then a
still-valid license recorded by a previous run, then the prompt.

**Updates do NOT ask for a license.** `tools/update.sh` never calls
the license gate — a server that is already installed updates
without a code. The check is install-time only.

## How the admin issues codes

Admin tool: `tools/license-gen.sh`. Run it on the admin's own
machine — never on a customer's server. It needs only `openssl`
and `python3`.

### 1. Create the keypair (once)

```bash
./tools/license-gen.sh keygen
```

This creates `~/.autovpn-license/`:

| File | Contents |
| ---- | -------- |
| `private.key` | Ed25519 private key, `chmod 600`. **SECRET — see below.** |
| `public.key` | Ed25519 public key (PEM). Safe to share. |
| `issued.tsv` | Record of issued codes (date, months, expiry, code hash — the codes themselves are not stored). |
| `revoked.txt` | Hashes of revoked codes (bookkeeping only — see Revocation). |

Then embed the public key in the repo (from a repo checkout):

```bash
cp ~/.autovpn-license/public.key install/license.pub
```

Use `--keydir DIR` (or `AUTOVPN_LICENSE_KEYDIR`) to keep the keys
somewhere else.

### 2. Issue a code

```bash
./tools/license-gen.sh gen 1    # 1 month
./tools/license-gen.sh gen 3    # 3 months
./tools/license-gen.sh gen 6    # 6 months
./tools/license-gen.sh gen 12   # 12 months
```

It prints the code and its expiry date, e.g.:

```
License code (12 month(s), expires 2027-12-04):

  AVP1-NT2G-7NK3-...-DRQA-U
```

Send that code to the user. The expiry is computed from the day of
issue (`date -d "+N months"`).

Other commands:

```bash
./tools/license-gen.sh pubkey            # print the public key (PEM)
./tools/license-gen.sh list              # issued codes (hashes + expiries)
./tools/license-gen.sh revoke <CODE>     # record a code as revoked (see below)
./tools/license-gen.sh verify <CODE>     # check a code like the installer does
```

## The private key — read this

- **Back it up** somewhere safe and encrypted (password manager,
  encrypted USB). If it is lost, no new codes can ever be issued
  under the public key embedded in the script — the only fix is
  generating a new keypair and shipping a new script version.
- **Never share it, never paste it in chat, never put it in the
  repo, never put it on a server.** Anyone who has it can forge
  unlimited license codes. If it leaks, rotate the keys (below).
- The project keypair created for v2.50 lives in
  `~/workspace/autovpn-license-admin/` (private key `chmod 600`,
  with its own README warning). That directory is **outside** the
  repo and must never be copied into it or pushed to GitHub.

## Rotating keys

1. Move the old keypair aside (do not delete it yet — you may need
   it to verify which codes were issued under it).
2. `tools/license-gen.sh keygen --keydir <new-dir>` (or delete the
   old files and run `keygen` again).
3. Copy the new public key into the repo: `cp <new-dir>/public.key
   install/license.pub`.
4. Ship the new version. **Every code issued with the old key stops
   working** — users with a still-valid old code need a new code
   issued under the new key. That is the price of rotation; it is
   also what makes a leaked key useless once rotated.

## Revocation — honest limitation

Verification is **offline**: the installer checks only the signature
and the expiry. It never contacts the admin, so it cannot know that
a code was revoked after it was issued. `license-gen.sh revoke`
records the revocation locally (a SHA-256 hash in `revoked.txt`)
for the admin's bookkeeping, but **a revoked code still installs
until its expiry date**. If real revocation is ever needed, the
system needs a remote license server that the installer checks
during install — that server is deliberately **not** built here
(it would add a network dependency and a single point of failure
to every install). Keep durations short (1–3 months) for users you
may need to cut off: the worst case is then bounded by the expiry.

## Honest limitation — this is not DRM

**A determined attacker who modifies the script can remove the
license check.** AutoVPN-Pro is a shell script; anyone who can read
it can delete the few lines that call `license_gate()` and install
without a code. No license check inside a readable shell script can
prevent that — the check is not DRM, and no honest document should
claim it is.

What the system *does* do, and why it is still worth having:

- **It stops casual theft and unauthorised installs.** Someone who
  clones the repo and runs it as-is cannot install it without a
  code from the admin. Rebranding the script and selling installs
  "as their own" stops working unless they also find and strip the
  check — which is a deliberate act, not an accident.
- **It makes every install traceable to an issued code** (duration
  chosen by the admin, expiry baked into the code, issuance logged
  in `issued.tsv`).
- **It pairs with the copyright.** The code is copyrighted
  (Copyright (c) 2026 Eng. Abdelrahman Rabie — see `LICENSE` and
  `NOTICE`); the license check is the practical enforcement, the
  copyright is the legal one. Together they are the realistic
  protection for a shell script: the check raises the bar, the
  copyright gives recourse when someone deliberately clears it.

Stronger protection would mean not shipping readable source at all
(compiled/obfuscated distribution, or a server-side installer) —
that is a different product decision, not a patch to this one.

## Files

| File | Role |
| ---- | ---- |
| `install/license.sh` | Verification (`license_verify`, `license_gate`, saved-record handling). |
| `install/license.pub` | Embedded Ed25519 public key (safe to share). |
| `tools/license-gen.sh` | Admin tool: keygen, gen, list, revoke, verify, pubkey. |
| `setup.sh` | Calls `license_gate()` first, before any install step. Accepts `--license CODE` / `AUTOVPN_LICENSE`. |
| `LICENSE-SYSTEM.md` | This document. |
| `README.md` | "Licensing" section (short version of this document). |
