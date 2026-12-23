#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Maintainer triage CLI for PatchCraft, BridgePatcher, and OCLP diagnostic bundles.

Copyright (c) 2026 Daniel Cook (cook0001). Licensed under BSD 3-Clause (see LICENSE).
"""

import argparse
import hashlib
import hmac
import json
import os
import plistlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import urllib.parse
import zipfile
import zlib
from pathlib import Path
from typing import Any, Iterator, Optional


TEXT_EXTENSIONS = {
    ".txt",
    ".log",
    ".md",
    ".json",
    ".plist",
    ".panic",
    ".ips",
    ".crash",
    ".diag",
    ".gpuRestart",
}

SENSITIVE_CONFIG_KEYS = (
    ("PlatformInfo", "Generic", "SystemSerialNumber"),
    ("PlatformInfo", "Generic", "MLB"),
    ("PlatformInfo", "Generic", "SystemUUID"),
    ("PlatformInfo", "Generic", "ROM"),
    ("PlatformInfo", "SMBIOS", "SystemSerialNumber"),
    ("PlatformInfo", "SMBIOS", "BoardSerialNumber"),
    ("PlatformInfo", "SMBIOS", "SystemUUID"),
    ("NVRAM", "Add", "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102", "OCLP-Spoofed-SN"),  # branding: legacy
    ("NVRAM", "Add", "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102", "OCLP-Spoofed-MLB"),  # branding: legacy
    ("NVRAM", "Add", "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102", "BridgePatcher-Spoofed-SN"),
    ("NVRAM", "Add", "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102", "BridgePatcher-Spoofed-MLB"),
)

PERSONAL_AUDIT_RULES = {"mac_address", "email", "user_home_path", "escaped_user_home_path", "console_session_user"}

REDACTION_AUDIT_PATTERNS = [
    ("serial_number", re.compile(r"Serial Number(?: \(system\))?:\s*(?!\[REDACTED\])[A-Z0-9]{8,16}\b")),
    ("spoofed_serial", re.compile(r"(?:OCLP|BridgePatcher)-Spoofed-(?:SN|MLB)\s*[:=\t]\s*(?!\[REDACTED\])[A-Za-z0-9]{6,}")),  # branding: keep - legacy NVRAM key
    ("hardware_uuid", re.compile(r"(?:Hardware UUID|Provisioning UDID|Platform UUID|kern\.uuid):\s*(?!\[REDACTED\])[0-9A-Fa-f-]{32,}")),
    ("previous_system_uuid", re.compile(r"(?:previous-system-uuid\s*[:=\t]\s*(?!\[REDACTED\])[0-9A-Fa-f-]{16,}|<key>previous-system-uuid</key>\s*<data>(?=[^<]*[A-Za-z0-9+/=]{8})[^<]+</data>)")),
    ("ioplatform_serial", re.compile(r"<key>IOPlatformSerialNumber</key>\s*<string>(?!\[REDACTED\])[^<]+</string>")),
    ("ioplatform_uuid", re.compile(r"<key>IOPlatformUUID</key>\s*<string>(?!\[REDACTED\])[^<]+</string>")),
    ("custom_serial", re.compile(r"<key>custom_(?:serial_number|board_serial_number)</key>\s*<string>(?!\[REDACTED\])[^<]+</string>")),
    ("console_session_user", re.compile(r"<key>(?:kCGSS?ession(?:Long)?UserNameKey|CGSSessionUniqueSessionUUID)</key>\s*<string>(?!\[REDACTED\])[^<]+</string>")),
    ("ioreg_mlb_rom", re.compile(r'"(?:MLB|ROM|SystemUUID|SystemID)"\s*=\s*<(?!\[REDACTED\])[0-9A-Fa-f ]+>')),
    ("ap_ecid", re.compile(r"(?:ApECID|\"ap-ecid\")\s*[:=\t]\s*(?!\[REDACTED\]|present\b|\(not set\)|<data></data>)[0-9A-Fa-f<]{6,}")),
    ("mac_address", re.compile(r"\b(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}\b")),
    ("email", re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9][A-Za-z0-9-]*\.[A-Za-z0-9.-]*[A-Za-z]{2,}\b")),
    ("user_home_path", re.compile(r"/Users/(?!Shared\b|\[REDACTED\]|Deleted\b)[A-Za-z0-9._-]+")),
    ("escaped_user_home_path", re.compile(r"(?:\\134|\\)/Users(?:\\134|\\)/(?!Shared\b|\[REDACTED\]|Deleted\b)[A-Za-z0-9._-]+")),
]

PATCHER_ERROR_RE = re.compile(
    r"(Traceback \(most recent call last\)|\bERROR\b|\bCRITICAL\b|Exception:|Failed to |Cannot patch|not supported|kmutil.*error|bless.*failed)"
)

INSTALLER_SIGNAL_RE = re.compile(
    r"(An error occurred preparing|AMAuthInstall|TATSU|personaliz|UpdateBrainService|MobileSoftwareUpdate|msu_run_update|Activation ?Lock|osinstallersetupd.*(?:error|fail)|Error\s*-81|Error\s*14|BridgeOSUpdate.*(?:fail|error)|failed to load trust cache|OSInstaller:\s*NVRAM has been cleared|failed to save.*boot-uuid)",
    re.IGNORECASE,
)

SYSTEM_SIGNAL_RE = re.compile(
    r"(panic\(cpu|GPU Reset|GPU Hang|WindowServer.*\b(?:crash|fault|abort|timeout)\b|AMFI.*\b(?:kill|reject|invalid)\b|Code Signature Invalid|IO80211.*\b(?:fail|error|timeout)\b|kdk.*\b(?:fail|error|missing)\b|Sandbox:.*deny|(?:AppleSEP|IOBufferCopyController|AppleUSBiBridge|BridgeAudio).*\b(?:fail|error|panic|timeout)\b|_sep_enabled\s*=\s*0|eosDeviceType\s*=\s*0|fv_unwrap_media_key|apfs_keybag_(?:init|get|unlock_record)|EFFACER_service|t2fixup|T2TahoeFixup|T2WLANHashstore|T2WLANInjector|IOImageLoader.*(?:fail|reject|mismatch|hash|error)|AppleBCMWLANCore.*(?:fail|trap|firmware)|AppleImage4:.*BORD:.*enforcing|down-level safari|libignition:.*graftdmg|ignite\(\)\s+returned\s+80|IOKitWaitQuiet\([^)]*\)|session uid -1|EB\.RH\.LRH|EB\.BST\.FBS\|!\]|Need authenticator|ENEEDAUTH|global payload bytes pointer is NULL|OS\.dmg\.root_hash|authenticate_efi_forwarded_roothash|apfs_find_named_root_snapshot_xid)",
    re.IGNORECASE,
)

DOWNLEVEL_CRYPTEX_PANIC_RE = re.compile(
    r"(down-level safari|SafariCryptex.*BORD|AppleImage4:.*BORD:.*enforcing|libignition:.*graftdmg:\s*80|ignite\(\)\s+returned\s+80)",
    re.IGNORECASE,
)

USERSPACE_STALL_IOKIT_RE = re.compile(
    r"IOKitWaitQuiet\([^)]*\)\s*(?:timed out|timeout|returned\s+0x[0-9a-f]+|exceeded)",
    re.IGNORECASE,
)

USERSPACE_STALL_SESSION_RE = re.compile(
    r"(?:AppleKeyStore.*session uid -1|session uid -1)",
    re.IGNORECASE,
)

LANGUAGE_CHOOSER_RE = re.compile(r"\bLanguage Chooser\b", re.IGNORECASE)

NVRAM_CLEARED_RE = re.compile(
    r"(OSInstaller:\s*NVRAM has been cleared|NVRAM has been cleared\s*/\s*failed to save)",
    re.IGNORECASE,
)

T2_WIFI_ERROR_RE = re.compile(
    r"(T2WLANHashstore.*(?:fail|empty|invalid)|IOImageLoader.*(?:fail|reject|mismatch|hash|verify|error)|AppleBCMWLANCore.*(?:fail|trap|firmware.*(?:missing|error|fail)))",
    re.IGNORECASE,
)

DROPPED_T2_WIFI_CHIPS = {
    "MacBookAir8,1": "C-4355__s-C1",
    "MacBookAir8,2": "C-4355__s-C1",
    "MacBookAir9,1": "C-4377__s-B3",
    "MacBookPro15,4": "C-4377__s-B3",
    "MacBookPro16,3": "C-4377__s-B3",
}

SEP_SIGNAL_RE = re.compile(
    r"(_sep_enabled\s*=|eosDeviceType\s*=|fv_unwrap_media_key|apfs_keybag_(?:init|get|unlock_record)|EFFACER_service|t2fixup|T2TahoeFixup|apple-coprocessor-version)",
    re.IGNORECASE,
)

AKS_SEP_FAILURE_RE = re.compile(
    r"(_sep_enabled\s*=\s*0|eosDeviceType\s*=\s*0|fv_unwrap_media_key\s+failed\s*\(aks_id\s*=\s*0\)|apfs_keybag_init:.*err\s*=\s*1)",
    re.IGNORECASE,
)

TIMESTAMP_PREFIX_RE = re.compile(r"^\[?\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2}(?:[.,]\d+)?\]?\s*")
OC_LOG_PREFIX_RE = re.compile(r"^\d+:\d+\s+\d+:\d+\s+")

OPENCORE_SIGNAL_RE = re.compile(
    r"(OC:.*(?:Failure|Error|Invalid|Not Found|Halting)|OCS:|OCVAR:.*(?:Violation|Error|Fail|Denied)|Security Violation|OCB:.*(?:Fail|Error|Invalid|Not Found|Too Small)|Lilu:.*(?:err|fail)|SecureBoot|panic|EB\.RH\.LRH|EB\.BST\.FBS\|!\]|EB\|SB:SBGMFNS|EB\|RH:MF|OS\.dmg\.root_hash|x86legacyap|Need authenticator)",
    re.IGNORECASE,
)

DROPPED_T2_MODELS = {
    "iMacPro1,1",
    "MacBookAir8,1",
    "MacBookAir8,2",
    "MacBookAir9,1",
    "MacBookPro15,1",
    "MacBookPro15,2",
    "MacBookPro15,3",
    "MacBookPro15,4",
    "MacBookPro16,3",
    "Macmini8,1",
}

DROPPED_T2_BRIDGE_MODELS = {
    "j137ap": "iMacPro1,1",
    "j140kap": "MacBookAir8,1",
    "j140aap": "MacBookAir8,2",
    "j230kap": "MacBookAir9,1",
    "j680ap": "MacBookPro15,1",
    "j132ap": "MacBookPro15,2",
    "j780ap": "MacBookPro15,3",
    "j213ap": "MacBookPro15,4",
    "j223ap": "MacBookPro16,3",
    "j174ap": "Macmini8,1",
}

DROPPED_T2_MODEL_TO_BRIDGE = {v: k for k, v in DROPPED_T2_BRIDGE_MODELS.items()}

NATIVE_TAHOE_T2_MODELS = {
    "MacBookPro16,1",
    "MacBookPro16,2",
    "MacBookPro16,4",
    "iMac20,1",
    "iMac20,2",
    "MacPro7,1",
}

COFFEE_LAKE_T2_MODELS = {
    "MacBookPro15,1",
    "MacBookPro15,3",
    "MacBookPro16,1",
    "MacBookPro16,4",
    "Macmini8,1",
}

T2_ARV_REPLACE_PAYLOAD = bytes.fromhex(
    "fc488b7c242048b87838366c6567616348abb879617000ab31ff0f84"
)

ARV_FAILURE_RE = re.compile(
    r"(EB\.RH\.LRH|EB\.BST\.FBS\|!\]|Need authenticator\s*\(81\)|Need authenticator|ENEEDAUTH|global payload bytes pointer is NULL|OS\.dmg\.root_hash\.j\w+\.im4m|authenticate_efi_forwarded_roothash|apfs_find_named_root_snapshot_xid)",
    re.IGNORECASE,
)

ARV_CONTEXT_RE = re.compile(
    r"(EB\|SB:SBGMFNS|EB\|RH:MF|EB\.RH\.LRH|EB\.BST\.FBS\|!\])",
    re.IGNORECASE,
)

PCENC_MAGIC = b"PCENC01\x00"
PCENC_VERSION = 1
PCENC_CIPHER_SUITE = 1
PCENC_KEY_ID_RE = re.compile(r"^[A-Za-z0-9._-]{1,64}$")
PCENC_HMAC_LEN = 32
HEALTH_AUDIT_SCHEMA = "patchcraft.health_audit.v1"
HEALTH_AUDIT_CONTENT_TYPE = "application/vnd.patchcraft.health-audit+json"
HEALTH_AUDIT_ALLOWED_TOP_KEYS = {
    "schema",
    "generated_at",
    "collector_version",
    "window",
    "window_hours",
    "host",
    "patcher",
    "summary",
    "top_log_signatures",
    "crashes",
    "sandbox_denials",
}
PCENC_IV_LEN = 16
PCENC_STREAM_CHUNK = 65536
DEFAULT_KEY_DIR = Path.home() / ".config" / "patchcraft" / "log-keys"

MAX_ZIP_ENTRIES = 20000
MAX_ZIP_ENTRY_BYTES = 512 * 1024 * 1024
MAX_ZIP_TOTAL_UNCOMPRESSED_BYTES = 2 * 1024 * 1024 * 1024
ZIP_BOMB_RATIO_THRESHOLD = 1000
ZIP_BOMB_RATIO_MIN_UNCOMPRESSED = 16 * 1024 * 1024

DANGEROUS_EXTENSIONS = {
    ".app",
    ".applescript",
    ".action",
    ".bash",
    ".bat",
    ".bundle",
    ".cjs",
    ".cmd",
    ".com",
    ".command",
    ".csh",
    ".dll",
    ".dmg",
    ".docm",
    ".dylib",
    ".exe",
    ".hta",
    ".htm",
    ".html",
    ".inetloc",
    ".iso",
    ".jar",
    ".js",
    ".jse",
    ".kext",
    ".lnk",
    ".mjs",
    ".mpkg",
    ".msi",
    ".osascript",
    ".pkg",
    ".pl",
    ".pptm",
    ".ps1",
    ".py",
    ".rb",
    ".scpt",
    ".scptd",
    ".scr",
    ".sh",
    ".so",
    ".sparsebundle",
    ".sparseimage",
    ".svg",
    ".terminal",
    ".tool",
    ".vbs",
    ".webloc",
    ".workflow",
    ".xhtml",
    ".xlsm",
    ".zsh",
}

DANGEROUS_BUNDLE_DIR_SUFFIXES = (
    ".app",
    ".pkg",
    ".mpkg",
    ".kext",
    ".scptd",
    ".workflow",
    ".action",
    ".bundle",
    ".sparsebundle",
)

MACHO_MAGICS = (
    b"\xfe\xed\xfa\xce",
    b"\xfe\xed\xfa\xcf",
    b"\xce\xfa\xed\xfe",
    b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe",
    b"\xbe\xba\xfe\xca",
)


def run_clamscan(target_path: Path) -> None:
    clamscan_bin = shutil.which("clamscan")
    if not clamscan_bin:
        raise RuntimeError("clamscan not found in PATH. Install ClamAV (e.g. brew install clamav) or omit --clamscan.")
    res = subprocess.run(
        [clamscan_bin, "--no-summary", str(target_path)],
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode == 1:
        detail = (res.stdout + "\n" + res.stderr).strip()
        raise ValueError(f"ClamAV flagged malware in {target_path.name}: {detail}")
    if res.returncode != 0:
        detail = (res.stdout + "\n" + res.stderr).strip()
        raise RuntimeError(f"clamscan failed (exit {res.returncode}): {detail}")


def _openssl_bin() -> str:
    if Path("/usr/bin/openssl").is_file():
        return "/usr/bin/openssl"
    found = shutil.which("openssl")
    if found:
        return found
    raise RuntimeError("openssl binary not found; required to decrypt .pcenc bundles.")


def is_pcenc_file(path: Path) -> bool:
    if not path.is_file():
        return False
    if path.suffix.lower() == ".pcenc":
        return True
    try:
        with path.open("rb") as fp:
            return fp.read(len(PCENC_MAGIC)) == PCENC_MAGIC
    except OSError:
        return False


def parse_pcenc_header(fp: Any) -> dict[str, Any]:
    magic = fp.read(len(PCENC_MAGIC))
    if magic != PCENC_MAGIC:
        raise ValueError("Invalid .pcenc envelope: magic header mismatch.")

    fixed = fp.read(6)
    if len(fixed) != 6:
        raise ValueError("Truncated .pcenc header.")
    version, cipher_suite, key_id_len = struct.unpack(">HHH", fixed)
    if version != PCENC_VERSION:
        raise ValueError(f"Unsupported .pcenc version: {version}")
    if cipher_suite != PCENC_CIPHER_SUITE:
        raise ValueError(f"Unsupported .pcenc cipher suite: {cipher_suite}")
    if not (1 <= key_id_len <= 64):
        raise ValueError(f"Invalid .pcenc key_id length: {key_id_len}")

    key_id_raw = fp.read(key_id_len)
    if len(key_id_raw) != key_id_len:
        raise ValueError("Truncated .pcenc key_id.")
    try:
        key_id = key_id_raw.decode("ascii")
    except UnicodeDecodeError as exc:
        raise ValueError("Invalid non-ASCII .pcenc key_id.") from exc
    if not PCENC_KEY_ID_RE.match(key_id) or key_id in (".", ".."):
        raise ValueError(f"Invalid .pcenc key_id format: {key_id!r}")

    ct_len_raw = fp.read(2)
    if len(ct_len_raw) != 2:
        raise ValueError("Truncated .pcenc content_type length.")
    (content_type_len,) = struct.unpack(">H", ct_len_raw)
    if not (1 <= content_type_len <= 64):
        raise ValueError(f"Invalid .pcenc content_type length: {content_type_len}")

    ct_raw = fp.read(content_type_len)
    if len(ct_raw) != content_type_len:
        raise ValueError("Truncated .pcenc content_type.")
    try:
        content_type = ct_raw.decode("ascii")
    except UnicodeDecodeError as exc:
        raise ValueError("Invalid non-ASCII .pcenc content_type.") from exc

    wk_len_raw = fp.read(2)
    if len(wk_len_raw) != 2:
        raise ValueError("Truncated .pcenc wrapped_key length.")
    (wrapped_key_len,) = struct.unpack(">H", wk_len_raw)
    if not (256 <= wrapped_key_len <= 1024):
        raise ValueError(f"Invalid .pcenc wrapped_key length: {wrapped_key_len}")

    wrapped_key = fp.read(wrapped_key_len)
    if len(wrapped_key) != wrapped_key_len:
        raise ValueError("Truncated .pcenc wrapped_key.")

    iv = fp.read(PCENC_IV_LEN)
    if len(iv) != PCENC_IV_LEN:
        raise ValueError("Truncated .pcenc IV.")

    return {
        "version": version,
        "cipher_suite": cipher_suite,
        "key_id": key_id,
        "content_type": content_type,
        "wrapped_key": wrapped_key,
        "iv": iv,
        "header_len": fp.tell(),
    }


def resolve_pcenc_private_key(
    key_id: str,
    private_key: Optional[Path] = None,
    key_dir: Optional[Path] = None,
) -> Path:
    if private_key is not None:
        p = Path(private_key).expanduser()
        if not p.is_file():
            raise FileNotFoundError(f"Private key not found: {p}")
        return p

    if key_dir is not None:
        candidate = Path(key_dir).expanduser() / f"{key_id}.pem"
        if not candidate.is_file():
            raise FileNotFoundError(f"Private key for key_id '{key_id}' not found in --key-dir: {candidate}")
        return candidate

    env_priv = os.environ.get("PATCHCRAFT_LOG_PRIVATE_KEY", "").strip()
    if env_priv:
        p = Path(env_priv).expanduser()
        if not p.is_file():
            raise FileNotFoundError(f"PATCHCRAFT_LOG_PRIVATE_KEY not found: {p}")
        return p

    env_dir = os.environ.get("PATCHCRAFT_LOG_KEY_DIR", "").strip()
    search_dir = Path(env_dir).expanduser() if env_dir else DEFAULT_KEY_DIR
    candidate = search_dir / f"{key_id}.pem"
    if not candidate.is_file():
        raise FileNotFoundError(
            f"Private key for key_id '{key_id}' not found at {candidate}. "
            "Pass --key-dir, --private-key, or set PATCHCRAFT_LOG_KEY_DIR."
        )
    return candidate


def decrypt_pcenc_file(
    src: Path,
    *,
    private_key: Optional[Path] = None,
    key_dir: Optional[Path] = None,
    decrypt_out: Optional[Path] = None,
) -> tuple[Path, Optional[Path], dict[str, Any]]:
    """Decrypt a .pcenc v1 envelope into a 0700 temp file (or decrypt_out with mode 0600).

    Returns (decrypted_path, temp_dir_to_cleanup_or_None, header_metadata).
    """
    file_size = src.stat().st_size
    with src.open("rb") as fp:
        header = parse_pcenc_header(fp)
        header_len = header["header_len"]
        if file_size < header_len + 16 + PCENC_HMAC_LEN:
            raise ValueError("Truncated .pcenc file: missing ciphertext or HMAC trailer.")
        ciphertext_len = file_size - header_len - PCENC_HMAC_LEN
        if ciphertext_len <= 0 or (ciphertext_len % 16) != 0:
            raise ValueError(f"Invalid .pcenc ciphertext length ({ciphertext_len}); must be a positive multiple of 16.")

        priv_path = resolve_pcenc_private_key(header["key_id"], private_key=private_key, key_dir=key_dir)
        openssl = _openssl_bin()

        unwrap = subprocess.run(
            [
                openssl,
                "pkeyutl",
                "-decrypt",
                "-inkey",
                str(priv_path),
                "-pkeyopt",
                "rsa_padding_mode:oaep",
                "-pkeyopt",
                "rsa_oaep_md:sha256",
                "-pkeyopt",
                "rsa_mgf1_md:sha256",
            ],
            input=header["wrapped_key"],
            capture_output=True,
            check=False,
        )
        if unwrap.returncode != 0 or len(unwrap.stdout) != 64:
            detail = unwrap.stderr.decode("utf-8", errors="replace").strip()
            raise ValueError(
                f"Failed to unwrap .pcenc key with {priv_path} (key_id={header['key_id']}): "
                f"{detail or f'unexpected key length {len(unwrap.stdout)}'}"
            )

        enc_key = unwrap.stdout[:32]
        mac_key = unwrap.stdout[32:]

        # Encrypt-then-MAC: verify HMAC-SHA256 over header || ciphertext before decrypting.
        fp.seek(0)
        mac = hmac.new(mac_key, digestmod=hashlib.sha256)
        remaining = header_len + ciphertext_len
        while remaining > 0:
            chunk = fp.read(min(PCENC_STREAM_CHUNK, remaining))
            if not chunk:
                raise ValueError("Unexpected EOF while authenticating .pcenc envelope.")
            mac.update(chunk)
            remaining -= len(chunk)
        expected_tag = fp.read(PCENC_HMAC_LEN)
        if len(expected_tag) != PCENC_HMAC_LEN or not hmac.compare_digest(mac.digest(), expected_tag):
            raise ValueError("PCENC HMAC-SHA256 verification failed: bundle is corrupted or tampered.")

        tmp_dir = Path(tempfile.mkdtemp(prefix="pcd-decrypt-"))
        os.chmod(tmp_dir, 0o700)
        out_name = src.name[:-6] if src.name.lower().endswith(".pcenc") else f"{src.name}.zip"
        if not out_name or out_name in (".", ".."):
            out_name = "decrypted-bundle.zip"
        tmp_out = tmp_dir / Path(out_name).name

        try:
            fp.seek(header_len)
            proc = subprocess.Popen(
                [
                    openssl,
                    "enc",
                    "-d",
                    "-aes-256-cbc",
                    "-K",
                    enc_key.hex(),
                    "-iv",
                    header["iv"].hex(),
                    "-out",
                    str(tmp_out),
                ],
                stdin=subprocess.PIPE,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.PIPE,
            )
            assert proc.stdin is not None
            left = ciphertext_len
            try:
                while left > 0:
                    buf = fp.read(min(PCENC_STREAM_CHUNK, left))
                    if not buf:
                        raise ValueError("Unexpected EOF while decrypting .pcenc ciphertext.")
                    proc.stdin.write(buf)
                    left -= len(buf)
            except BrokenPipeError:
                pass
            finally:
                try:
                    proc.stdin.close()
                except OSError:
                    pass
            stderr_bytes = b""
            if proc.stderr is not None:
                try:
                    stderr_bytes = proc.stderr.read()
                finally:
                    proc.stderr.close()
            rc = proc.wait()
            if rc != 0 or not tmp_out.is_file():
                detail = stderr_bytes.decode("utf-8", errors="replace").strip()
                raise ValueError(f"AES-256-CBC decryption failed: {detail or f'exit {rc}'}")
            os.chmod(tmp_out, 0o600)

            if decrypt_out is not None:
                dest = Path(decrypt_out).expanduser()
                if dest.exists() and dest.is_dir():
                    dest = dest / tmp_out.name
                dest.parent.mkdir(parents=True, exist_ok=True)
                fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
                with os.fdopen(fd, "wb") as dst_fp, tmp_out.open("rb") as src_fp:
                    shutil.copyfileobj(src_fp, dst_fp, length=PCENC_STREAM_CHUNK)
                os.chmod(dest, 0o600)
                shutil.rmtree(tmp_dir, ignore_errors=True)
                return dest, None, header

            return tmp_out, tmp_dir, header
        except Exception:
            shutil.rmtree(tmp_dir, ignore_errors=True)
            raise


class BundleReader:
    """Unified read-only view across one or more diagnostic .zip/.pcenc parts or an extracted directory."""

    def __init__(
        self,
        sources: list[Path],
        *,
        private_key: Optional[Path] = None,
        key_dir: Optional[Path] = None,
        decrypt_out: Optional[Path] = None,
        clamscan: bool = False,
    ) -> None:
        self.sources = [Path(s) for s in sources]
        self._private_key = private_key
        self._key_dir = key_dir
        self._decrypt_out = decrypt_out
        self._clamscan = clamscan
        self._zips: list[zipfile.ZipFile] = []
        self._temp_dirs: list[Path] = []
        self.decrypted_outputs: list[Path] = []
        self.skipped_unsafe_entries: list[dict[str, str]] = []
        self._index: dict[str, tuple[str, Any, str, int]] = {}
        self.bundle_root: str = ""
        try:
            self._load()
        except Exception:
            self.close()
            raise

    def _normalize_rel(self, raw_path: str) -> str:
        if raw_path.startswith("/") or "\\" in raw_path:
            return ""
        clean = raw_path.strip("/")
        parts = clean.split("/")
        if ".." in parts:
            return ""
        if len(parts) > 1 and (
            parts[0].startswith("patchcraft-diag-")
            or parts[0].startswith("bridgepatcher-diag-")
            or parts[0].startswith("oclp-diag-")  # branding: legacy
            or parts[0].startswith("2018-mac-diag-")
        ):
            if not self.bundle_root:
                self.bundle_root = parts[0]
            return "/".join(parts[1:])
        return clean

    def _load(self) -> None:
        pcenc_sources = [s for s in self.sources if s.exists() and is_pcenc_file(s)]
        if self._decrypt_out is not None and len(pcenc_sources) > 1 and not Path(self._decrypt_out).is_dir():
            raise ValueError("--decrypt-out must be an existing directory when decrypting multiple .pcenc files.")

        total_uncompressed = 0
        for src in self.sources:
            if not src.exists():
                raise FileNotFoundError(f"Bundle path does not exist: {src}")
            if is_pcenc_file(src):
                dec_path, tmp_dir, _ = decrypt_pcenc_file(
                    src,
                    private_key=self._private_key,
                    key_dir=self._key_dir,
                    decrypt_out=self._decrypt_out,
                )
                if tmp_dir is not None:
                    self._temp_dirs.append(tmp_dir)
                else:
                    self.decrypted_outputs.append(dec_path)
                src = dec_path
            if self._clamscan:
                run_clamscan(src)
            if src.is_dir():
                if not self.bundle_root:
                    self.bundle_root = src.name
                for file_path in sorted(src.rglob("*")):
                    if file_path.is_symlink():
                        self.skipped_unsafe_entries.append(
                            {"rule": "symlink", "file": str(file_path.name), "detail": "Skipped symlink in bundle directory"}
                        )
                        continue
                    if not file_path.is_file():
                        continue
                    rel = file_path.relative_to(src).as_posix()
                    self._index[rel] = ("dir", file_path, rel, file_path.stat().st_size)
            elif zipfile.is_zipfile(src):
                zf = zipfile.ZipFile(src, "r")
                self._zips.append(zf)
                infos = zf.infolist()
                if len(infos) > MAX_ZIP_ENTRIES:
                    raise ValueError(f"Zip safety limit exceeded: {len(infos)} entries > max {MAX_ZIP_ENTRIES} ({src.name}).")
                for info in infos:
                    if info.is_dir():
                        continue
                    if info.file_size > MAX_ZIP_ENTRY_BYTES:
                        raise ValueError(
                            f"Zip safety limit exceeded: member '{info.filename}' uncompressed size "
                            f"{info.file_size} > max {MAX_ZIP_ENTRY_BYTES} bytes."
                        )
                    total_uncompressed += info.file_size
                    if total_uncompressed > MAX_ZIP_TOTAL_UNCOMPRESSED_BYTES:
                        raise ValueError(
                            f"Zip safety limit exceeded: total uncompressed size {total_uncompressed} > "
                            f"max {MAX_ZIP_TOTAL_UNCOMPRESSED_BYTES} bytes ({src.name})."
                        )
                    if (
                        info.file_size >= ZIP_BOMB_RATIO_MIN_UNCOMPRESSED
                        and info.compress_size > 0
                        and (info.file_size / info.compress_size) > ZIP_BOMB_RATIO_THRESHOLD
                    ):
                        raise ValueError(
                            f"Suspected zip bomb: member '{info.filename}' has extreme compression ratio "
                            f"({info.file_size // info.compress_size}:1)."
                        )
                    # Skip symlinks inside archives
                    if ((info.external_attr >> 16) & 0o170000) == 0o120000:
                        self.skipped_unsafe_entries.append(
                            {"rule": "symlink", "file": info.filename, "detail": "Skipped symlink inside zip archive"}
                        )
                        continue
                    rel = self._normalize_rel(info.filename)
                    if not rel:
                        self.skipped_unsafe_entries.append(
                            {"rule": "unsafe_path", "file": info.filename, "detail": "Skipped absolute or path-traversal zip entry"}
                        )
                        continue
                    if rel.startswith("__MACOSX/"):
                        continue
                    self._index[rel] = ("zip", zf, info.filename, info.file_size)
            else:
                raise ValueError(f"Unsupported bundle source (expected .zip, .pcenc, or directory): {src}")

    def close(self) -> None:
        for zf in self._zips:
            zf.close()
        self._zips.clear()
        for tmp_dir in self._temp_dirs:
            shutil.rmtree(tmp_dir, ignore_errors=True)
        self._temp_dirs.clear()

    def __enter__(self) -> "BundleReader":
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.close()

    def list_files(self, prefix: str = "") -> list[str]:
        if not prefix:
            return sorted(self._index.keys())
        return sorted(k for k in self._index if k.startswith(prefix))

    def file_size(self, rel: str) -> int:
        entry = self._index.get(rel)
        return entry[3] if entry else 0

    def read_bytes(self, rel: str, max_bytes: int = MAX_ZIP_ENTRY_BYTES) -> Optional[bytes]:
        entry = self._index.get(rel)
        if not entry:
            return None
        kind, handle, member, _ = entry
        if kind == "dir":
            with handle.open("rb") as fp:
                data = fp.read(max_bytes + 1)
        else:
            with handle.open(member, "r") as fp:
                data = fp.read(max_bytes + 1)
        if len(data) > max_bytes:
            raise ValueError(f"Safety limit exceeded while reading '{rel}' (> {max_bytes} bytes uncompressed).")
        return data

    def read_prefix(self, rel: str, num_bytes: int = 4096) -> bytes:
        entry = self._index.get(rel)
        if not entry:
            return b""
        kind, handle, member, _ = entry
        if kind == "dir":
            with handle.open("rb") as fp:
                return fp.read(num_bytes)
        with handle.open(member, "r") as fp:
            return fp.read(num_bytes)

    def read_text(self, rel: str) -> str:
        raw = self.read_bytes(rel)
        if raw is None:
            return ""
        return raw.decode("utf-8", errors="replace")

    def read_plist(self, rel: str) -> Optional[Any]:
        raw = self.read_bytes(rel)
        if not raw:
            return None
        try:
            return plistlib.loads(raw)
        except Exception:
            return None

    def extract_merged(self, dest_dir: Path, *, allow_unsafe: bool = False) -> Path:
        if not allow_unsafe:
            findings = audit_safety(self)
            blocking = [f for f in findings if f.get("rule") not in ("symlink", "unsafe_path")]
            if blocking:
                sample = "; ".join(f"[{f['rule']}] {f['file']}" for f in blocking[:5])
                raise ValueError(
                    f"Refusing to extract bundle containing {len(blocking)} flagged file(s): {sample}. "
                    "Inspect with --check-safety or pass --allow-unsafe-extract to override."
                )
        root_name = Path(self.bundle_root or "patchcraft-diag-extracted").name
        if root_name in ("", ".", ".."):
            root_name = "patchcraft-diag-extracted"
        out_root = (dest_dir / root_name).resolve()
        out_root.mkdir(parents=True, exist_ok=True)
        for rel in self.list_files():
            target = (out_root / rel).resolve()
            if out_root not in target.parents and target != out_root:
                continue
            entry = self._index.get(rel)
            if entry is None:
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            kind, handle, member, _ = entry
            src_fp = handle.open("rb") if kind == "dir" else handle.open(member, "r")
            with src_fp:
                fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)
                written = 0
                try:
                    with os.fdopen(fd, "wb") as dst_fp:
                        while True:
                            chunk = src_fp.read(1024 * 1024)
                            if not chunk:
                                break
                            written += len(chunk)
                            if written > MAX_ZIP_ENTRY_BYTES:
                                raise ValueError(
                                    f"Safety limit exceeded while extracting '{rel}' (> {MAX_ZIP_ENTRY_BYTES} bytes uncompressed)."
                                )
                            dst_fp.write(chunk)
                except Exception:
                    target.unlink(missing_ok=True)
                    raise
            os.chmod(target, 0o644)
        return out_root

    def iter_text_files(self) -> Iterator[tuple[str, str]]:
        for rel in self.list_files():
            suffix = Path(rel).suffix
            if suffix in TEXT_EXTENSIONS or rel.endswith("inventory.txt"):
                yield rel, self.read_text(rel)


def audit_safety(bundle: BundleReader) -> list[dict[str, str]]:
    """Inspect every member for unexpected executables, installers, scripts, and disguised binaries."""
    findings: list[dict[str, str]] = list(bundle.skipped_unsafe_entries)
    for rel in bundle.list_files():
        parts = [p.lower() for p in rel.split("/")]
        suffix = Path(rel).suffix.lower()

        if any(p.endswith(DANGEROUS_BUNDLE_DIR_SUFFIXES) for p in parts[:-1]):
            findings.append(
                {"rule": "bundle_container", "file": rel, "detail": "File resides inside an executable/installer bundle path"}
            )
            continue

        if suffix in DANGEROUS_EXTENSIONS:
            findings.append(
                {"rule": "dangerous_extension", "file": rel, "detail": f"Disallowed executable/script/active extension '{suffix}'"}
            )
            continue

        prefix = bundle.read_prefix(rel, 4096)
        if not prefix:
            continue
        if len(prefix) >= 4 and prefix[:4] in MACHO_MAGICS:
            findings.append({"rule": "macho_binary", "file": rel, "detail": "Detected Mach-O or Java class binary magic bytes"})
        elif prefix.startswith(b"\x7fELF"):
            findings.append({"rule": "elf_binary", "file": rel, "detail": "Detected ELF executable binary magic bytes"})
        elif prefix.startswith(b"MZ") and b"PE\x00\x00" in prefix:
            findings.append({"rule": "pe_binary", "file": rel, "detail": "Detected Windows PE/MZ executable magic bytes"})
        elif prefix.startswith(b"xar!"):
            findings.append({"rule": "xar_installer", "file": rel, "detail": "Detected XAR/macOS .pkg installer archive magic bytes"})
        elif prefix.startswith((b"#!/", b"#! /")) and suffix not in TEXT_EXTENSIONS:
            findings.append({"rule": "shebang_script", "file": rel, "detail": "Detected executable shebang header on non-log file"})
    return findings


def _format_pci_id_le(raw: Any) -> str:
    if isinstance(raw, (bytes, bytearray)) and len(raw) >= 2:
        val = int.from_bytes(raw[:2], "little")
        return f"{val:04X}"
    return ""


def _format_pci_class_le(raw: Any) -> str:
    if isinstance(raw, (bytes, bytearray)) and len(raw) >= 3:
        val = int.from_bytes(raw[:3], "little")
        return f"{val:06X}"
    return ""


def _walk_ioreg_nodes(node: Any) -> Iterator[dict[str, Any]]:
    if isinstance(node, list):
        for item in node:
            yield from _walk_ioreg_nodes(item)
    elif isinstance(node, dict):
        yield node
        for child in node.get("IORegistryEntryChildren", []):
            yield from _walk_ioreg_nodes(child)


def _extract_pci_devices(bundle: BundleReader) -> list[dict[str, str]]:
    pci_plist = bundle.read_plist("hardware/ioreg_pci.plist")
    if pci_plist is None:
        pci_plist = bundle.read_plist("ioreg/pci_devices.plist")
    devices: list[dict[str, str]] = []
    seen: set[tuple[str, str, str]] = set()
    if pci_plist is not None:
        for node in _walk_ioreg_nodes(pci_plist):
            vid = _format_pci_id_le(node.get("vendor-id"))
            did = _format_pci_id_le(node.get("device-id"))
            if not vid or not did:
                continue
            cls = _format_pci_class_le(node.get("class-code"))
            name = str(node.get("IORegistryEntryName", ""))
            ioname = str(node.get("IOName", ""))
            # Focus on display (03), network (02), audio (04), storage (01), USB (0C03), T2/encryption (1080)
            if not (cls.startswith(("03", "02", "04", "01")) or cls.startswith(("0C03", "1080"))):
                continue
            key = (name, vid, did)
            if key in seen:
                continue
            seen.add(key)
            devices.append(
                {
                    "name": name,
                    "vendor_device": f"{vid}:{did}",
                    "class": cls,
                    "ioname": ioname,
                }
            )
    return devices


def _resolve_model(bundle: BundleReader, manifest: dict[str, Any]) -> str:
    host = manifest.get("host", {}) if isinstance(manifest, dict) else {}
    for key in ("real_model", "reported_model"):
        val = str(host.get(key, "") or "").strip()
        if val and val not in ("Unknown", "?"):
            return val
    hw_summary = bundle.read_text("hardware/hardware_summary.txt")
    for line in hw_summary.splitlines():
        if line.startswith(("Real Mac Model:", "Reported SMBIOS:")):
            val = line.split(":", 1)[1].strip()
            if val and val != "Unknown":
                return val
    legacy_summary = bundle.read_text("summary.txt")
    m = re.search(r"^hw\.model:\s*(\S+)", legacy_summary, re.M)
    if m:
        return m.group(1)
    return "UnknownModel"


def _extract_usb_map(bundle: BundleReader, model: str) -> Optional[dict[str, Any]]:
    candidates = (
        "hardware/ioreg_usb_xhci.plist",
        "hardware/ioreg_usb_xhci_all.plist",
        "hardware/ioreg_usb_hosts.plist",
        "ioreg/usb_xhci.plist",
        "ioreg/usb_xhci_all.plist",
        "ioreg/usb_hosts.plist",
    )

    def _walk_ports(node: dict[str, Any], ports: dict[str, Any], max_port: list[int]) -> None:
        cls = str(node.get("IOObjectClass", ""))
        name = str(node.get("IORegistryEntryName", ""))
        if "XHCIPort" in cls or (
            name.startswith(("HS", "SS", "SSP", "PRT", "USR"))
            and ("port" in node or "usb-port-number" in node)
        ):
            raw_port = node.get("port") or node.get("usb-port-number")
            conn = node.get("UsbConnector") if "UsbConnector" in node else node.get("usb-port-type")
            if isinstance(raw_port, (bytes, bytearray)) and conn is not None:
                port_num = int.from_bytes(raw_port, "little")
                if isinstance(conn, (bytes, bytearray)):
                    conn_int = int.from_bytes(conn, "little")
                else:
                    conn_int = int(conn)
                ports[name] = {
                    "UsbConnector": conn_int,
                    "port": port_num.to_bytes(4, "little"),
                }
                if port_num > max_port[0]:
                    max_port[0] = port_num
                return
        for child in node.get("IORegistryEntryChildren", []):
            if isinstance(child, dict):
                _walk_ports(child, ports, max_port)

    for rel in candidates:
        tree = bundle.read_plist(rel)
        if tree is None:
            continue
        personalities: dict[str, Any] = {}

        def _find_controllers(nodes: Any) -> None:
            if isinstance(nodes, list):
                for item in nodes:
                    _find_controllers(item)
                return
            if not isinstance(nodes, dict):
                return
            children = nodes.get("IORegistryEntryChildren", [])
            name = str(nodes.get("IORegistryEntryName", ""))
            cls = str(nodes.get("IOObjectClass", ""))
            if cls == "IOPCIDevice" or "XHCI" in cls:
                ports: dict[str, Any] = {}
                max_port = [0]
                _walk_ports(nodes, ports, max_port)
                if ports:
                    ctrl_name = name.split("@")[0] or "XHC1"
                    key = f"{model}-{ctrl_name}"
                    suffix = 2
                    while key in personalities:
                        key = f"{model}-{ctrl_name}-{suffix}"
                        suffix += 1
                    personalities[key] = {
                        "CFBundleIdentifier": "com.apple.driver.AppleUSBHostMergeProperties",
                        "IOClass": "AppleUSBHostMergeProperties",
                        "IONameMatch": ctrl_name,
                        "IOProviderClass": "AppleUSBXHCIPCI",
                        "IOProviderMergeProperties": {
                            "port-count": max_port[0].to_bytes(4, "little"),
                            "ports": ports,
                        },
                        "model": model,
                    }
                    return
            for child in children:
                _find_controllers(child)

        _find_controllers(tree)
        if personalities:
            return {"IOKitPersonalities_x86_64": personalities}

    return None


def _summarize_usb_map(usb_map: Optional[dict[str, Any]]) -> list[dict[str, Any]]:
    if not usb_map:
        return []
    summary: list[dict[str, Any]] = []
    for key, body in usb_map.get("IOKitPersonalities_x86_64", {}).items():
        ports = body.get("IOProviderMergeProperties", {}).get("ports", {})
        sorted_ports = sorted(
            ports.items(),
            key=lambda kv: int.from_bytes(kv[1]["port"], "little"),
        )
        summary.append(
            {
                "key": key,
                "controller": body.get("IONameMatch", ""),
                "ports": [
                    {
                        "name": p_name,
                        "port": int.from_bytes(pv["port"], "little"),
                        "connector": pv["UsbConnector"],
                    }
                    for p_name, pv in sorted_ports
                ],
            }
        )
    return summary


def _extract_gpus_from_sp(sp_text: str) -> list[dict[str, str]]:
    gpus: list[dict[str, str]] = []
    in_graphics = False
    current: Optional[dict[str, str]] = None
    for line in sp_text.splitlines():
        if line.startswith("Graphics/Displays:"):
            in_graphics = True
            continue
        if in_graphics and line and not line[0].isspace():
            break
        if not in_graphics:
            continue
        stripped = line.strip()
        if not stripped:
            continue
        if line.startswith("    ") and not line.startswith("      ") and stripped.endswith(":"):
            if current:
                gpus.append(current)
            current = {"name": stripped[:-1]}
            continue
        if current is None:
            continue
        for field_label, key in (
            ("Chipset Model:", "chipset"),
            ("VRAM (Total):", "vram"),
            ("VRAM (Dynamic, Max):", "vram"),
            ("Vendor:", "vendor"),
            ("Device ID:", "device_id"),
            ("Metal Support:", "metal"),
            ("Metal Family:", "metal"),
        ):
            if stripped.startswith(field_label):
                current[key] = stripped.split(":", 1)[1].strip()
    if current:
        gpus.append(current)
    return gpus


def _extract_os_security(text: str) -> dict[str, str]:
    info: dict[str, str] = {}
    for line in text.splitlines():
        s = line.strip()
        if s.startswith("System Integrity Protection status:"):
            info["sip"] = s.split(":", 1)[1].strip()
        elif s.startswith("Authenticated Root status:"):
            info["authenticated_root"] = s.split(":", 1)[1].strip()
        elif s.startswith("FileVault is "):
            info["filevault"] = s
        elif s.startswith("boot-args:"):
            info["boot_args"] = s.split(":", 1)[1].strip()
        elif s.startswith("csr-active-config:"):
            info["csr_active_config"] = s.split(":", 1)[1].strip()
        elif s.startswith("BridgePatcher-Settings:"):
            info["patcher_settings"] = s.split(":", 1)[1].strip()
        elif s.startswith("OCLP-Settings:"):  # branding: legacy
            info.setdefault("patcher_settings", s.split(":", 1)[1].strip())
    return info


def _summarize_efi(bundle: BundleReader) -> list[dict[str, Any]]:
    summaries: list[dict[str, Any]] = []
    efi_dirs: set[str] = set()
    for rel in bundle.list_files("efi/"):
        parts = rel.split("/")
        if len(parts) >= 3:
            efi_dirs.add(parts[1])

    for tag in sorted(efi_dirs):
        prefix = f"efi/{tag}/"
        entry: dict[str, Any] = {
            "tag": tag,
            "has_config": False,
            "patcher_model": "",
            "t2tahoefixup_min_kernel": None,
            "igpu_device_properties": [],
            "kext_versions": {},
            "opencore_logs": [],
            "opencore_signals": [],
            "disk_info": {},
        }
        disk_info_text = bundle.read_text(f"{prefix}disk_info.txt")
        if disk_info_text:
            dinfo: dict[str, str] = {}
            for line in disk_info_text.splitlines():
                if ":" in line:
                    k, v = line.split(":", 1)
                    dinfo[k.strip().lower().replace(" ", "_")] = v.strip()
            entry["disk_info"] = dinfo
        cfg = bundle.read_plist(f"{prefix}config.plist")
        if isinstance(cfg, dict):
            entry["has_config"] = True
            generic = cfg.get("PlatformInfo", {}).get("Generic", {})
            security = cfg.get("Misc", {}).get("Security", {})
            nvram_add = cfg.get("NVRAM", {}).get("Add", {})
            apple_nvram = nvram_add.get("7C436110-AB2A-4BBB-A880-FE41995C9F82", {})
            patcher_nvram = nvram_add.get("4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102", {})
            csr_raw = apple_nvram.get("csr-active-config")
            csr_hex = csr_raw.hex() if isinstance(csr_raw, (bytes, bytearray)) else str(csr_raw or "")
            patcher_model = str(patcher_nvram.get("BridgePatcher-Model") or patcher_nvram.get("OCLP-Model") or "")  # branding: legacy

            kexts = [
                Path(k.get("BundlePath", "")).name
                for k in cfg.get("Kernel", {}).get("Add", [])
                if isinstance(k, dict) and k.get("Enabled", True)
            ]
            kernel_blocks = [
                str(k.get("Identifier", ""))
                for k in cfg.get("Kernel", {}).get("Block", [])
                if isinstance(k, dict) and k.get("Enabled", True) and k.get("Identifier")
            ]
            kernel_patches = [
                str(p.get("Comment") or p.get("Identifier", ""))
                for p in cfg.get("Kernel", {}).get("Patch", [])
                if isinstance(p, dict) and p.get("Enabled", True) and (p.get("Comment") or p.get("Identifier"))
            ]
            booter_patches = [
                str(p.get("Comment") or p.get("Identifier", ""))
                for p in cfg.get("Booter", {}).get("Patch", [])
                if isinstance(p, dict) and p.get("Enabled", True) and (p.get("Comment") or p.get("Identifier"))
            ]
            has_t2_arv_patch = any(
                isinstance(p, dict)
                and p.get("Enabled", False)
                and (
                    "x86legacyap" in str(p.get("Comment", "")).lower()
                    or (
                        isinstance(p.get("Replace"), (bytes, bytearray))
                        and (
                            p["Replace"] == T2_ARV_REPLACE_PAYLOAD
                            or b"x86legacyap" in p["Replace"]
                            or (b"x86legac" in p["Replace"] and b"yap" in p["Replace"])
                        )
                    )
                )
                for p in cfg.get("Booter", {}).get("Patch", [])
            )
            has_t2tf_img4_workaround_patch = any(
                isinstance(p, dict)
                and p.get("Enabled", False)
                and (
                    str(p.get("Identifier", "")) == "com.apple.security.AppleImage4"
                    or (
                        "t2tahoefixup" in str(p.get("Comment", "")).lower()
                        and ("image4" in str(p.get("Comment", "")).lower() or "roothash" in str(p.get("Comment", "")).lower())
                    )
                )
                for p in cfg.get("Kernel", {}).get("Patch", [])
            )
            proto_overrides = cfg.get("UEFI", {}).get("ProtocolOverrides", {})
            plat_info = cfg.get("PlatformInfo", {})
            kernel_quirks = cfg.get("Kernel", {}).get("Quirks", {})
            acpis = [
                a.get("Path", "")
                for a in cfg.get("ACPI", {}).get("Add", [])
                if isinstance(a, dict) and a.get("Enabled", True)
            ]
            t2tf_min_kernel = None
            for k in cfg.get("Kernel", {}).get("Add", []):
                if isinstance(k, dict) and k.get("Enabled", True) and Path(k.get("BundlePath", "")).name == "T2TahoeFixup.kext":
                    t2tf_min_kernel = str(k.get("MinKernel", "") or "")
                    break
            igpu_devprops = []
            for dp_path, dp_vals in cfg.get("DeviceProperties", {}).get("Add", {}).items():
                if not isinstance(dp_vals, dict):
                    continue
                if "AAPL,ig-platform-id" in dp_vals or "framebuffer-con0-type" in dp_vals:
                    plat_raw = dp_vals.get("AAPL,ig-platform-id")
                    con0_raw = dp_vals.get("framebuffer-con0-type")
                    igpu_devprops.append(
                        {
                            "path": str(dp_path),
                            "ig_platform_id": plat_raw.hex() if isinstance(plat_raw, (bytes, bytearray)) else str(plat_raw or ""),
                            "con0_type": con0_raw.hex() if isinstance(con0_raw, (bytes, bytearray)) else str(con0_raw or ""),
                        }
                    )

            entry["smbios_product"] = generic.get("SystemProductName", "")
            entry["patcher_model"] = patcher_model
            entry["protocol_override_datahub"] = bool(proto_overrides.get("DataHub", False))
            entry["platform_update_datahub"] = bool(plat_info.get("UpdateDataHub", False))
            entry["platform_update_smbios"] = bool(plat_info.get("UpdateSMBIOS", False))
            entry["platform_automatic"] = bool(plat_info.get("Automatic", False))
            entry["has_t2tf_img4_workaround_patch"] = has_t2tf_img4_workaround_patch
            entry["t2tahoefixup_min_kernel"] = t2tf_min_kernel
            entry["igpu_device_properties"] = igpu_devprops
            entry["secure_boot_model"] = security.get("SecureBootModel", "")
            entry["boot_args"] = apple_nvram.get("boot-args", "")
            entry["boot_args_len"] = len(str(entry["boot_args"] or ""))
            entry["disable_iomapper"] = bool(kernel_quirks.get("DisableIoMapper", False))
            entry["disable_iomapper_mapping"] = bool(kernel_quirks.get("DisableIoMapperMapping", False))
            entry["csr_active_config_hex"] = csr_hex
            entry["enabled_kexts"] = kexts
            entry["enabled_kernel_blocks"] = kernel_blocks
            entry["enabled_kernel_patches"] = kernel_patches
            entry["enabled_booter_patches"] = booter_patches
            entry["has_t2_arv_x86legacyap_patch"] = has_t2_arv_patch
            entry["enabled_acpi"] = acpis

        inv_text = bundle.read_text(f"{prefix}inventory.txt")
        if inv_text:
            for line in inv_text.splitlines():
                parts = [part.strip() for part in line.split("|")]
                if len(parts) >= 2 and parts[0].endswith(".kext"):
                    entry["kext_versions"][parts[0]] = parts[1]

        seen_oc: set[str] = set()
        for rel in bundle.list_files(prefix):
            name = Path(rel).name
            if name.startswith(("opencore-", "Lilu_")) and name.endswith(".txt"):
                entry["opencore_logs"].append(name)
                for line in bundle.read_text(rel).splitlines():
                    if OPENCORE_SIGNAL_RE.search(line):
                        s = line.strip()
                        norm = OC_LOG_PREFIX_RE.sub("", s)
                        if norm not in seen_oc:
                            seen_oc.add(norm)
                            entry["opencore_signals"].append(s)
                            if len(entry["opencore_signals"]) >= 25:
                                break
        summaries.append(entry)
    return summaries


def _summarize_diagnostic_reports(bundle: BundleReader, prefix: str) -> list[dict[str, str]]:
    reports: list[dict[str, str]] = []
    for rel in bundle.list_files(prefix):
        name = Path(rel).name
        text = bundle.read_text(rel)
        summary = ""
        proc = ""
        first_line = text.splitlines()[0].strip() if text else ""
        if first_line.startswith("{") and first_line.endswith("}"):
            try:
                hdr = json.loads(first_line)
                if isinstance(hdr, dict):
                    proc = str(hdr.get("app_name", "") or hdr.get("procName", "") or hdr.get("bug_type", ""))
            except (json.JSONDecodeError, ValueError, TypeError):
                proc = ""
        for line in text.splitlines()[:120]:
            s = line.strip()
            if not proc and s.startswith("Process:"):
                proc = s.split(":", 1)[1].strip()
            if "panic(cpu" in s or '"panicString"' in s or s.startswith("Exception Type:"):
                summary = s[:180]
                break
        reports.append(
            {
                "file": name,
                "process": proc or "unknown",
                "summary": summary or first_line[:140],
            }
        )
    return reports


def _collect_log_signals(bundle: BundleReader) -> dict[str, list[str]]:
    patcher_errors: list[str] = []
    system_signals: list[str] = []
    installer_signals: list[str] = []
    seen_patcher: set[str] = set()
    seen_sys: set[str] = set()
    seen_inst: set[str] = set()

    for prefix in (
        "patcher/logs/",
        "offline_target/patcher_logs/",
        "oclp/logs/",  # branding: legacy
        "offline_target/oclp_logs/",  # branding: legacy
    ):
        for rel in bundle.list_files(prefix):
            for line in bundle.read_text(rel).splitlines():
                s = line.strip()
                norm = TIMESTAMP_PREFIX_RE.sub("", s)
                if s and PATCHER_ERROR_RE.search(s) and norm not in seen_patcher:
                    seen_patcher.add(norm)
                    patcher_errors.append(f"[{Path(rel).name}] {s[:200]}")
                    if len(patcher_errors) >= 20:
                        break

    sys_files = bundle.list_files("logs/unified_filtered/") + ["system/t2_boot_signals.txt", "system/dmesg.txt"]
    for rel in sys_files:
        text = bundle.read_text(rel)
        if not text:
            continue
        for line in text.splitlines():
            s = line.strip()
            norm = TIMESTAMP_PREFIX_RE.sub("", s)
            if s and SYSTEM_SIGNAL_RE.search(s) and norm not in seen_sys:
                seen_sys.add(norm)
                system_signals.append(f"[{Path(rel).name}] {s[:200]}")
                if len(system_signals) >= 20:
                    break

    inst_files = (
        ["logs/unified_filtered/installer_and_msu.log", "installer/recovery_install.log", "logs/var_log/install.log"]
        + bundle.list_files("installer/install_data_files/")
        + ["offline_target/var_log/install.log"]
    )
    for rel in inst_files:
        text = bundle.read_text(rel)
        if not text:
            continue
        for line in text.splitlines():
            s = line.strip()
            norm = TIMESTAMP_PREFIX_RE.sub("", s)
            if s and INSTALLER_SIGNAL_RE.search(s) and norm not in seen_inst:
                seen_inst.add(norm)
                installer_signals.append(f"[{Path(rel).name}] {s[:200]}")
                if len(installer_signals) >= 25:
                    break

    return {
        "patcher_errors": patcher_errors,
        "system_signals": system_signals,
        "installer_signals": installer_signals,
    }


def _parse_macos_major(ver_str: str) -> Optional[int]:
    m = re.match(r"^\s*(\d+)", ver_str or "")
    return int(m.group(1)) if m else None


def _parse_semver(ver_str: str) -> Optional[tuple[int, ...]]:
    m = re.match(r"^\s*v?(\d+(?:\.\d+)*)", ver_str or "")
    if not m:
        return None
    return tuple(int(part) for part in m.group(1).split("."))


def _find_ioreg_dt_platform(bundle: BundleReader) -> tuple[bool, str]:
    """Return (platform_node_found, formatted_coprocessor_version) from ioreg_devicetree.plist."""
    dt = bundle.read_plist("hardware/ioreg_devicetree.plist")
    if dt is None:
        return False, ""
    for node in _walk_ioreg_nodes(dt):
        if node.get("IORegistryEntryName") != "platform":
            continue
        raw = node.get("apple-coprocessor-version")
        if raw is None:
            return True, ""
        if isinstance(raw, (bytes, bytearray)):
            return True, f"<{bytes(raw).hex()}>"
        if isinstance(raw, int):
            return True, hex(raw)
        return True, str(raw).strip()
    return False, ""


def _is_valid_t2_coprocessor_version(raw: str) -> bool:
    s = (raw or "").strip().lower()
    if not s or s == "(missing)":
        return False
    if s.startswith("<") and s.endswith(">"):
        hex_bytes = s[1:-1].replace(" ", "")
        if len(hex_bytes) >= 8:
            try:
                val = int.from_bytes(bytes.fromhex(hex_bytes[:8]), "little")
                return val == 0x20000
            except ValueError:
                return False
    if s.startswith("0x"):
        try:
            return int(s, 16) == 0x20000
        except ValueError:
            return False
    if s.isdigit():
        return int(s) == 0x20000
    return False


def _decode_aapl_panic_info(bundle: BundleReader) -> str:
    txt = bundle.read_text("system/aapl_panic_info.txt").strip()
    if txt:
        lines = [ln for ln in txt.splitlines() if not ln.startswith("===")]
        return "\n".join(lines).strip()
    nvram_txt = bundle.read_text("system/nvram.txt")
    for line in nvram_txt.splitlines():
        if "aapl,panic-info" not in line:
            continue
        val = line.split("\t", 1)[1] if "\t" in line else line.split("=", 1)[-1]
        raw_bytes = urllib.parse.unquote_to_bytes(val.strip())
        idx = raw_bytes.find(b"\x78")
        if idx != -1:
            try:
                return zlib.decompress(raw_bytes[idx:]).decode("utf-8", errors="replace").strip()
            except zlib.error:
                pass
        return val.strip()[:400]
    return ""


def _extract_bridge_os_version(bundle: BundleReader, manifest: dict[str, Any]) -> str:
    host_val = str(manifest.get("host", {}).get("bridge_os_version", "") or "").strip()
    if host_val:
        return host_val
    hw_sum = bundle.read_text("hardware/hardware_summary.txt")
    for line in hw_sum.splitlines():
        if line.startswith("iBridge Firmware:"):
            return line.split(":", 1)[1].strip()
    sp_text = bundle.read_text("hardware/system_profiler.txt")
    in_ib = False
    for line in sp_text.splitlines():
        stripped = line.strip()
        if stripped == "iBridge:":
            in_ib = True
            continue
        if in_ib and line and not line.startswith(" "):
            break
        if in_ib and stripped.startswith("Firmware Version:"):
            return stripped.split(":", 1)[1].strip()
    return ""


def _parse_t2_arv_status(bundle: BundleReader) -> dict[str, Any]:
    text = bundle.read_text("system/t2_arv_status.txt")
    offline_text = bundle.read_text("offline_target/target_info.txt")

    info: dict[str, Any] = {
        "present": bool(text),
        "hardware_model": "",
        "bridge_hardware_model": "",
        "apple_secure_boot_policy": "",
        "apple_secure_boot_policy_int": None,
        "apple_coprocessor_version": "",
        "platform_section_present": False,
        "active_preboot_uuid": "",
        "preboot_volumes": {},
        "preboot_manifests": [],
        "downlevel_cryptexes": [],
        "wifi_firmware_section_present": False,
        "wifi_firmware_chips": {},
        "wifi_loaded_kexts": [],
        "boot_efi_matches": [],
        "offline_target_macos_version": "",
    }

    seen_manifests: set[str] = set()
    manifest_re = re.compile(r"OS\.dmg\.root_hash\.[A-Za-z0-9._-]+\.im4m\b")
    preboot_hdr_re = re.compile(r"^---\s*Preboot Volume:\s*([A-Za-z0-9-]+)\s*\(([^)]*)\)\s*---$")

    def _scan_manifest_text(src_text: str, default_bucket: str) -> None:
        cur_bucket = default_bucket
        in_manifest_section = False
        for line in src_text.splitlines():
            s = line.strip()
            if s.startswith("==="):
                in_manifest_section = ("Preboot OS.dmg.root_hash" in s) or ("All APFS Preboot Volumes" in s)
                continue
            m_hdr = preboot_hdr_re.match(s)
            if m_hdr:
                pb_uuid = m_hdr.group(1)
                meta = m_hdr.group(2)
                cur_bucket = pb_uuid
                if pb_uuid not in info["preboot_volumes"]:
                    info["preboot_volumes"][pb_uuid] = {"label": meta, "manifests": []}
                continue
            if in_manifest_section or cur_bucket in info["preboot_volumes"] or manifest_re.search(s):
                m_man = manifest_re.search(s)
                if m_man:
                    name = m_man.group(0)
                    if name not in seen_manifests:
                        seen_manifests.add(name)
                        info["preboot_manifests"].append(name)
                    if in_manifest_section or cur_bucket != default_bucket or default_bucket == "offline_target":
                        bucket = info["preboot_volumes"].setdefault(
                            cur_bucket,
                            {"label": cur_bucket, "manifests": []},
                        )
                        if name not in bucket["manifests"]:
                            bucket["manifests"].append(name)

    if text:
        _scan_manifest_text(text, "live")
    if offline_text:
        _scan_manifest_text(offline_text, "offline_target")

    combined_for_be = "\n".join(part for part in (text, offline_text) if part)
    for line in combined_for_be.splitlines():
        s = line.strip()
        m_be = re.match(r"^(.+?):\s*matches=(\d+)\s+offsets=(.+)$", s)
        if m_be:
            info["boot_efi_matches"].append(
                {
                    "path": m_be.group(1),
                    "matches": int(m_be.group(2)),
                    "offsets": m_be.group(3),
                }
            )

    if offline_text:
        m_pv = re.search(r'"?ProductVersion"?\s*(?:=>|=)\s*"?([0-9]+(?:\.[0-9]+)*)"?', offline_text)
        if m_pv:
            info["offline_target_macos_version"] = m_pv.group(1)

    in_downlevel_section = False
    in_wifi_fw_section = False
    for line in text.splitlines():
        s = line.strip()
        if s.startswith("==="):
            in_downlevel_section = "Preboot Down-Level Cryptexes" in s
            in_wifi_fw_section = "T2 Local Wi-Fi Firmware Staging" in s
            if in_wifi_fw_section:
                info["wifi_firmware_section_present"] = True
            if "IODeviceTree:/efi/platform" in s:
                info["platform_section_present"] = True
            continue
        if in_downlevel_section:
            if s and s not in ("(none)", "(empty)") and not s.startswith("---"):
                info["downlevel_cryptexes"].append(s[:160])
            continue
        if in_wifi_fw_section:
            m_chip = re.match(r"^(C-43(?:55|77)__[A-Za-z0-9._-]+):\s*(\d+)\s+file\(s\)$", s)
            if m_chip:
                info["wifi_firmware_chips"][m_chip.group(1)] = int(m_chip.group(2))
            elif any(k in s for k in ("T2TahoeFixup", "T2WLANHashstore", "T2WLANInjector", "AppleBCMWLANCore")):
                info["wifi_loaded_kexts"].append(s[:160])
            continue
        if "IODeviceTree:/efi/platform" in s:
            info["platform_section_present"] = True
        elif s.startswith("HardwareModel:"):
            val = s.split(":", 1)[1].strip()
            info["hardware_model"] = "" if val == "(not set)" else val
        elif s.startswith("BridgeOSHardwareModel:"):
            val = s.split(":", 1)[1].strip()
            info["bridge_hardware_model"] = "" if val == "(not set)" else val
        elif s.startswith("AppleSecureBootPolicy:"):
            val = s.split(":", 1)[1].strip()
            info["apple_secure_boot_policy"] = "" if val == "(not set)" else val
            m_pol = re.match(r"^(?:(\d+)\b|%0([012])\b)", val)
            if m_pol:
                info["apple_secure_boot_policy_int"] = int(m_pol.group(1) or m_pol.group(2))
        elif s.startswith("apple-coprocessor-version:"):
            val = s.split(":", 1)[1].strip()
            if val and val != "(missing)" and not info["apple_coprocessor_version"]:
                info["apple_coprocessor_version"] = val
        elif '"apple-coprocessor-version"' in s and "=" in s:
            info["apple_coprocessor_version"] = s.split("=", 1)[1].strip()
        elif '"apfs-preboot-uuid"' in s and "=" in s:
            m_uuid = re.search(r'"apfs-preboot-uuid"\s*=\s*<"([0-9A-Fa-f-]+)"', s)
            if m_uuid:
                info["active_preboot_uuid"] = m_uuid.group(1)

    dt_plat_found, dt_coproc = _find_ioreg_dt_platform(bundle)
    if dt_plat_found:
        info["platform_section_present"] = True
        if dt_coproc and not info["apple_coprocessor_version"]:
            info["apple_coprocessor_version"] = dt_coproc

    return info


def _analyze_t2_arv(
    bundle: BundleReader,
    model: str,
    manifest: dict[str, Any],
    efis: list[dict[str, Any]],
    t2_arv: dict[str, Any],
    signals: dict[str, list[str]],
    diag_reports: list[dict[str, str]],
    nvram_panic_info: str = "",
) -> dict[str, Any]:
    host = manifest.get("host", {})
    hw_model = t2_arv.get("hardware_model", "").strip().lower()
    bridge_model = t2_arv.get("bridge_hardware_model", "").strip().lower()
    is_real_t2_hw_model = bool(hw_model and hw_model != "x86legacyap")
    expected_bridge = DROPPED_T2_MODEL_TO_BRIDGE.get(model, "")
    effective_bridge = (hw_model if is_real_t2_hw_model else "") or bridge_model or expected_bridge
    bridge_os_version = _extract_bridge_os_version(bundle, manifest)

    is_dropped_t2 = model in DROPPED_T2_MODELS or hw_model in DROPPED_T2_BRIDGE_MODELS
    is_any_t2 = (
        is_dropped_t2
        or model in NATIVE_TAHOE_T2_MODELS
        or is_real_t2_hw_model
        or bool(bridge_model)
        or bool(t2_arv.get("apple_coprocessor_version"))
        or bool(bridge_os_version)
    )

    host_major = _parse_macos_major(str(host.get("macos_version", "")))
    xnu_major = _parse_macos_major(str(host.get("xnu_release", "")))
    off_major = _parse_macos_major(str(t2_arv.get("offline_target_macos_version", "")))

    arv_signals: list[str] = []
    seen_arv: set[str] = set()
    sep_signals: list[str] = []
    seen_sep: set[str] = set()
    aks_sep_failed = False

    for rel in bundle.list_files("efi/"):
        name = Path(rel).name
        if not (name.startswith(("opencore-", "Lilu_")) and name.endswith(".txt")):
            continue
        for line in bundle.read_text(rel).splitlines():
            s = line.strip()
            if ARV_FAILURE_RE.search(s) or ARV_CONTEXT_RE.search(s):
                norm = OC_LOG_PREFIX_RE.sub("", s)
                if norm not in seen_arv:
                    seen_arv.add(norm)
                    arv_signals.append(f"[{name}] {s}")

    for src_rel in ("system/t2_boot_signals.txt", "system/dmesg.txt", "logs/unified_filtered/kernel_full_boot.log"):
        src_txt = bundle.read_text(src_rel)
        if not src_txt:
            continue
        src_name = Path(src_rel).name
        for line in src_txt.splitlines():
            s = line.strip()
            if not s:
                continue
            norm = TIMESTAMP_PREFIX_RE.sub("", s)
            if SEP_SIGNAL_RE.search(s) and norm not in seen_sep:
                seen_sep.add(norm)
                sep_signals.append(f"[{src_name}] {s[:200]}")
            if AKS_SEP_FAILURE_RE.search(s):
                aks_sep_failed = True
                if ARV_FAILURE_RE.search(s) and norm not in seen_arv:
                    seen_arv.add(norm)
                    arv_signals.append(f"[{src_name}] {s}")

    for efi in efis:
        for sig in efi.get("opencore_signals", []):
            norm = OC_LOG_PREFIX_RE.sub("", sig)
            if ARV_FAILURE_RE.search(sig) and norm not in seen_arv:
                seen_arv.add(norm)
                arv_signals.append(sig)
    for sig in signals.get("system_signals", []):
        norm = TIMESTAMP_PREFIX_RE.sub("", sig)
        if ARV_FAILURE_RE.search(sig) and norm not in seen_arv:
            seen_arv.add(norm)
            arv_signals.append(sig)
        if SEP_SIGNAL_RE.search(sig) and norm not in seen_sep:
            seen_sep.add(norm)
            sep_signals.append(sig)
        if AKS_SEP_FAILURE_RE.search(sig):
            aks_sep_failed = True
    for rep in diag_reports:
        line = f"[{rep.get('file', '?')}] {rep.get('summary', '')}"
        if ARV_FAILURE_RE.search(line) and line not in seen_arv:
            seen_arv.add(line)
            arv_signals.append(line)
        if AKS_SEP_FAILURE_RE.search(line):
            aks_sep_failed = True
    if nvram_panic_info:
        for line in nvram_panic_info.splitlines():
            s = line.strip()
            if ARV_FAILURE_RE.search(s) and s not in seen_arv:
                seen_arv.add(s)
                arv_signals.append(f"[aapl,panic-info] {s[:200]}")
            if AKS_SEP_FAILURE_RE.search(s):
                aks_sep_failed = True

    arv_failure_detected = any(ARV_FAILURE_RE.search(sig) for sig in arv_signals)
    is_tahoe = bool(
        (host_major is not None and host_major >= 26)
        or (xnu_major is not None and xnu_major >= 25)
        or (off_major is not None and off_major >= 26)
        or arv_failure_detected
    )

    warnings: list[dict[str, str]] = []
    config_efis = [e for e in efis if e.get("has_config")]
    dropped_t2_efis = [e for e in config_efis if e.get("patcher_model") in DROPPED_T2_MODELS]
    efi_targets_dropped_t2 = bool(dropped_t2_efis)
    efi_indicates_tahoe = any(
        "T2TahoeFixup.kext" in e.get("enabled_kexts", [])
        or "-t2tahoeforce" in str(e.get("boot_args", "")).split()
        for e in config_efis
    )
    has_patch = any(e.get("has_t2_arv_x86legacyap_patch") for e in config_efis)
    t2tahoefixup_versions = [
        str(e.get("kext_versions", {}).get("T2TahoeFixup.kext", ""))
        for e in config_efis
        if "T2TahoeFixup.kext" in e.get("enabled_kexts", [])
    ]
    has_t2tahoefixup = bool(t2tahoefixup_versions)

    if config_efis and not has_patch:
        missing_for_host = is_dropped_t2 and is_tahoe
        missing_for_efi = efi_targets_dropped_t2 and (is_tahoe or efi_indicates_tahoe)
        if missing_for_host or missing_for_efi:
            target_desc = "Dropped T2 Mac on Tahoe" if missing_for_host else f"Captured EFI targeting {dropped_t2_efis[0].get('patcher_model')} on Tahoe"
            warnings.append(
                {
                    "code": "missing_x86legacyap_booter_patch",
                    "severity": "error",
                    "message": (
                        f"{target_desc} lacks enabled 'Redirect T2 ARV root-hash manifest to x86legacyap' "
                        "Booter -> Patch; boot.efi will fail EB.RH.LRH (Err 0xE) and panic apfs_vfsop_mount with Need authenticator (81)."
                    ),
                }
            )

    # Check native .im4m against the relevant Preboot volume only (avoid dual-boot cross-contamination)
    preboot_volumes = t2_arv.get("preboot_volumes", {})
    active_pb_uuid = t2_arv.get("active_preboot_uuid", "")
    relevant_manifests: list[str] = []
    if "offline_target" in preboot_volumes:
        relevant_manifests = preboot_volumes["offline_target"].get("manifests", [])
    elif active_pb_uuid and active_pb_uuid in preboot_volumes:
        relevant_manifests = preboot_volumes[active_pb_uuid].get("manifests", [])
    elif len(preboot_volumes) == 1:
        relevant_manifests = next(iter(preboot_volumes.values())).get("manifests", [])
    else:
        for pb in preboot_volumes.values():
            pb_major = _parse_macos_major(str(pb.get("label", "")).replace("macOS ", ""))
            if pb_major is not None and pb_major >= 26:
                relevant_manifests = pb.get("manifests", [])
                break

    preboot_manifests = t2_arv.get("preboot_manifests", [])
    if is_dropped_t2 and is_tahoe and relevant_manifests and effective_bridge:
        native_im4m = f"OS.dmg.root_hash.{effective_bridge}.im4m"
        x86legacy_im4m = "OS.dmg.root_hash.x86legacyap.im4m"
        if native_im4m not in relevant_manifests:
            x86_note = (
                f"{x86legacy_im4m} is present (compatible with the x86legacyap Booter patch)"
                if x86legacy_im4m in relevant_manifests
                else f"{x86legacy_im4m} was also not found in the active Preboot volume"
            )
            warnings.append(
                {
                    "code": "missing_native_im4m",
                    "severity": "warning",
                    "message": f"Active Preboot volume is missing native {native_im4m}; {x86_note}.",
                }
            )

    policy_int = t2_arv.get("apple_secure_boot_policy_int")
    if is_any_t2 and policy_int is not None and policy_int != 0:
        warnings.append(
            {
                "code": "nonzero_secure_boot_policy",
                "severity": "error",
                "message": (
                    f"AppleSecureBootPolicy is {t2_arv.get('apple_secure_boot_policy')} (expected 0 / No Security). "
                    "Boot into macOS Recovery -> Startup Security Utility and select No Security."
                ),
            }
        )

    if has_t2tahoefixup and (is_tahoe or efi_indicates_tahoe) and (is_any_t2 or efi_targets_dropped_t2):
        vulnerable_ver = None
        all_newer = True
        for ver in t2tahoefixup_versions:
            parsed = _parse_semver(ver)
            if parsed is None or parsed <= (1, 0, 26):
                all_newer = False
                if ver:
                    vulnerable_ver = ver
        if not all_newer:
            ver_desc = f" v{vulnerable_ver}" if vulnerable_ver else ""
            has_workaround = any(
                e.get("has_t2tf_img4_workaround_patch")
                for e in config_efis
                if "T2TahoeFixup.kext" in e.get("enabled_kexts", [])
            )
            if has_workaround:
                warnings.append(
                    {
                        "code": "t2tahoefixup_img4_workaround_active",
                        "severity": "info",
                        "message": (
                            f"T2TahoeFixup.kext{ver_desc} is paired with the temporary AppleImage4 Kernel -> Patch "
                            "workaround; upgrading to open-source T2TahoeFixup 1.1.0+ removes the root-hash hook cleanly."
                        ),
                    }
                )
            else:
                warnings.append(
                    {
                        "code": "t2tahoefixup_img4_hook_risk",
                        "severity": "warning",
                        "message": (
                            f"T2TahoeFixup.kext{ver_desc} is enabled on a T2 Tahoe configuration. Once ARV root mount passes, "
                            "T2TahoeFixup <= 1.0.26 hookImage4TrustEvaluate has an ABI/context-overwrite bug triggered "
                            "by Cryptex/AMFI even when -t2noimg4fix is set."
                        ),
                    }
                )

    if config_efis and (is_any_t2 or efi_targets_dropped_t2):
        for e in config_efis:
            if e.get("protocol_override_datahub") or e.get("platform_update_datahub"):
                which = ", ".join(
                    part
                    for part, flag in (
                        ("UEFI->ProtocolOverrides->DataHub=True", e.get("protocol_override_datahub")),
                        ("PlatformInfo->UpdateDataHub=True", e.get("platform_update_datahub")),
                    )
                    if flag
                )
                warnings.append(
                    {
                        "code": "t2_datahub_override_wipes_sep",
                        "severity": "error",
                        "message": (
                            f"[{e['tag']}] Enables {which} on a T2 configuration. OpenCore's DataHub replacement "
                            "strips IODeviceTree:/efi/platform/apple-coprocessor-version (0x20000), leaving "
                            "AppleKeyStore with _sep_enabled=0 and failing internal APFS unwrap (fv_unwrap_media_key / err=1)."
                        ),
                    }
                )
                break

    for e in config_efis:
        if e.get("platform_automatic") and not str(e.get("smbios_product", "") or "").strip():
            warnings.append(
                {
                    "code": "empty_smbios_with_automatic",
                    "severity": "error",
                    "message": (
                        f"[{e['tag']}] PlatformInfo->Automatic=True with empty SystemProductName (ocvalidate failure)."
                    ),
                }
            )
            break

    coproc_val = str(t2_arv.get("apple_coprocessor_version", "") or "").strip()
    if is_any_t2 and t2_arv.get("platform_section_present") and not _is_valid_t2_coprocessor_version(coproc_val):
        warnings.append(
            {
                "code": "missing_coprocessor_version",
                "severity": "error",
                "message": (
                    f"IODeviceTree:/efi/platform apple-coprocessor-version is {coproc_val or '(missing)'} "
                    "(expected <00000200> / 0x20000). Check UEFI->ProtocolOverrides->DataHub and PlatformInfo->UpdateDataHub."
                ),
            }
        )

    if is_any_t2 and aks_sep_failed:
        warnings.append(
            {
                "code": "aks_sep_disabled",
                "severity": "error",
                "message": (
                    "Kernel log shows AppleKeyStore/ACM SEP disabled (_sep_enabled=0 / eosDeviceType=0 / "
                    "fv_unwrap_media_key failed aks_id=0); verify DataHub override is disabled and apple-coprocessor-version=0x20000."
                ),
            }
        )

    if has_t2tahoefixup:
        for e in config_efis:
            mk = e.get("t2tahoefixup_min_kernel")
            if mk is None:
                continue
            mk_major = _parse_macos_major(mk)
            if mk_major is None or mk_major < 25:
                warnings.append(
                    {
                        "code": "t2tahoefixup_minkernel_too_low",
                        "severity": "warning",
                        "message": (
                            f"[{e['tag']}] T2TahoeFixup.kext has MinKernel={mk or '(empty)'} (< 25.0.0); "
                            "it will also load on Sequoia (XNU 24) and can break AppleKeyStore / apfs_keybag_init."
                        ),
                    }
                )
                break

    coffee_lake_context = is_any_t2 or any(
        e.get("patcher_model") in COFFEE_LAKE_T2_MODELS or e.get("smbios_product") in COFFEE_LAKE_T2_MODELS
        for e in config_efis
    )
    if coffee_lake_context:
        for e in config_efis:
            for dp in e.get("igpu_device_properties", []):
                if dp.get("ig_platform_id") == "06009b3e" or dp.get("con0_type") == "00000000":
                    warnings.append(
                        {
                            "code": "headless_igpu_override",
                            "severity": "error",
                            "message": (
                                f"[{e['tag']}] Injects headless UHD 630 properties ({dp['path']}: "
                                f"ig-platform-id={dp.get('ig_platform_id') or '-'}, con0-type={dp.get('con0_type') or '-'}), "
                                "disabling iGPU display outputs and stalling WindowServer at the Apple logo."
                            ),
                        }
                    )
                    break

    # Scan captured logs, panics, and installer logs for recent T2 Tahoe failure classes
    downlevel_panic_hits: list[str] = []
    userspace_iokit_hits: list[str] = []
    userspace_session_hit = False
    language_chooser_hit = False
    nvram_cleared_hits: list[str] = []
    t2_wifi_errors: list[str] = []

    def _scan_recent_t2_lines(source_name: str, text_blob: str) -> None:
        nonlocal userspace_session_hit, language_chooser_hit
        for raw_line in text_blob.splitlines():
            s = raw_line.strip()
            if not s:
                continue
            if DOWNLEVEL_CRYPTEX_PANIC_RE.search(s) and len(downlevel_panic_hits) < 5:
                downlevel_panic_hits.append(f"[{source_name}] {s[:180]}")
            if USERSPACE_STALL_IOKIT_RE.search(s) and len(userspace_iokit_hits) < 5:
                userspace_iokit_hits.append(f"[{source_name}] {s[:180]}")
            if USERSPACE_STALL_SESSION_RE.search(s):
                userspace_session_hit = True
            if LANGUAGE_CHOOSER_RE.search(s):
                language_chooser_hit = True
            if NVRAM_CLEARED_RE.search(s) and len(nvram_cleared_hits) < 3:
                nvram_cleared_hits.append(f"[{source_name}] {s[:180]}")
            if T2_WIFI_ERROR_RE.search(s) and len(t2_wifi_errors) < 5:
                t2_wifi_errors.append(f"[{source_name}] {s[:180]}")

    for src_rel in (
        "system/t2_boot_signals.txt",
        "system/dmesg.txt",
        "logs/unified_filtered/kernel_full_boot.log",
        "logs/unified_filtered/t2_sep_bridge.log",
        "logs/unified_filtered/installer_and_msu.log",
        "installer/recovery_install.log",
        "logs/var_log/install.log",
        "offline_target/var_log/install.log",
    ) + tuple(bundle.list_files("installer/install_data_files/")):
        src_txt = bundle.read_text(src_rel)
        if src_txt:
            _scan_recent_t2_lines(Path(src_rel).name, src_txt)
    if nvram_panic_info:
        _scan_recent_t2_lines("aapl,panic-info", nvram_panic_info)
    for rep in diag_reports:
        _scan_recent_t2_lines(str(rep.get("file", "panic")), str(rep.get("summary", "")))
    for sig in signals.get("system_signals", []) + signals.get("installer_signals", []):
        _scan_recent_t2_lines("signals", sig)

    if downlevel_panic_hits:
        warnings.append(
            {
                "code": "downlevel_safari_cryptex_panic",
                "severity": "error",
                "message": (
                    "Detected down-level Safari Cryptex BORD / ignite() 80 panic "
                    f"({downlevel_panic_hits[0]}). Update to T2TahoeFixup >= 1.1.9."
                ),
            }
        )

    downlevel_cryptexes = t2_arv.get("downlevel_cryptexes", [])
    if is_dropped_t2 and downlevel_cryptexes and has_t2tahoefixup:
        old_dl_ver = next(
            (v for v in t2tahoefixup_versions if (_parse_semver(v) or (0, 0, 0)) < (1, 1, 9)),
            None,
        )
        if old_dl_ver is not None:
            ver_label = f"v{old_dl_ver}" if old_dl_ver else "(unknown version)"
            warnings.append(
                {
                    "code": "t2tahoefixup_downlevel_cryptex_risk",
                    "severity": "warning",
                    "message": (
                        f"Preboot has a staged down-level Cryptex ({downlevel_cryptexes[0]}) while "
                        f"T2TahoeFixup {ver_label} (< 1.1.9) is bundled; next Tahoe boot can hit "
                        "AppleImage4 BORD / ignite() 80 panic."
                    ),
                }
            )

    if is_any_t2 and (userspace_iokit_hits or (language_chooser_hit and userspace_session_hit)):
        detail = userspace_iokit_hits[0] if userspace_iokit_hits else "Language Chooser reached with AppleKeyStore session uid -1"
        warnings.append(
            {
                "code": "userspace_iokit_wait_stall",
                "severity": "warning",
                "message": (
                    f"Detected userspace progress-bar stall ({detail}); macOS reached userspace "
                    "rather than hanging in kernel."
                ),
            }
        )

    if nvram_cleared_hits:
        warnings.append(
            {
                "code": "mid_install_nvram_cleared",
                "severity": "warning",
                "message": (
                    f"Installer log reports NVRAM was cleared mid-install ({nvram_cleared_hits[0]}). "
                    "Avoid Reset NVRAM between Stage 1 and Stage 2 so csr-active-config and boot-uuid handoff stay intact."
                ),
            }
        )

    is_recovery_env = bool(manifest.get("environment", {}).get("is_recovery"))
    if config_efis and (is_any_t2 or efi_targets_dropped_t2):
        for e in config_efis:
            bargs_str = str(e.get("boot_args", "") or "")
            bargs_tokens = bargs_str.split()
            enabled_kexts = e.get("enabled_kexts", [])
            tag = e["tag"]

            if len(bargs_str) > 255:
                warnings.append(
                    {
                        "code": "t2_efi_boot_args_over_255",
                        "severity": "info",
                        "message": (
                            f"[{tag}] EFI boot-args length is {len(bargs_str)} chars (>255); "
                            "trailing flags are cut off in panic-screen photos."
                        ),
                    }
                )
            if (is_tahoe or efi_indicates_tahoe) and str(e.get("secure_boot_model", "") or "") not in ("", "Disabled"):
                warnings.append(
                    {
                        "code": "t2_efi_nonzero_secure_boot_model",
                        "severity": "error",
                        "message": (
                            f"[{tag}] SecureBootModel is '{e.get('secure_boot_model')}' on a T2 Tahoe EFI "
                            "(expected Disabled)."
                        ),
                    }
                )
            if e.get("disable_iomapper") or e.get("disable_iomapper_mapping"):
                iom_flags = ", ".join(
                    name
                    for name, val in (
                        ("DisableIoMapper=True", e.get("disable_iomapper")),
                        ("DisableIoMapperMapping=True", e.get("disable_iomapper_mapping")),
                    )
                    if val
                )
                warnings.append(
                    {
                        "code": "t2_efi_iomapper_enabled",
                        "severity": "warning",
                        "message": f"[{tag}] Enables {iom_flags} on a T2 EFI (both should be False on genuine T2 Macs).",
                    }
                )
            if (is_tahoe or efi_indicates_tahoe) and "AMFIPass.kext" in enabled_kexts:
                warnings.append(
                    {
                        "code": "t2_efi_amfipass_unneeded",
                        "severity": "info",
                        "message": (
                            f"[{tag}] Injects AMFIPass.kext on a T2 Tahoe build; T2 Macs do not use Tahoe root patches "
                            "and AMFIPass is unnecessary."
                        ),
                    }
                )
            is_native_smbios = not e.get("platform_update_smbios") or (
                bool(e.get("smbios_product")) and e.get("smbios_product") == e.get("patcher_model")
            )
            if is_native_smbios and "-igfxvesa" not in bargs_tokens and (
                "WhateverGreen.kext" in enabled_kexts or "igfxonln=1" in bargs_tokens
            ):
                warnings.append(
                    {
                        "code": "t2_efi_whatevergreen_native_smbios",
                        "severity": "warning",
                        "message": (
                            f"[{tag}] Enables WhateverGreen.kext / igfxonln=1 on an authentic-SMBIOS T2 build "
                            "(unneeded on native T2 drivers and linked to TB3 dock freezes on MacBookPro15,1)."
                        ),
                    }
                )
            if (
                not is_recovery_env
                and is_tahoe
                and (host_major is not None and host_major >= 26 or xnu_major is not None and xnu_major >= 25)
                and ("-igfxvesa" in bargs_tokens or "-wegoff" in bargs_tokens)
            ):
                warnings.append(
                    {
                        "code": "t2_efi_workaround_leftover",
                        "severity": "warning",
                        "message": (
                            f"[{tag}] Installer workaround graphics flag (-igfxvesa / -wegoff) is still active "
                            "on a booted Tahoe desktop; uncheck T2 Installer Workaround and rebuild OpenCore."
                        ),
                    }
                )

    expected_wifi_chip = DROPPED_T2_WIFI_CHIPS.get(model, "")
    wifi_chips = t2_arv.get("wifi_firmware_chips", {})
    if expected_wifi_chip and is_tahoe:
        if t2_arv.get("wifi_firmware_section_present") and wifi_chips.get(expected_wifi_chip, 0) == 0:
            warnings.append(
                {
                    "code": "t2_wifi_firmware_missing",
                    "severity": "warning",
                    "message": (
                        f"Dropped T2 Wi-Fi model {model} on Tahoe is missing staged firmware under "
                        f"/usr/local/share/firmware/wifi/{expected_wifi_chip}."
                    ),
                }
            )
        if t2_wifi_errors:
            warnings.append(
                {
                    "code": "t2_wifi_hashstore_error",
                    "severity": "warning",
                    "message": f"T2 Wi-Fi / IOImageLoader verification error detected ({t2_wifi_errors[0]}).",
                }
            )

    return {
        "present": bool(t2_arv.get("present") or is_any_t2 or efi_targets_dropped_t2 or arv_signals or sep_signals or warnings),
        "is_any_t2": is_any_t2,
        "is_dropped_t2": is_dropped_t2,
        "efi_targets_dropped_t2": efi_targets_dropped_t2,
        "is_tahoe": is_tahoe,
        "effective_hardware_model": effective_bridge,
        "bridge_os_version": bridge_os_version,
        "hardware_model": hw_model,
        "bridge_hardware_model": bridge_model,
        "apple_secure_boot_policy": t2_arv.get("apple_secure_boot_policy", ""),
        "apple_coprocessor_version": t2_arv.get("apple_coprocessor_version", ""),
        "platform_section_present": bool(t2_arv.get("platform_section_present")),
        "active_preboot_uuid": active_pb_uuid,
        "preboot_volumes": preboot_volumes,
        "preboot_manifests": preboot_manifests,
        "downlevel_cryptexes": downlevel_cryptexes,
        "wifi_firmware_chips": wifi_chips,
        "wifi_loaded_kexts": t2_arv.get("wifi_loaded_kexts", []),
        "boot_efi_matches": t2_arv.get("boot_efi_matches", []),
        "has_x86legacyap_booter_patch": has_patch,
        "has_t2tahoefixup_kext": has_t2tahoefixup,
        "arv_signals": arv_signals,
        "sep_signals": sep_signals,
        "warnings": warnings,
    }


def audit_redaction(bundle: BundleReader, strict_identifiers: bool = False) -> list[dict[str, Any]]:
    findings: list[dict[str, Any]] = []

    manifest_raw = bundle.read_text("manifest.json")
    identifiers_redacted = True
    if manifest_raw:
        try:
            manifest = json.loads(manifest_raw)
            red = manifest.get("redaction", {})
            if "identifiers_redacted" in red:
                identifiers_redacted = bool(red["identifiers_redacted"])
        except json.JSONDecodeError:
            pass
    check_hardware_ids = strict_identifiers or identifiers_redacted

    if check_hardware_ids:
        for rel in bundle.list_files("efi/"):
            if rel.endswith("config.plist"):
                cfg = bundle.read_plist(rel)
                if isinstance(cfg, dict):
                    for key_path in SENSITIVE_CONFIG_KEYS:
                        cur: Any = cfg
                        for part in key_path:
                            if isinstance(cur, dict) and part in cur:
                                cur = cur[part]
                            else:
                                cur = None
                                break
                        if cur not in (None, "", b"", "[REDACTED]"):
                            findings.append(
                                {
                                    "file": rel,
                                    "rule": "config_plist_key",
                                    "detail": ":".join(key_path),
                                }
                            )

    for rel, text in bundle.iter_text_files():
        if rel.startswith("sysdiagnose/"):
            continue
        for rule_name, pattern in REDACTION_AUDIT_PATTERNS:
            if not check_hardware_ids and rule_name not in PERSONAL_AUDIT_RULES:
                continue
            for m in pattern.finditer(text):
                # Allow documentation links or example copyright emails if any
                val = m.group(0)
                if rule_name == "email" and val.lower().endswith(("patchcraft.dev", "example.com")):
                    continue
                findings.append(
                    {
                        "file": rel,
                        "rule": rule_name,
                        "detail": val[:80],
                    }
                )
                if len(findings) >= 50:
                    return findings
    return findings


def _parse_t2_research_summary(bundle: BundleReader) -> dict[str, Any]:
    info: dict[str, Any] = {}
    fm_text = bundle.read_text("t2/find_my_activation_lock.txt")
    if fm_text:
        for line in fm_text.splitlines():
            if line.startswith("Find My Mac:"):
                info["find_my_mac"] = line.split(":", 1)[1].strip()
            elif line.startswith("Activation Lock:"):
                info["activation_lock"] = line.split(":", 1)[1].strip()
    panic_sig = bundle.read_text("t2/panic_signatures.txt")
    if panic_sig:
        info["panic_signatures_present"] = True
        for line in panic_sig.splitlines():
            if line.startswith("Panic reports:"):
                info["panic_summary_line"] = line.strip()
    efi_sec: dict[str, str] = {}
    for rel in bundle.list_files("efi/"):
        if rel.endswith("/security.txt"):
            parts = rel.split("/")
            if len(parts) >= 3:
                efi_sec[parts[1]] = bundle.read_text(rel).strip()
    if efi_sec:
        info["efi_security"] = efi_sec
    return info


def _parse_installer_stage(bundle: BundleReader) -> dict[str, Any]:
    nvram_txt = bundle.read_text("installer/installer_nvram.txt")
    inv_txt = bundle.read_text("installer/install_data_inventory.txt")
    usb_txt = bundle.read_text("installer/usb_installers.txt")
    inst_files = [Path(r).name for r in bundle.list_files("installer/install_data_files/")]
    has_recovery_log = bool(bundle.read_text("installer/recovery_install.log"))
    has_install_data = bool(inv_txt and "No 'macOS Install Data' directories found" not in inv_txt)
    nvram_lines = [
        line.strip()
        for line in nvram_txt.splitlines()
        if line.strip() and not line.startswith("===") and line.strip() != "(none matched)"
    ]
    usb_installers: list[dict[str, Any]] = []
    cur_usb: Optional[dict[str, Any]] = None
    for line in usb_txt.splitlines():
        s = line.strip()
        m_hdr = re.match(r"^---\s+Installer Volume:\s+(.+?)\s+---$", s)
        if m_hdr:
            if cur_usb:
                usb_installers.append(cur_usb)
            cur_usb = {"volume": m_hdr.group(1), "apps": []}
            continue
        if cur_usb is None or not s:
            continue
        if s.startswith("Device Identifier:"):
            cur_usb["device"] = s.split(":", 1)[1].strip()
        elif s.startswith("Device Location:"):
            cur_usb["location"] = s.split(":", 1)[1].strip()
        elif s.startswith("Protocol:"):
            cur_usb["protocol"] = s.split(":", 1)[1].strip()
        elif s.startswith("Media Name:"):
            cur_usb["media_name"] = s.split(":", 1)[1].strip()
        elif s.startswith("Companion EFI Partition:"):
            cur_usb["companion_efi"] = s.split(":", 1)[1].strip()
        elif s.startswith("Installer App:"):
            cur_usb["apps"].append(s.split(":", 1)[1].strip())
    if cur_usb:
        usb_installers.append(cur_usb)

    return {
        "present": bool(nvram_txt or inv_txt or usb_txt or inst_files or has_recovery_log),
        "install_data_found": has_install_data,
        "install_data_files": inst_files,
        "usb_installers": usb_installers,
        "recovery_install_log_present": has_recovery_log,
        "installer_nvram_keys": nvram_lines[:20],
    }


def build_triage_report(bundle: BundleReader) -> dict[str, Any]:
    manifest_raw = bundle.read_text("manifest.json")
    manifest: dict[str, Any] = {}
    if manifest_raw:
        try:
            manifest = json.loads(manifest_raw)
        except json.JSONDecodeError:
            manifest = {"parse_error": "manifest.json is not valid JSON"}

    sp_text = bundle.read_text("hardware/system_profiler.txt")
    hw_summary = bundle.read_text("hardware/hardware_summary.txt")
    os_sec = _extract_os_security(bundle.read_text("system/os_and_security.txt"))
    root_patch_plist = (
        bundle.read_plist("patcher/root_patch_manifest.plist")
        or bundle.read_plist("offline_target/root_patch_manifest.plist")
        or bundle.read_plist("oclp/bridgepatcher_root_patch_manifest.plist")  # branding: legacy
        or bundle.read_plist("oclp/root_patch_manifest.plist")  # branding: legacy
        or bundle.read_plist("offline_target/bridgepatcher_root_patch_manifest.plist")
    )
    root_patch_info: dict[str, Any] = {}
    if isinstance(root_patch_plist, dict):
        root_patch_info = {
            "patcher_version": root_patch_plist.get("BridgePatcher", "") or root_patch_plist.get("OpenCore Legacy Patcher", ""),  # branding: keep - legacy root patch manifest key
            "time_patched": root_patch_plist.get("Time Patched", ""),
            "commit_url": root_patch_plist.get("Commit URL", ""),
            "applied_patchsets": sorted(
                k
                for k, v in root_patch_plist.items()
                if isinstance(v, bool) and v
            ),
        }

    patcher_settings: dict[str, Any] = {}
    settings_plist = (
        bundle.read_plist("patcher/global_settings.plist")
        or bundle.read_plist("offline_target/global_settings.plist")
        or bundle.read_plist("oclp/bridgepatcher_global_settings.plist")  # branding: legacy
        or bundle.read_plist("oclp/global_settings.plist")  # branding: legacy
        or bundle.read_plist("offline_target/bridgepatcher_global_settings.plist")
    )
    if isinstance(settings_plist, dict):
        for key in ("serial_settings", "SMBIOS_Spoof_Level", "t2_installer_workaround", "custom_model", "AppDebugLogging"):
            if key in settings_plist:
                patcher_settings[key] = settings_plist[key]

    kdks: list[str] = []
    patcher_state_text = (
        bundle.read_text("patcher/patcher_state.txt")
        or bundle.read_text("oclp/oclp_state.txt")  # branding: legacy
    )
    in_kdks = False
    for line in patcher_state_text.splitlines():
        if line.strip() == "=== /Library/Developer/KDKs ===":
            in_kdks = True
            continue
        if in_kdks and line.strip().startswith("==="):
            break
        if in_kdks and ".kdk" in line:
            kdks.append(line.strip().split()[-1])

    screenshots = [
        {"file": Path(rel).name, "bytes": bundle.file_size(rel)}
        for rel in bundle.list_files("screenshots/")
        if not rel.endswith("screenshots_info.txt")
    ]

    offline_info: Optional[dict[str, Any]] = None
    if bundle.list_files("offline_target/"):
        offline_logs = (
            [Path(r).name for r in bundle.list_files("offline_target/patcher_logs/")]
            + [Path(r).name for r in bundle.list_files("offline_target/oclp_logs/")]  # branding: legacy
        )
        tinfo_text = bundle.read_text("offline_target/target_info.txt")
        tmeta: dict[str, str] = {}
        for line in tinfo_text.splitlines()[:20]:
            if line.startswith("==="):
                break
            if ":" in line:
                k, v = line.split(":", 1)
                tmeta[k.strip().lower().replace(" ", "_")] = v.strip()
        diag_store_files = bundle.list_files("offline_target/diagnostics/")
        tracev3_files = [r for r in diag_store_files if r.endswith(".tracev3")]
        timesync_files = [r for r in diag_store_files if r.endswith(".timesync")]
        diag_store_bytes = sum(bundle.file_size(r) for r in diag_store_files)
        offline_info = {
            "target_info_present": bool(tinfo_text),
            "drive_info_present": bool(bundle.read_text("offline_target/drive_info.txt")),
            "apfs_container": tmeta.get("apfs_container", ""),
            "apfs_volume_group": tmeta.get("apfs_volume_group", ""),
            "device_location": tmeta.get("device_location", ""),
            "bus_protocol": tmeta.get("bus_protocol", ""),
            "media_name": tmeta.get("media_name", ""),
            "patcher_logs": offline_logs,
            "diagnostic_reports": _summarize_diagnostic_reports(bundle, "offline_target/diagnostic_reports/"),
            "diagnostics_store": {
                "present": bool(tracev3_files),
                "has_version_plist": "offline_target/diagnostics/version.plist" in diag_store_files,
                "tracev3_count": len(tracev3_files),
                "timesync_count": len(timesync_files),
                "total_bytes": diag_store_bytes,
            },
        }

    cpu_line = ""
    mem_line = ""
    for line in hw_summary.splitlines():
        if line.startswith("CPU:"):
            cpu_line = line.split(":", 1)[1].strip()
        elif line.startswith("Memory:"):
            mem_line = line.split(":", 1)[1].strip()

    nvram_panic_info = _decode_aapl_panic_info(bundle)
    model = _resolve_model(bundle, manifest)
    usb_map = _extract_usb_map(bundle, model)
    efis = _summarize_efi(bundle)
    diag_reports = _summarize_diagnostic_reports(bundle, "logs/diagnostic_reports/")
    signals = _collect_log_signals(bundle)
    t2_arv_raw = _parse_t2_arv_status(bundle)
    all_diag_reports = diag_reports + (offline_info.get("diagnostic_reports", []) if offline_info else [])
    t2_arv = _analyze_t2_arv(bundle, model, manifest, efis, t2_arv_raw, signals, all_diag_reports, nvram_panic_info)
    t2_research = _parse_t2_research_summary(bundle)
    installer_stage = _parse_installer_stage(bundle)
    safety_warnings = audit_safety(bundle)

    return {
        "bundle_root": bundle.bundle_root,
        "file_count": len(bundle.list_files()),
        "safety_warnings": safety_warnings,
        "manifest": manifest,
        "hardware": {
            "cpu": cpu_line,
            "memory": mem_line,
            "gpus": _extract_gpus_from_sp(sp_text),
            "pci_devices": _extract_pci_devices(bundle),
            "usb_controllers": _summarize_usb_map(usb_map),
        },
        "security": os_sec,
        "root_patches": root_patch_info,
        "patcher_settings": patcher_settings,
        "nvram_panic_info": nvram_panic_info,
        "kdks": kdks,
        "efis": efis,
        "diagnostic_reports": diag_reports,
        "signals": signals,
        "t2_arv": t2_arv,
        "t2_research": t2_research,
        "installer_stage": installer_stage,
        "screenshots": screenshots,
        "offline_target": offline_info,
    }


def render_text_report(report: dict[str, Any]) -> str:
    manifest = report.get("manifest", {})
    host = manifest.get("host", {})
    env = manifest.get("environment", {})
    issue = manifest.get("issue", {})
    sec = report.get("security", {})
    rp = report.get("root_patches", {})
    hw = report.get("hardware", {})

    lines: list[str] = []
    safety_warnings = report.get("safety_warnings", [])
    if safety_warnings:
        lines.append(f"SECURITY WARNING: Bundle contains {len(safety_warnings)} flagged entry/entries:")
        for sw in safety_warnings[:15]:
            lines.append(f"  ! [{sw['rule']}] {sw['file']}: {sw['detail']}")
        lines.append("")
    lines.append(f"Bundle: {report['bundle_root']} ({report['file_count']} files)")
    if manifest.get("captured_utc"):
        lines.append(
            f"Captured: {manifest['captured_utc']} | Collector v{manifest.get('collector_version', '?')} "
            f"| Recovery={env.get('is_recovery')} | Elevated={env.get('elevation_method', 'none')}"
        )
    if issue.get("stage") or issue.get("note"):
        lines.append(f"Issue Stage: {issue.get('stage') or '(none)'}")
        if issue.get("note"):
            lines.append(f"User Note:   {issue['note']}")
    if manifest.get("warnings"):
        lines.append("Warnings:")
        for w in manifest["warnings"]:
            lines.append(f"  - {w}")

    lines.append("")
    lines.append("Host & OS:")
    lines.append(
        f"  Model:   {host.get('real_model', '?')} "
        f"(SMBIOS: {host.get('reported_model', '?')}, Build: {host.get('build_model', '?')})"
    )
    lines.append(
        f"  macOS:   {host.get('macos_version', '?')} ({host.get('macos_build', '?')}) "
        f"| XNU {host.get('xnu_release', '?')}"
    )
    if hw.get("cpu"):
        lines.append(f"  CPU/RAM: {hw['cpu']} | {hw.get('memory', '?')}")

    lines.append("")
    lines.append("Patcher & Boot Security:")
    patcher_ver = (
        host.get("patcher_nvram_version")
        or host.get("bridgepatcher_nvram_version")
        or host.get("oclp_nvram_version")  # branding: legacy
        or "?"
    )
    lines.append(
        f"  Booted OC/Patcher: {host.get('opencore_nvram_version', '?')} / {patcher_ver}"
    )
    if report.get("patcher_settings"):
        ps_desc = ", ".join(f"{k}={v}" for k, v in sorted(report["patcher_settings"].items()))
        lines.append(f"  Settings:          {ps_desc}")
    if rp:
        patchsets = ", ".join(rp.get("applied_patchsets", [])) or "none listed"
        lines.append(f"  Root Patches:      {rp.get('patcher_version', '?')} ({rp.get('time_patched', '?')}) -> {patchsets}")
    else:
        lines.append(f"  Root Patches:      {host.get('root_patch_status', 'Not present')}")
    lines.append(
        f"  SIP:               {sec.get('sip', '?')} | AuthRoot: {sec.get('authenticated_root', '?')} "
        f"| FileVault: {sec.get('filevault', '?')}"
    )
    lines.append(f"  boot-args:         {sec.get('boot_args', '(not set)')}")
    lines.append(f"  KDKs:              {', '.join(report.get('kdks', [])) or 'None found'}")

    lines.append("")
    lines.append("Graphics & Key PCI Hardware:")
    gpus = hw.get("gpus", [])
    if gpus:
        for gpu in gpus:
            parts = [gpu.get("chipset") or gpu.get("name", "GPU")]
            if gpu.get("vram"):
                parts.append(gpu["vram"])
            if gpu.get("metal"):
                parts.append(gpu["metal"])
            lines.append("  GPU: " + " | ".join(parts))
    else:
        lines.append("  GPU: (none parsed from system_profiler)")
    for dev in hw.get("pci_devices", [])[:20]:
        lines.append(f"  PCI: {dev['name']} [{dev['vendor_device']}] class={dev['class']} ({dev['ioname']})")

    usb_ctrls = hw.get("usb_controllers", [])
    if usb_ctrls:
        lines.append("")
        lines.append(f"USB Controllers / Ports ({len(usb_ctrls)}):")
        for ctrl in usb_ctrls:
            port_desc = ", ".join(
                f"{p['name']}=#{p['port']}(conn={p['connector']})"
                for p in ctrl.get("ports", [])
            )
            lines.append(f"  {ctrl['key']}: {port_desc}")

    lines.append("")
    lines.append("EFI / OpenCore Configs:")
    efis = report.get("efis", [])
    if not efis:
        lines.append("  None captured")
    for efi in efis:
        dinfo = efi.get("disk_info") or {}
        d_parts = [p for p in (dinfo.get("device_location"), dinfo.get("protocol"), dinfo.get("media_name")) if p and p != "unknown"]
        disk_suffix = f" ({', '.join(d_parts)})" if d_parts else ""
        if efi["has_config"]:
            target_Suffix = f" target={efi['patcher_model']}" if efi.get("patcher_model") else ""
            lines.append(
                f"  [{efi['tag']}]{disk_suffix} SMBIOS={efi.get('smbios_product')}{target_Suffix} "
                f"SBM={efi.get('secure_boot_model')} csr={efi.get('csr_active_config_hex')}"
            )
            flags = []
            if efi.get("protocol_override_datahub"):
                flags.append("ProtocolOverrides.DataHub=True")
            if efi.get("platform_update_datahub"):
                flags.append("UpdateDataHub=True")
            if efi.get("platform_update_smbios"):
                flags.append("UpdateSMBIOS=True")
            if efi.get("platform_automatic"):
                flags.append("Automatic=True")
            if flags:
                lines.append(f"    platform flags: {', '.join(flags)}")
            lines.append(f"    boot-args: {efi.get('boot_args') or '(none)'}")
            lines.append(f"    kexts ({len(efi.get('enabled_kexts', []))}): {', '.join(efi.get('enabled_kexts', []))}")
            if efi.get("enabled_kernel_blocks"):
                lines.append(f"    kernel block: {', '.join(efi['enabled_kernel_blocks'])}")
            if efi.get("enabled_kernel_patches"):
                lines.append(f"    kernel patch: {', '.join(efi['enabled_kernel_patches'])}")
            if efi.get("enabled_booter_patches"):
                lines.append(f"    booter patch: {', '.join(efi['enabled_booter_patches'])}")
            if efi.get("igpu_device_properties"):
                dp_desc = ", ".join(
                    f"{dp['path']} (ig-platform-id={dp.get('ig_platform_id') or '-'}, con0={dp.get('con0_type') or '-'})"
                    for dp in efi["igpu_device_properties"]
                )
                lines.append(f"    igpu devprops: {dp_desc}")
            if efi.get("enabled_acpi"):
                lines.append(f"    acpi: {', '.join(efi['enabled_acpi'])}")
        else:
            lines.append(f"  [{efi['tag']}]{disk_suffix} logs only: {', '.join(efi.get('opencore_logs', []))}")
        for sig in efi.get("opencore_signals", [])[:10]:
            lines.append(f"    OC log: {sig}")

    lines.append("")
    diags = report.get("diagnostic_reports", [])
    lines.append(f"Panics & Crash Reports ({len(diags)}):")
    for rep in diags[:15]:
        lines.append(f"  - {rep['file']} ({rep['process']}): {rep['summary']}")

    signals = report.get("signals", {})
    if signals.get("patcher_errors"):
        lines.append("")
        lines.append(f"Patcher Log Errors ({len(signals['patcher_errors'])}):")
        for sig in signals["patcher_errors"][:15]:
            lines.append(f"  - {sig}")

    if signals.get("installer_signals"):
        lines.append("")
        lines.append(f"Stage 1 / Stage 2 Installer & MSU Signals ({len(signals['installer_signals'])}):")
        for sig in signals["installer_signals"][:15]:
            lines.append(f"  - {sig}")

    if signals.get("system_signals"):
        lines.append("")
        lines.append(f"System / Kernel / GPU Signals ({len(signals['system_signals'])}):")
        for sig in signals["system_signals"][:15]:
            lines.append(f"  - {sig}")

    t2_res = report.get("t2_research", {})
    if t2_res:
        lines.append("")
        lines.append("T2 Security & Activation Snapshot:")
        if t2_res.get("find_my_mac") or t2_res.get("activation_lock"):
            lines.append(
                f"  Find My Mac: {t2_res.get('find_my_mac', '?')} | Activation Lock: {t2_res.get('activation_lock', '?')}"
            )
        if t2_res.get("panic_summary_line"):
            lines.append(f"  {t2_res['panic_summary_line']}")

    inst = report.get("installer_stage", {})
    if inst.get("present"):
        lines.append("")
        lines.append("Installer / Update Assistant Stage:")
        lines.append(
            f"  macOS Install Data: {inst.get('install_data_found')} "
            f"| Captured files: {len(inst.get('install_data_files', []))} "
            f"| USB installers: {len(inst.get('usb_installers', []))} "
            f"| Recovery install.log: {inst.get('recovery_install_log_present')}"
        )
        for uinst in inst.get("usb_installers", []):
            u_apps = ", ".join(uinst.get("apps", [])) or "installer media"
            lines.append(
                f"  USB Installer [{uinst.get('volume', '?')}]: {uinst.get('device', '?')} "
                f"({uinst.get('location', '?')}, {uinst.get('protocol', '?')}) "
                f"EFI={uinst.get('companion_efi', 'none')} | {u_apps}"
            )
        for nv in inst.get("installer_nvram_keys", [])[:10]:
            lines.append(f"  NVRAM: {nv}")

    t2 = report.get("t2_arv", {})
    if t2.get("present"):
        lines.append("")
        lines.append("T2 ARV / Root-Hash Triage:")
        lines.append(
            f"  Host T2: {t2.get('is_any_t2')} (Dropped T2={t2.get('is_dropped_t2')}) "
            f"| EFI Dropped T2: {t2.get('efi_targets_dropped_t2')} | Tahoe Context: {t2.get('is_tahoe')} "
            f"| x86legacyap Booter Patch: {t2.get('has_x86legacyap_booter_patch')}"
        )
        if t2.get("hardware_model") or t2.get("bridge_hardware_model") or t2.get("apple_secure_boot_policy"):
            lines.append(
                f"  T2 NVRAM: HardwareModel={t2.get('hardware_model') or '(none)'} "
                f"| BridgeOSHardwareModel={t2.get('bridge_hardware_model') or '(none)'} "
                f"| AppleSecureBootPolicy={t2.get('apple_secure_boot_policy') or '(unknown)'}"
            )
        if t2.get("bridge_os_version"):
            lines.append(f"  iBridge Firmware: {t2['bridge_os_version']}")
        if t2.get("apple_coprocessor_version"):
            lines.append(f"  Coprocessor: {t2['apple_coprocessor_version']}")
        if t2.get("downlevel_cryptexes"):
            lines.append(f"  Down-Level Cryptexes ({len(t2['downlevel_cryptexes'])}): {', '.join(t2['downlevel_cryptexes'][:5])}")
        if t2.get("wifi_firmware_chips"):
            chip_desc = ", ".join(f"{k}={v} files" for k, v in sorted(t2["wifi_firmware_chips"].items()))
            lines.append(f"  T2 Wi-Fi Firmware: {chip_desc}")
        if t2.get("wifi_loaded_kexts"):
            lines.append(f"  T2 Wi-Fi Kexts Loaded: {len(t2['wifi_loaded_kexts'])}")
        pb_vols = t2.get("preboot_volumes", {})
        if pb_vols:
            for pb_id, pb_info in pb_vols.items():
                active_mark = " [ACTIVE]" if pb_id == t2.get("active_preboot_uuid") else ""
                mans = pb_info.get("manifests", [])
                lines.append(
                    f"  Preboot {pb_id} ({pb_info.get('label', '?')}){active_mark}: "
                    f"{len(mans)} manifest(s): {', '.join(mans) if mans else '(none)'}"
                )
        elif t2.get("preboot_manifests"):
            lines.append(f"  Preboot manifests ({len(t2['preboot_manifests'])}): {', '.join(t2['preboot_manifests'])}")
        for be in t2.get("boot_efi_matches", []):
            lines.append(f"  boot.efi SBGMFNS: {be['path']} -> matches={be['matches']} ({be['offsets']})")
        for sig in t2.get("arv_signals", [])[:10]:
            lines.append(f"  ARV signal: {sig}")
        for sig in t2.get("sep_signals", [])[:10]:
            lines.append(f"  SEP/T2 signal: {sig}")
        if report.get("nvram_panic_info"):
            first_panic_line = report["nvram_panic_info"].splitlines()[0][:180]
            lines.append(f"  NVRAM aapl,panic-info: {first_panic_line}")
        for warn in t2.get("warnings", []):
            lines.append(f"  WARNING [{warn['code']}]: {warn['message']}")

    if report.get("offline_target"):
        off = report["offline_target"]
        off_bus = ", ".join(p for p in (off.get("device_location"), off.get("bus_protocol"), off.get("apfs_container")) if p)
        off_bus_str = f" [{off_bus}]" if off_bus else ""
        diag_store = off.get("diagnostics_store") or {}
        diag_store_str = ""
        if diag_store.get("present"):
            mb = max(1, (int(diag_store.get("total_bytes", 0)) + 1048575) // 1048576)
            diag_store_str = f", diagnostics_store={diag_store.get('tracev3_count', 0)} tracev3 (~{mb} MB)"
        lines.append("")
        lines.append(
            f"Offline Target Volume{off_bus_str}: {len(off['patcher_logs'])} patcher logs, "
            f"{len(off['diagnostic_reports'])} diagnostic reports, "
            f"drive_info={off.get('drive_info_present', False)}{diag_store_str}"
        )

    shots = report.get("screenshots", [])
    lines.append("")
    if shots:
        lines.append(f"Screenshots & Attached Photos ({len(shots)}):")
        for s in shots:
            lines.append(f"  - {s['file']} ({s['bytes'] // 1024} KB)")
    else:
        lines.append("Screenshots & Attached Photos: none")

    return "\n".join(lines)


def _walk_json_strings(obj: Any, path: str = "") -> Iterator[tuple[str, str]]:
    if isinstance(obj, dict):
        for k, v in obj.items():
            child = f"{path}.{k}" if path else str(k)
            yield from _walk_json_strings(v, child)
    elif isinstance(obj, list):
        for idx, item in enumerate(obj):
            yield from _walk_json_strings(item, f"{path}[{idx}]")
    elif isinstance(obj, str):
        yield path, obj


def audit_health_audit_privacy(doc: dict[str, Any]) -> list[dict[str, str]]:
    """Verify a patchcraft.health_audit.v1 document has only allowlisted keys and zero PII leaks."""
    findings: list[dict[str, str]] = []
    if not isinstance(doc, dict):
        return [{"rule": "schema", "field": "$", "detail": "Health audit root must be a JSON object"}]

    if doc.get("schema") != HEALTH_AUDIT_SCHEMA:
        findings.append({"rule": "schema", "field": "schema", "detail": f"Unexpected schema {doc.get('schema')!r}"})

    extra_keys = sorted(set(doc.keys()) - HEALTH_AUDIT_ALLOWED_TOP_KEYS)
    for k in extra_keys:
        findings.append({"rule": "unexpected_key", "field": k, "detail": f"Unallowlisted top-level key {k!r}"})

    user_path_re = re.compile(r"/Users/([^/\s\"']+)")
    email_re = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
    ipv4_re = re.compile(r"(?<![0-9.])(?:\d{1,3}\.){3}\d{1,3}(?![0-9.])")
    mac_re = re.compile(r"\b(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}\b")
    uuid_re = re.compile(r"\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\b")

    for field_path, val in _walk_json_strings(doc):
        if field_path == "host.board_id" or field_path.endswith(".template_sha256"):
            continue
        for m in user_path_re.finditer(val):
            uname = m.group(1)
            if uname not in ("<USER>", "Shared", "[REDACTED]", "Deleted"):
                findings.append({"rule": "user_path", "field": field_path, "detail": f"Unredacted /Users path segment {uname!r}"})
        if email_re.search(val):
            findings.append({"rule": "email", "field": field_path, "detail": "Email address detected"})
        if ipv4_re.search(val):
            findings.append({"rule": "ipv4", "field": field_path, "detail": "IPv4 address detected"})
        if mac_re.search(val):
            findings.append({"rule": "mac_address", "field": field_path, "detail": "MAC address detected"})
        if uuid_re.search(val):
            findings.append({"rule": "uuid", "field": field_path, "detail": "UUID detected"})

    return findings


def load_health_audit_file(
    path: Path,
    *,
    private_key: Optional[Path] = None,
    key_dir: Optional[Path] = None,
) -> dict[str, Any]:
    """Load a plaintext .json or encrypted .pcenc health audit file."""
    temp_dir: Optional[Path] = None
    try:
        if is_pcenc_file(path):
            dec_path, temp_dir, meta = decrypt_pcenc_file(
                path,
                private_key=private_key,
                key_dir=key_dir,
            )
            ct = meta.get("content_type", "")
            if ct != HEALTH_AUDIT_CONTENT_TYPE:
                raise ValueError(f"{path.name}: expected content_type {HEALTH_AUDIT_CONTENT_TYPE!r}, got {ct!r}")
            raw_text = dec_path.read_text(encoding="utf-8")
        else:
            raw_text = path.read_text(encoding="utf-8")
    finally:
        if temp_dir is not None:
            shutil.rmtree(temp_dir, ignore_errors=True)

    doc = json.loads(raw_text)
    if not isinstance(doc, dict) or doc.get("schema") != HEALTH_AUDIT_SCHEMA:
        raise ValueError(f"{path.name}: not a {HEALTH_AUDIT_SCHEMA} document")
    return doc


def collect_health_audit_paths(inputs: list[Path]) -> list[Path]:
    found: list[Path] = []
    for p in inputs:
        if p.is_symlink():
            continue
        if p.is_file():
            found.append(p)
        elif p.is_dir():
            for child in sorted(p.rglob("*")):
                if child.is_symlink() or not child.is_file():
                    continue
                low = child.name.lower()
                if low.endswith(".json") or low.endswith(".pcenc"):
                    found.append(child)
    return found


def aggregate_health_audits(reports: list[dict[str, Any]]) -> dict[str, Any]:
    """Aggregate multiple patchcraft.health_audit.v1 reports into a fleet anomaly ranking."""
    by_model: dict[str, int] = {}
    by_macos: dict[str, int] = {}
    by_patcher: dict[str, int] = {}
    privacy_findings: list[dict[str, str]] = []

    sig_buckets: dict[tuple[str, str, str, str, str, str], dict[str, Any]] = {}
    crash_buckets: dict[tuple[str, str, str, str], dict[str, Any]] = {}
    sbx_buckets: dict[tuple[str, str, str], dict[str, Any]] = {}

    for idx, doc in enumerate(reports):
        for pf in audit_health_audit_privacy(doc):
            privacy_findings.append({"report_index": str(idx), **pf})

        host = doc.get("host") or {}
        patcher = doc.get("patcher") or {}
        model_id = str(host.get("smbios_model") or "Unknown")
        macos_ver = str(host.get("macos_version") or "Unknown")
        macos_build = str(host.get("macos_build") or "Unknown")
        macos_key = f"{macos_ver} ({macos_build})"
        patcher_name = str(patcher.get("name") or "none")
        patcher_ver = str(patcher.get("version") or "")
        patcher_key = f"{patcher_name} {patcher_ver}".strip()

        by_model[model_id] = by_model.get(model_id, 0) + 1
        by_macos[macos_key] = by_macos.get(macos_key, 0) + 1
        by_patcher[patcher_key] = by_patcher.get(patcher_key, 0) + 1

        seen_sig_keys: set[tuple[str, str, str, str, str, str]] = set()
        for entry in doc.get("top_log_signatures") or []:
            if not isinstance(entry, dict):
                continue
            level = str(entry.get("level") or "")
            proc = str(entry.get("process") or "")
            sender = str(entry.get("sender") or "")
            subsystem = str(entry.get("subsystem") or "")
            tmpl = str(entry.get("template") or "")
            sha = str(entry.get("template_sha256") or "")
            count = int(entry.get("count") or 0)
            rate = float(entry.get("rate_per_hour") or 0.0)
            key = (level, proc, sender, subsystem, sha, tmpl)
            b = sig_buckets.setdefault(
                key,
                {
                    "level": level,
                    "process": proc,
                    "sender": sender,
                    "subsystem": subsystem,
                    "template": tmpl,
                    "template_sha256": sha,
                    "host_count": 0,
                    "total_count": 0,
                    "rates": [],
                    "models": set(),
                    "macos_builds": set(),
                },
            )
            if key not in seen_sig_keys:
                b["host_count"] += 1
                seen_sig_keys.add(key)
            b["total_count"] += count
            b["rates"].append(rate)
            b["models"].add(model_id)
            b["macos_builds"].add(macos_build)

        seen_crash_keys: set[tuple[str, str, str, str]] = set()
        for entry in doc.get("crashes") or []:
            if not isinstance(entry, dict):
                continue
            ckey = (
                str(entry.get("kind") or "crash"),
                str(entry.get("process") or "unknown"),
                str(entry.get("exception") or "unknown"),
                str(entry.get("faulting_module") or "unknown"),
            )
            cb = crash_buckets.setdefault(
                ckey,
                {
                    "kind": ckey[0],
                    "process": ckey[1],
                    "exception": ckey[2],
                    "faulting_module": ckey[3],
                    "host_count": 0,
                    "total_count": 0,
                    "models": set(),
                },
            )
            if ckey not in seen_crash_keys:
                cb["host_count"] += 1
                seen_crash_keys.add(ckey)
            cb["total_count"] += int(entry.get("count") or 0)
            cb["models"].add(model_id)

        seen_sbx_keys: set[tuple[str, str, str]] = set()
        for entry in doc.get("sandbox_denials") or []:
            if not isinstance(entry, dict):
                continue
            skey = (
                str(entry.get("process") or "unknown"),
                str(entry.get("operation") or "unknown"),
                str(entry.get("target_class") or "<OTHER>"),
            )
            sb = sbx_buckets.setdefault(
                skey,
                {
                    "process": skey[0],
                    "operation": skey[1],
                    "target_class": skey[2],
                    "host_count": 0,
                    "total_count": 0,
                    "models": set(),
                },
            )
            if skey not in seen_sbx_keys:
                sb["host_count"] += 1
                seen_sbx_keys.add(skey)
            sb["total_count"] += int(entry.get("count") or 0)
            sb["models"].add(model_id)

    top_sigs = []
    for b in sig_buckets.values():
        rates = sorted(b["rates"])
        mid = len(rates) // 2
        med = rates[mid] if len(rates) % 2 == 1 else (rates[mid - 1] + rates[mid]) / 2.0
        top_sigs.append(
            {
                "level": b["level"],
                "process": b["process"],
                "sender": b["sender"],
                "subsystem": b["subsystem"],
                "template": b["template"],
                "template_sha256": b["template_sha256"],
                "host_count": b["host_count"],
                "total_count": b["total_count"],
                "median_rate_per_hour": round(med, 1),
                "max_rate_per_hour": round(rates[-1], 1),
                "models": sorted(b["models"]),
                "macos_builds": sorted(b["macos_builds"]),
            }
        )
    top_sigs.sort(key=lambda x: (-x["host_count"], -x["total_count"], x["template"]))

    top_crashes = [
        {
            "kind": c["kind"],
            "process": c["process"],
            "exception": c["exception"],
            "faulting_module": c["faulting_module"],
            "host_count": c["host_count"],
            "total_count": c["total_count"],
            "models": sorted(c["models"]),
        }
        for c in crash_buckets.values()
    ]
    top_crashes.sort(key=lambda x: (-x["host_count"], -x["total_count"], x["process"]))

    top_sbx = [
        {
            "process": s["process"],
            "operation": s["operation"],
            "target_class": s["target_class"],
            "host_count": s["host_count"],
            "total_count": s["total_count"],
            "models": sorted(s["models"]),
        }
        for s in sbx_buckets.values()
    ]
    top_sbx.sort(key=lambda x: (-x["host_count"], -x["total_count"], x["process"]))

    return {
        "schema": "patchcraft.health_aggregate.v1",
        "report_count": len(reports),
        "privacy_findings_total": len(privacy_findings),
        "privacy_findings": privacy_findings,
        "by_model": dict(sorted(by_model.items(), key=lambda kv: (-kv[1], kv[0]))),
        "by_macos": dict(sorted(by_macos.items(), key=lambda kv: (-kv[1], kv[0]))),
        "by_patcher": dict(sorted(by_patcher.items(), key=lambda kv: (-kv[1], kv[0]))),
        "top_log_signatures": top_sigs[:50],
        "top_crashes": top_crashes[:30],
        "top_sandbox_denials": top_sbx[:30],
    }


def render_health_aggregate_text(agg: dict[str, Any]) -> str:
    lines = [
        f"PatchCraft Health Audit Fleet Summary ({agg['report_count']} report(s))",
        f"Privacy audit findings: {agg['privacy_findings_total']}",
        "",
        "Models:",
    ]
    for m, c in agg["by_model"].items():
        lines.append(f"  - {m}: {c}")
    lines.append("")
    lines.append("macOS Versions:")
    for os_k, c in agg["by_macos"].items():
        lines.append(f"  - {os_k}: {c}")
    lines.append("")
    lines.append("Top Repeating Fault/Error Signatures:")
    if agg["top_log_signatures"]:
        for s in agg["top_log_signatures"][:15]:
            src = f"{s['process']}({s['sender']})" if s["sender"] else s["process"]
            lines.append(
                f"  - [{s['level']}] {src}: {s['total_count']} hits across {s['host_count']} host(s) "
                f"(max {s['max_rate_per_hour']}/hr, models={','.join(s['models'])}) :: {s['template']}"
            )
    else:
        lines.append("  (none)")
    lines.append("")
    lines.append("Top Crashes / Panics (7d):")
    if agg["top_crashes"]:
        for cr in agg["top_crashes"][:15]:
            lines.append(
                f"  - [{cr['kind']}] {cr['process']} | {cr['exception']} | {cr['faulting_module']} "
                f"({cr['total_count']} hits across {cr['host_count']} host(s), models={','.join(cr['models'])})"
            )
    else:
        lines.append("  (none)")
    lines.append("")
    lines.append("Top Sandbox Denials:")
    if agg["top_sandbox_denials"]:
        for sb in agg["top_sandbox_denials"][:15]:
            lines.append(
                f"  - {sb['process']} deny {sb['operation']} {sb['target_class']} "
                f"({sb['total_count']} hits across {sb['host_count']} host(s), models={','.join(sb['models'])})"
            )
    else:
        lines.append("  (none)")
    return "\n".join(lines)


def grep_bundle(bundle: BundleReader, pattern_str: str, ignore_case: bool, max_matches: int) -> list[str]:
    flags = re.IGNORECASE if ignore_case else 0
    pattern = re.compile(pattern_str, flags)
    matches: list[str] = []
    for rel, text in bundle.iter_text_files():
        for lineno, line in enumerate(text.splitlines(), 1):
            if pattern.search(line):
                matches.append(f"{rel}:{lineno}: {line}")
                if len(matches) >= max_matches:
                    return matches
    return matches


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Inspect and triage PatchCraft, BridgePatcher, and OCLP diagnostic bundles (.zip, .pcenc, or directory)."
    )
    parser.add_argument(
        "paths",
        nargs="+",
        help="One or more diagnostic .zip / .pcenc files or an extracted bundle directory.",
    )
    parser.add_argument(
        "--key-dir",
        type=str,
        default=None,
        help="Directory containing <key_id>.pem private keys for .pcenc bundles (default: $PATCHCRAFT_LOG_KEY_DIR or ~/.config/patchcraft/log-keys).",
    )
    parser.add_argument(
        "--private-key",
        type=str,
        default=None,
        help="Explicit RSA PEM private key path for decrypting .pcenc bundles.",
    )
    parser.add_argument(
        "--decrypt-out",
        type=str,
        default=None,
        help="Save the decrypted .zip from a .pcenc bundle to PATH (mode 0600) instead of deleting it on exit.",
    )
    parser.add_argument("--json", action="store_true", help="Print triage summary as JSON.")
    parser.add_argument("--grep", type=str, default=None, help="Regex search across all text logs in the bundle.")
    parser.add_argument("-i", "--ignore-case", action="store_true", help="Case-insensitive --grep search.")
    parser.add_argument("--max-matches", type=int, default=100, help="Maximum lines returned by --grep (default: 100).")
    parser.add_argument("--extract", type=str, default=None, help="Extract and merge bundle part(s) into directory (non-executable 0644; blocks flagged files).")
    parser.add_argument(
        "--allow-unsafe-extract",
        action="store_true",
        help="With --extract, allow extracting members flagged by the safety audit.",
    )
    parser.add_argument(
        "--check-safety",
        action="store_true",
        help="Audit bundle for unexpected executables, installers, scripts, and disguised binaries (exits non-zero if found).",
    )
    parser.add_argument(
        "--clamscan",
        action="store_true",
        help="Run local clamscan on the decrypted/source bundle before inspecting or extracting.",
    )
    parser.add_argument(
        "--usb-out",
        type=str,
        default=None,
        help="Write a draft OpenCore USB map plist extracted from captured USB IORegistry XML.",
    )
    parser.add_argument(
        "--check-redaction",
        action="store_true",
        help="Audit bundle for unredacted sensitive fields (exits non-zero if found).",
    )
    parser.add_argument(
        "--strict-identifiers",
        action="store_true",
        help="With --check-redaction, also flag hardware serials/MLB/UUID/ROM/ApECID even if manifest reports identifiers_redacted=false.",
    )
    parser.add_argument(
        "--aggregate-health",
        action="store_true",
        help="Aggregate one or more patchcraft.health_audit.v1 .json/.pcenc files (or directories) into a fleet anomaly report.",
    )

    args = parser.parse_args(argv)

    if args.aggregate_health:
        health_paths = collect_health_audit_paths([Path(p) for p in args.paths])
        if not health_paths:
            print("Error: no health audit .json or .pcenc files found in given path(s).", file=sys.stderr)
            return 2
        reports: list[dict[str, Any]] = []
        for hp in health_paths:
            try:
                reports.append(
                    load_health_audit_file(
                        hp,
                        private_key=Path(args.private_key) if args.private_key else None,
                        key_dir=Path(args.key_dir) if args.key_dir else None,
                    )
                )
            except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as exc:
                print(f"Error loading {hp}: {exc}", file=sys.stderr)
                return 2
        agg = aggregate_health_audits(reports)
        if args.json:
            print(json.dumps(agg, indent=2))
        else:
            print(render_health_aggregate_text(agg))
        if args.check_redaction and agg["privacy_findings_total"] > 0:
            return 1
        return 0

    try:
        reader = BundleReader(
            [Path(p) for p in args.paths],
            private_key=Path(args.private_key) if args.private_key else None,
            key_dir=Path(args.key_dir) if args.key_dir else None,
            decrypt_out=Path(args.decrypt_out) if args.decrypt_out else None,
            clamscan=args.clamscan,
        )
    except (FileNotFoundError, ValueError, RuntimeError) as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 2

    with reader as bundle:
        if bundle.decrypted_outputs:
            stream = sys.stderr if args.json else sys.stdout
            for dec_p in bundle.decrypted_outputs:
                print(f"Decrypted bundle saved to: {dec_p}", file=stream)
        if args.check_safety:
            findings = audit_safety(bundle)
            if args.json:
                print(json.dumps({"clean": len(findings) == 0, "findings": findings}, indent=2))
            elif findings:
                print(f"Safety audit flagged {len(findings)} suspicious entry/entries:", file=sys.stderr)
                for f in findings:
                    print(f"  - [{f['rule']}] {f['file']}: {f['detail']}", file=sys.stderr)
            else:
                print("Safety audit passed: no executables, installers, or suspicious binaries detected.")
            return 1 if findings else 0

        if args.extract:
            try:
                extracted = bundle.extract_merged(Path(args.extract), allow_unsafe=args.allow_unsafe_extract)
            except ValueError as exc:
                print(f"Error: {exc}", file=sys.stderr)
                return 2
            print(f"Extracted merged bundle to: {extracted}")

        if args.check_redaction:
            findings = audit_redaction(bundle, strict_identifiers=args.strict_identifiers)
            if args.json:
                print(json.dumps({"clean": len(findings) == 0, "findings": findings}, indent=2))
            elif findings:
                print(f"Redaction audit found {len(findings)} potential leak(s):", file=sys.stderr)
                for f in findings:
                    print(f"  - [{f['rule']}] {f['file']}: {f['detail']}", file=sys.stderr)
            else:
                print("Redaction audit passed: no sensitive identifiers detected.")
            return 1 if findings else 0

        if args.grep:
            hits = grep_bundle(bundle, args.grep, args.ignore_case, args.max_matches)
            for hit in hits:
                print(hit)
            return 0 if hits else 1

        report = build_triage_report(bundle)
        if args.usb_out:
            model = _resolve_model(bundle, report.get("manifest", {}))
            usb_map = _extract_usb_map(bundle, model)
            out_path = Path(args.usb_out)
            if usb_map:
                out_path.parent.mkdir(parents=True, exist_ok=True)
                with out_path.open("wb") as fp:
                    plistlib.dump(usb_map, fp, sort_keys=False)
                stream = sys.stderr if args.json else sys.stdout
                print(f"Saved draft USB map plist to: {out_path}", file=stream)
            else:
                print("No XHCI USB controllers/ports found in bundle; --usb-out file not written.", file=sys.stderr)

        if args.json:
            print(json.dumps(report, indent=2))
        else:
            print(render_text_report(report))
        return 0


if __name__ == "__main__":
    sys.exit(main())
