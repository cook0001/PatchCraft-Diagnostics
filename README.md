# PatchCraft Diagnostics

Standalone native macOS diagnostics and log collection app for troubleshooting BridgePatcher, OpenCore Legacy Patcher, Golden Gate, OCPBP, and Intel T2 Macs.

Built with Objective-C and AppKit (`Universal2`: `x86_64` + `arm64`, macOS 10.13 High Sierra through macOS 26 Tahoe) with zero external runtime dependencies, bundling a standalone `zsh` collector (`Collect-PatchCraft-Diagnostics.command`) that also runs directly in macOS Recovery Terminal.

PatchCraft Diagnostics is an independent utility maintained by PatchCraft (`@cook0001`) and is not affiliated with or endorsed by Dortania, BridgePatcher, or Apple Inc.

## Download & Quick Start

Download the signed and Apple-notarized app (`.dmg` or `.zip`) from [GitHub Releases](https://github.com/cook0001/PatchCraft-Diagnostics/releases/latest), or run the standalone collector directly from Terminal.

### Terminal (macOS 10.13+)

Download and verify the collector against `SHA256SUMS.txt`, then run it:

```sh
curl -fsSLO https://github.com/cook0001/PatchCraft-Diagnostics/releases/latest/download/Collect-PatchCraft-Diagnostics.command
curl -fsSLO https://github.com/cook0001/PatchCraft-Diagnostics/releases/latest/download/SHA256SUMS.txt
grep Collect-PatchCraft-Diagnostics.command SHA256SUMS.txt | shasum -a 256 -c -
zsh ./Collect-PatchCraft-Diagnostics.command
```

Useful CLI flags:
- `--redact-identifiers` — also redact hardware serials, MLB, ROM, UUIDs, and `ApECID` for public GitHub issues.
- `--no-split` — keep everything in a single `.zip` instead of splitting at 24 MB.
- `--target-volume /Volumes/<Name>` — collect offline panics, logs, and APFS drive info from another mounted macOS volume.
- `--no-unified-log` — skip the full 3-hour Unified Log for a smaller, faster archive.
- `--upload --upload-url https://github.com/owner/repo/issues/123` — encrypt locally (`.pcenc` v1) and upload privately via GitHub Device Flow (forces `--no-split`; requires macOS 11+ LibreSSL in CLI mode; use the macOS app on 10.13–10.15).
- `--upload-code PCUP-XXXX-YYYY` — upload privately using a maintainer-issued one-time code for Discord or private troubleshooting without a public GitHub issue.
- `--upload-file /path/to/bundle.zip` — encrypt and upload an existing `.zip` bundle (for example, one captured offline in Recovery Terminal onto a USB drive).
- `--health-audit` — run a fast, unprivileged local health audit producing a small, PII-free `patchcraft.health_audit.v1` JSON summary (hardware/patcher fingerprint, top normalized `Fault`/`Error` template counts, 7-day `DiagnosticReports` crash/panic headers, and allowlisted sandbox denial counts; zero raw logs).
- `--health-window 1h|6h|24h|7d` — unified log window for `--health-audit` (default: `24h`).
- `--health-out PATH` — write health audit JSON to an exact path (or `-` for stdout).
- `--upload-health` — encrypt (`.pcenc` v1) and submit the reviewed health audit JSON to the volunteer `health_audit` lane via GitHub Device Flow.
- `--install-weekly-schedule` / `--uninstall-weekly-schedule` / `--schedule-status` — opt-in user `LaunchAgent` (Sundays 10:00, unprivileged, local only; keeps last 8 reports in `~/Library/Logs/PatchCraft/Diagnostics/health-audits/`, never uploads automatically).

### macOS Recovery Terminal

Either export `Collect-PatchCraft-Diagnostics.command` to a USB drive using **Logs & Tools -> Export Collector Script for Recovery...** in the app, or download it directly onto a mounted USB drive in Recovery Terminal (if networking is available):

```sh
cd /Volumes/<DriveName>
curl -fsSLO https://github.com/cook0001/PatchCraft-Diagnostics/releases/latest/download/Collect-PatchCraft-Diagnostics.command
curl -fsSLO https://github.com/cook0001/PatchCraft-Diagnostics/releases/latest/download/SHA256SUMS.txt
grep Collect-PatchCraft-Diagnostics.command SHA256SUMS.txt | shasum -a 256 -c -
zsh ./Collect-PatchCraft-Diagnostics.command --terminal --out /Volumes/<DriveName>
```

## Features

- **Native macOS GUI (`PatchCraft Diagnostics.app`)**:
  - Live progress streaming and indeterminate progress bar during both unprivileged and elevated (`with administrator privileges`) captures.
  - Stage selector (including Stage 1 installer, Stage 2 `macOS Update Assistant`, and T2 SEP / AppleKeyStore / bridgeOS hangs), **Target Volume** picker for multi-container APFS and external USB installs (auto-refreshing on mount/unmount, pairing APFS System + Data volumes by Volume Group UUID, and flagging locked/unmounted FileVault volumes and auto-captured USB installer media), single-archive vs split-archive (`<=24 MB`) toggle, short note, custom output folder, and screenshot/photo attachments.
  - **Send Private Logs...** (`Cmd+Shift+U` and `patchcraft-diag://send-logs?repo=...&issue=...` / `?code=...` deep-links): encrypts single-archive bundles locally using the pinned PatchCraft RSA public key (`.pcenc` v1: `RSA-OAEP-SHA256` + streaming `AES-256-CBC` + `HMAC-SHA256`), authenticates via server-brokered GitHub Device Flow (ephemeral in-memory token only) or a maintainer upload code, and uploads in 16 MiB SHA-256-verified chunks to `https://logs.patchcraft.dev`.
  - **Pull OpenCore Logs**: archives `opencore-*.txt` and `Lilu_*.txt` from mounted and (optionally) temporarily read-only-mounted EFI partitions into `~/Library/Logs/PatchCraft/Diagnostics/opencore-logs/`.
  - **Logs & Tools menu**: one-click shortcuts to BridgePatcher logs, OCLP logs, archived OpenCore boot logs, `/var/log`, DiagnosticReports, **Open Disk Utility...**, and **Export Collector Script for Recovery...** to copy the standalone `.command` onto a USB drive.
- **Standalone RecoveryOS & CLI Collector (`collector/Collect-PatchCraft-Diagnostics.command`)**:
  - Hardware & sanitized IORegistry dumps (PCI, DeviceTree, USB controllers/devices, graphics, audio/network, T2/iBridge/SEP/BridgeAudio).
  - OS, SIP, Authenticated Root, FileVault, Gatekeeper, NVRAM, `t2_arv_status.txt` (T2 `HardwareModel`, `AppleSecureBootPolicy`, `IODeviceTree:/chosen`, `IODeviceTree:/efi/platform` `apple-coprocessor-version`, live and read-only all-APFS `Preboot` `OS.dmg.root_hash.*.im4m` manifests, `boot.efi` `SBGMFNS` pattern check), decoded `aapl,panic-info`, and `t2_boot_signals.txt`.
  - Stage 1 and Stage 2 installer diagnostics (`macOS Install Data` listings and sanitized small logs/plists, attached USB macOS installer volume summaries, OTA/installer NVRAM variables, live RecoveryOS `/var/log/install.log`, and `logs/unified_filtered/installer_and_msu.log`).
  - All-disk EFI scanning tagged with Internal vs External/USB bus and media metadata, plus T2 security snapshot (`SPiBridgeDataType`, Find My Mac & Activation Lock status, parsed `.panic`/`.ips` signatures) and APFS Volume Group-aware offline target volume reports.
  - Automatic zip splitting at 24 MB for easy upload.
- **Maintainer Triage CLI (`tools/triage_bundle.py`)**:
  - Summarizes `.zip` bundles (including split parts), `.pcenc` encrypted bundles, or directories without manual extraction, supports `--json`, `--grep`, `--usb-out`, `--check-redaction`, `--check-safety` (flags Mach-O/ELF/PE binaries, installers, scripts, macros, and symlinks, with zip-bomb caps and non-executable `0644` safe `--extract`), `--clamscan`, `--key-dir` (defaults to `$PATCHCRAFT_LOG_KEY_DIR` or `~/.config/patchcraft/log-keys`), `--private-key`, and `--decrypt-out`.

## Private Log Upload Key Setup (Maintainers)

Release builds (`./scripts/build-app.sh --release`) require an RSA-3072/4096 recipient public key installed in `resources/upload_recipient_pub.pem` and synced into `UPLOAD_EMBEDDED_PUBKEY` inside `collector/Collect-PatchCraft-Diagnostics.command`:

```sh
mkdir -p ~/.config/patchcraft/log-keys && chmod 700 ~/.config/patchcraft/log-keys
/usr/bin/openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 \
  -out ~/.config/patchcraft/log-keys/pc-log-2026-01.pem
chmod 600 ~/.config/patchcraft/log-keys/pc-log-2026-01.pem
/usr/bin/openssl pkey -in ~/.config/patchcraft/log-keys/pc-log-2026-01.pem \
  -pubout -out resources/upload_recipient_pub.pem
```

Keep the private `.pem` strictly offline on your triage Mac (never on the upload server). For local development and testing, override via `PATCHCRAFT_UPLOAD_ENDPOINT`, `PATCHCRAFT_UPLOAD_PUBKEY`, and `PATCHCRAFT_UPLOAD_KEY_ID` (or CLI `--upload-endpoint` / `--upload-pubkey` / `--upload-key-id`).

## Privacy and Redaction

Always redacted before packaging:
- MAC addresses, Bluetooth controller info, Find My / iCloud NVRAM tokens, Wi-Fi SSIDs/BSSIDs/passphrases, network signatures, computer and user names, email addresses, and `/Users/<username>` paths (preserving `/Users/Shared`).

Hardware identifiers (Mac serial number, MLB, ROM, UUIDs, spoofed serial NVRAM keys, and OpenCore `ApECID`) are kept by default for private T2 research. Check **Redact hardware identifiers** in the app (or pass `--redact-identifiers` on the CLI) when preparing a bundle for a public GitHub issue.

## Building & Testing

```sh
# Build Universal2 dist/PatchCraft Diagnostics.app (ad-hoc signed for local testing)
make app

# Build, Developer ID sign (Hardened Runtime), Apple-notarize, staple, and package .zip + .dmg + SHA256SUMS.txt
./scripts/build-app.sh --release --notarize --zip --dmg

# Run zsh syntax check, Objective-C runner tests, and Python end-to-end triage tests
make test
```

## Support

Optional support is welcome via [GitHub Sponsors](https://github.com/sponsors/cook0001) or [Ko-fi](https://ko-fi.com/patchcraft).

## License

PatchCraft Diagnostics is licensed under the BSD 3-Clause License (see `LICENSE`).

Portions of `collector/Collect-PatchCraft-Diagnostics.command` include software developed by Albert Steinhof and BridgePatcher contributors (adapted from `bridgepatcher/BridgePatcher` PR #956) under BSD 4-Clause terms (see `THIRD-PARTY-NOTICES.txt`).
