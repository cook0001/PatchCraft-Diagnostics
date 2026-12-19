## Summary & Root Cause

Describe the problem being solved, the underlying root cause, and what this PR changes.

## Privacy, Cryptography & Safety Impact

List which security boundaries this change touches (for example: read-only collection / read-only EFI mounting, mandatory PII/Wi-Fi/iCloud/username redaction, `--redact-identifiers` hardware-ID scrubbing, `.pcenc` v1 encryption & pinned RSA recipient public key parity, ephemeral Device Flow auth, `triage_bundle.py` zip-bomb/symlink/binary checks and `0644` extraction, or macOS 10.13 / RecoveryOS `zsh` compatibility) and explain how those invariants remain intact.

## Verification

Check every command you ran locally and summarize the real output:

- [ ] `zsh -n collector/Collect-PatchCraft-Diagnostics.command`
- [ ] `bash -n scripts/build-app.sh`
- [ ] `make test` (macOS)
- [ ] `make app` (macOS Universal2 build + `codesign --verify --deep --strict`)
- [ ] `python3 -m unittest discover -s tests -v`
- [ ] `python3 .github/scripts/check_agent_policy.py --root .`

**Not verified locally:** (Explicitly state what could not be verified, such as RecoveryOS Terminal testing, macOS 10.13–10.15, or live upload to `logs.patchcraft.dev`.)

## AI Assistance Disclosure

State honestly whether an AI coding agent was used to draft, analyze, or modify any part of this PR. If yes, note which parts it assisted with and confirm that you reviewed and understand every changed line.

## Pre-Merge Checklist

- [ ] Redaction rules, pinned recipient public key parity, and `triage_bundle.py` safety checks remain intact.
- [ ] No private `.pem` decryption keys or real user diagnostic logs are included.
- [ ] `AGENTS.md`, `CLAUDE.md`, `.github/copilot-instructions.md`, and `.github/CODEOWNERS` are intact.
- [ ] Unit or integration tests under `tests/` were added or updated for behavioral changes.
