# Signed releases

LassoText uses `com.firefungames.lassotext`, Developer ID signing, the hardened
runtime, Apple notarization, and Sparkle 2.8.1 updates from GitHub Releases. The
release tooling is adapted from Purrthrough and keeps its credential handling.

## Prepare without publishing

Requirements: Xcode, Python 3, OpenSSL with Ed25519 support, gopass, and access to
the Apple credentials on a trusted publisher Mac. Extract the official
[Sparkle 2.8.1](https://github.com/sparkle-project/Sparkle/releases/tag/2.8.1)
distribution outside the repository and verify `Sparkle-2.8.1.tar.xz` against SHA256
`5cddb7695674ef7704268f38eccaee80e3accbf19e61c1689efff5b6116d85be`. The script
independently pins the `sign_update` binary hash.

1. Bump `CFBundleShortVersionString` and the integer `CFBundleVersion` in
   `Resources/Info.plist`. The build number must increase with every release:
   installed copies compare it to decide whether to update.
2. Run the checks in [CONTRIBUTING.md](../CONTRIBUTING.md) and push to `main`.
3. Run `python3 -B scripts/release.py --team <TEAM_ID> --sparkle-tools <dir>
   --output <new dir outside the repo>`. Use `--test` on a clean review branch and
   `--dry-run` for credential-free checks. A real release refuses a dirty tree, a
   non-main branch, or a commit that differs from `origin/main`. Test output records
   `test_only: true` and must never be published.

The script checks universal binaries, publisher identity, secure timestamps, the
hardened runtime, empty entitlements, notarization, and Gatekeeper on the exact
unpacked ZIP. It removes Sparkle's XPC services, which only sandboxed apps use. The
designated requirement contains no cdhash, so Screen Recording permission survives
updates. Nothing is uploaded or installed.

## Update key

The Sparkle Ed25519 private key is the gopass entry
`lassotext/release/sparkle-eddsa-private-key`; its public half is `SUPublicEDKey` in
`Resources/Info.plist`. `scripts/sparkle_key.py` created it once and never replaces
an existing key. Back up the encrypted gopass store: losing this key strands every
installed copy on its current version.

## Publish

Publish a GitHub release `v<version>` from the exact released commit with
`LassoText-<version>.zip` and `appcast.xml` attached. Installed copies read
`https://github.com/oana-ffg/lassotext/releases/latest/download/appcast.xml`, so every
release needs its own `appcast.xml`. Never replace assets of a published version.
