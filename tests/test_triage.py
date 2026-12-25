# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import hashlib
import http.server
import json
import os
import plistlib
import re
import shutil
import socketserver
import struct
import subprocess
import sys
import tempfile
import threading
import unittest
import zipfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
COLLECTOR = REPO_ROOT / "collector" / "Collect-PatchCraft-Diagnostics.command"
TRIAGE = REPO_ROOT / "tools" / "triage_bundle.py"
OBJC_RUNNER = REPO_ROOT / "build" / "test_runner"


class DiagnosticsEndToEndTests(unittest.TestCase):
    def test_collector_and_triage_default_and_redacted(self) -> None:
        tmp = Path(tempfile.mkdtemp(prefix="pcd-py-test-"))
        try:
            for redact in (False, True):
                out_dir = tmp / ("redacted" if redact else "default")
                out_dir.mkdir()
                cmd = [
                    "/bin/zsh",
                    str(COLLECTOR),
                    "--non-interactive",
                    "--no-sudo",
                    "--no-unified-log",
                    "--no-reveal",
                    "--stage",
                    "macOS Update Assistant (Stage 2 installer)",
                    "--note",
                    "Automated triage test",
                    "--out",
                    str(out_dir),
                ]
                if redact:
                    cmd.extend(["--redact-identifiers", "--no-split"])
                run = subprocess.run(cmd, capture_output=True, text=True, check=False)
                self.assertEqual(run.returncode, 0, msg=run.stdout + "\n" + run.stderr)

                zips = sorted(out_dir.glob("patchcraft-diag-*.zip"))
                self.assertGreaterEqual(len(zips), 1)
                if redact:
                    self.assertEqual(len(zips), 1)
                bundle_zip = zips[0]

                t_json = subprocess.run(
                    [sys.executable, str(TRIAGE), str(bundle_zip), "--json"],
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertEqual(t_json.returncode, 0, msg=t_json.stderr)
                report = json.loads(t_json.stdout)
                self.assertEqual(report["manifest"]["redaction"]["identifiers_redacted"], redact)
                self.assertTrue(report["installer_stage"]["present"])
                self.assertIsInstance(report["installer_stage"]["usb_installers"], list)
                self.assertIn("usb_installers_found", report["manifest"]["installer"])

                t_red = subprocess.run(
                    [sys.executable, str(TRIAGE), str(bundle_zip), "--check-redaction"],
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertEqual(t_red.returncode, 0, msg=t_red.stderr)
        finally:
            shutil.rmtree(tmp, ignore_errors=True)

    def test_triage_parses_efi_disk_info_usb_installer_and_offline_apfs_metadata(self) -> None:
        tmp = Path(tempfile.mkdtemp(prefix="pcd-triage-meta-"))
        try:
            bundle = tmp / "patchcraft-diag-MacBookPro15,1-20261206-120000"
            (bundle / "efi" / "esp_disk2s1").mkdir(parents=True)
            (bundle / "installer").mkdir(parents=True)
            (bundle / "offline_target").mkdir(parents=True)
            (bundle / "manifest.json").write_text(
                json.dumps(
                    {
                        "host": {"real_model": "MacBookPro15,1", "macos_version": "15.6", "macos_build": "24G84"},
                        "redaction": {"enabled": True, "identifiers_redacted": True},
                    }
                ),
                encoding="utf-8",
            )
            (bundle / "efi" / "esp_disk2s1" / "disk_info.txt").write_text(
                "Device Identifier: disk2s1\n"
                "Parent Whole Disk: disk2\n"
                "Device Location: External\n"
                "Protocol: USB\n"
                "Media Name: SanDisk Extreme SSD\n",
                encoding="utf-8",
            )
            (bundle / "efi" / "esp_disk2s1" / "opencore-2026-12-06.txt").write_text(
                "00:000 00:000 OC: OpenCore loaded\n",
                encoding="utf-8",
            )
            (bundle / "installer" / "usb_installers.txt").write_text(
                "=== Attached macOS Installer Volumes ===\n\n"
                "--- Installer Volume: Install macOS Tahoe ---\n"
                "Device Identifier: disk2s2\n"
                "Device Location: External\n"
                "Protocol: USB\n"
                "Media Name: SanDisk Extreme SSD\n"
                "Companion EFI Partition: disk2s1\n"
                "Installer App: Install macOS Tahoe.app (version 26.0, build 25A100)\n",
                encoding="utf-8",
            )
            (bundle / "offline_target" / "target_info.txt").write_text(
                "Target System Root: /Volumes/TahoeUSB\n"
                "Target Data Root:   /Volumes/TahoeUSB - CustomData\n"
                "APFS Container:     disk4\n"
                "APFS Volume Group:  11111111-2222-3333-4444-555555555555\n"
                "Device Location:    External\n"
                "Bus Protocol:       USB\n"
                "Media Name:         Samsung T7\n",
                encoding="utf-8",
            )
            (bundle / "offline_target" / "drive_info.txt").write_text("Panic install: /Volumes/TahoeUSB\n", encoding="utf-8")

            t_json = subprocess.run(
                [sys.executable, str(TRIAGE), str(bundle), "--json"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(t_json.returncode, 0, msg=t_json.stderr)
            report = json.loads(t_json.stdout)

            self.assertEqual(len(report["efis"]), 1)
            self.assertEqual(report["efis"][0]["disk_info"]["protocol"], "USB")
            self.assertEqual(report["efis"][0]["disk_info"]["device_location"], "External")

            usb_insts = report["installer_stage"]["usb_installers"]
            self.assertEqual(len(usb_insts), 1)
            self.assertEqual(usb_insts[0]["companion_efi"], "disk2s1")
            self.assertEqual(usb_insts[0]["protocol"], "USB")

            off = report["offline_target"]
            self.assertEqual(off["apfs_container"], "disk4")
            self.assertEqual(off["bus_protocol"], "USB")
            self.assertEqual(off["device_location"], "External")

            t_txt = subprocess.run(
                [sys.executable, str(TRIAGE), str(bundle)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(t_txt.returncode, 0, msg=t_txt.stderr)
            self.assertIn("External, USB, SanDisk Extreme SSD", t_txt.stdout)
            self.assertIn("USB Installer [Install macOS Tahoe]", t_txt.stdout)
            self.assertIn("Offline Target Volume [External, USB, disk4]", t_txt.stdout)
        finally:
            shutil.rmtree(tmp, ignore_errors=True)


def _generate_rsa_keypair(key_dir: Path, key_id: str) -> tuple[Path, Path]:
    priv = key_dir / f"{key_id}.pem"
    pub = key_dir / f"{key_id}.pub.pem"
    subprocess.run(
        ["/usr/bin/openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048", "-out", str(priv)],
        check=True,
        capture_output=True,
    )
    os.chmod(priv, 0o600)
    subprocess.run(
        ["/usr/bin/openssl", "pkey", "-in", str(priv), "-pubout", "-out", str(pub)],
        check=True,
        capture_output=True,
    )
    return priv, pub


def _make_fixture_bundle_zip(dest_zip: Path, payload_bytes: int = 160000, redacted: bool = False) -> None:
    bundle_name = "patchcraft-diag-MacBookPro15,1-20261209-010203"
    manifest = {
        "host": {"real_model": "MacBookPro15,1", "macos_version": "15.6", "macos_build": "24G84"},
        "redaction": {"enabled": True, "identifiers_redacted": redacted},
        "installer": {"usb_installers_found": 0},
    }
    with zipfile.ZipFile(dest_zip, "w", compression=zipfile.ZIP_STORED) as zf:
        zf.writestr(f"{bundle_name}/manifest.json", json.dumps(manifest))
        zf.writestr(f"{bundle_name}/SUMMARY.md", "# PatchCraft Diagnostic Summary\nModel: MacBookPro15,1\n")
        zf.writestr(f"{bundle_name}/logs/sample.log", ("T2 boot sample line\n" * (payload_bytes // 20)))


class _MockIntakeState:
    def __init__(self, store_dir: Path, accepted_key_ids: list[str], chunk_size: int = 65536) -> None:
        self.store_dir = store_dir
        self.accepted_key_ids = list(accepted_key_ids)
        self.chunk_size = chunk_size
        self.device_polls: dict[str, int] = {}
        self.uploads: dict[str, dict] = {}
        self.completed: dict[str, Path] = {}
        self.completed_meta: dict[str, dict] = {}
        self.injected_chunk_mismatch_once = False
        self.fail_next_chunk_index: int | None = None
        self.lock = threading.Lock()


def _make_mock_handler(state: _MockIntakeState):
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, format: str, *args) -> None:
            return

        def _send_json(self, code: int, obj: dict) -> None:
            raw = json.dumps(obj).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def _read_body(self) -> bytes:
            length = int(self.headers.get("Content-Length", "0"))
            return self.rfile.read(length) if length > 0 else b""

        def _check_auth(self) -> tuple[str, str] | None:
            auth = self.headers.get("Authorization", "")
            code = self.headers.get("X-Upload-Code", "")
            if auth == "Bearer pc_sess_mocktoken":
                return ("github", "alice")
            if code == "PCUP-TEST-1234":
                return ("code", "code_test1")
            return None

        def do_GET(self) -> None:
            if self.path == "/healthz":
                self._send_json(200, {"status": "ok"})
                return
            if self.path == "/v1/info":
                self._send_json(
                    200,
                    {
                        "api_version": 1,
                        "chunk_size_bytes": state.chunk_size,
                        "max_upload_bytes": 262144000,
                        "accepted_key_ids": state.accepted_key_ids,
                        "retention_days": 14,
                        "repos": [
                            {"repo": "cook0001/PatchCraft-Diagnostics", "requires_needs_logs_label": False},
                            {"repo": "cook0001/BridgePatcher", "requires_needs_logs_label": False},
                        ],
                    },
                )
                return
            self._send_json(404, {"error": "not found"})

        def do_POST(self) -> None:
            body = self._read_body()
            data = json.loads(body.decode("utf-8")) if body else {}

            if self.path == "/v1/auth/device/start":
                sid = f"ds_{len(state.device_polls) + 1}"
                state.device_polls[sid] = 0
                self._send_json(
                    200,
                    {
                        "device_session_id": sid,
                        "user_code": "TEST-CODE",
                        "verification_uri": "https://github.com/login/device",
                        "expires_in": 900,
                        "interval": 1,
                    },
                )
                return

            if self.path == "/v1/auth/device/poll":
                sid = data.get("device_session_id", "")
                with state.lock:
                    count = state.device_polls.get(sid, 0) + 1
                    state.device_polls[sid] = count
                if count == 1:
                    self._send_json(200, {"status": "authorization_pending"})
                else:
                    self._send_json(
                        200,
                        {
                            "status": "authorized",
                            "upload_token": "pc_sess_mocktoken",
                            "expires_in": 3600,
                            "github_login": "alice",
                        },
                    )
                return

            if self.path == "/v1/uploads":
                caller = self._check_auth()
                if not caller:
                    self._send_json(401, {"error": "unauthorized", "code": "unauthorized"})
                    return
                key_id = data.get("key_id", "")
                if key_id not in state.accepted_key_ids:
                    self._send_json(426, {"error": "key retired", "code": "key_id_retired"})
                    return
                total_bytes = int(data["total_bytes"])
                total_chunks = (total_bytes + state.chunk_size - 1) // state.chunk_size
                with state.lock:
                    # Resume check by caller + sha256
                    for uid, info in state.uploads.items():
                        if info["sha256"] == data["sha256"] and info["caller"] == caller and not info["done"]:
                            self._send_json(
                                200,
                                {
                                    "upload_id": uid,
                                    "chunk_size_bytes": state.chunk_size,
                                    "total_chunks": info["total_chunks"],
                                    "received_chunks": sorted(info["chunks"].keys()),
                                    "expires_at": "2026-12-10T00:00:00Z",
                                },
                            )
                            return
                    uid = f"upl_{len(state.uploads) + 1:04d}"
                    state.uploads[uid] = {
                        "caller": caller,
                        "meta": data,
                        "sha256": data["sha256"],
                        "total_bytes": total_bytes,
                        "total_chunks": total_chunks,
                        "chunks": {},
                        "done": False,
                    }
                self._send_json(
                    201,
                    {
                        "upload_id": uid,
                        "chunk_size_bytes": state.chunk_size,
                        "total_chunks": total_chunks,
                        "received_chunks": [],
                        "expires_at": "2026-12-10T00:00:00Z",
                    },
                )
                return

            if self.path.startswith("/v1/uploads/") and self.path.endswith("/complete"):
                caller = self._check_auth()
                if not caller:
                    self._send_json(401, {"error": "unauthorized"})
                    return
                parts = self.path.strip("/").split("/")
                uid = parts[2]
                with state.lock:
                    info = state.uploads.get(uid)
                    if not info:
                        self._send_json(404, {"error": "unknown upload"})
                        return
                    if len(info["chunks"]) != info["total_chunks"]:
                        self._send_json(400, {"error": "missing chunks"})
                        return
                    assembled = b"".join(info["chunks"][i] for i in range(info["total_chunks"]))
                    actual_sha = hashlib.sha256(assembled).hexdigest()
                    if actual_sha != info["sha256"]:
                        self._send_json(400, {"error": "sha256 mismatch"})
                        return
                    ref_id = f"log_{actual_sha[:12]}"
                    out_path = state.store_dir / f"{ref_id}-{Path(info['meta']['filename']).name}"
                    out_path.write_bytes(assembled)
                    info["done"] = True
                    state.completed[ref_id] = out_path
                    state.completed_meta[ref_id] = info["meta"]
                is_gh = info["meta"]["target"]["type"] == "github_issue"
                self._send_json(
                    200,
                    {
                        "reference_id": ref_id,
                        "bytes_stored": len(assembled),
                        "sha256": actual_sha,
                        "expires_at": "2026-12-23T00:00:00Z",
                        "github_comment_posted": is_gh,
                        "github_comment_url": "https://github.com/cook0001/BridgePatcher/issues/42#issuecomment-1" if is_gh else "",
                    },
                )
                return

            self._send_json(404, {"error": "not found"})

        def do_PUT(self) -> None:
            caller = self._check_auth()
            if not caller:
                self._send_json(401, {"error": "unauthorized"})
                return
            parts = self.path.strip("/").split("/")
            if len(parts) != 5 or parts[0] != "v1" or parts[1] != "uploads" or parts[3] != "chunks":
                self._send_json(404, {"error": "not found"})
                return
            uid = parts[2]
            idx = int(parts[4])
            body = self._read_body()
            expected_chunk_sha = self.headers.get("X-Chunk-SHA256", "")
            actual_chunk_sha = hashlib.sha256(body).hexdigest()
            if expected_chunk_sha != actual_chunk_sha:
                self._send_json(400, {"error": "checksum mismatch", "code": "chunk_checksum_mismatch"})
                return

            with state.lock:
                info = state.uploads.get(uid)
                if not info:
                    self._send_json(404, {"error": "unknown upload"})
                    return
                if state.fail_next_chunk_index == idx:
                    state.fail_next_chunk_index = None
                    state.injected_chunk_mismatch_once = True
                    self._send_json(400, {"error": "simulated transient checksum mismatch", "code": "chunk_checksum_mismatch"})
                    return
                if idx == 0:
                    # Validate .pcenc v1 header on Chunk 0 exactly as Go server does
                    if len(body) < 16 or body[:8] != b"PCENC01\x00":
                        self._send_json(400, {"error": "invalid pcenc magic"})
                        return
                    ver, suite, kid_len = struct.unpack(">HHH", body[8:14])
                    kid = body[14 : 14 + kid_len].decode("ascii", errors="replace")
                    if ver != 1 or suite != 1 or kid != info["meta"]["key_id"]:
                        self._send_json(400, {"error": "pcenc header mismatch"})
                        return
                info["chunks"][idx] = body

            self._send_json(200, {"index": idx, "bytes_received": len(body), "sha256": actual_chunk_sha})

    return Handler


class PrivateUploadAndCryptoTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="pcd-upload-test-"))
        self.key_dir = self.tmp / "keys"
        self.key_dir.mkdir(mode=0o700)
        self.store_dir = self.tmp / "store"
        self.store_dir.mkdir()
        self.priv1, self.pub1 = _generate_rsa_keypair(self.key_dir, "pc-log-2026-01")
        self.priv2, self.pub2 = _generate_rsa_keypair(self.key_dir, "pc-log-2026-02")

        self.state = _MockIntakeState(self.store_dir, ["pc-log-2026-01", "pc-log-2026-02"], chunk_size=65536)
        self.server = socketserver.ThreadingTCPServer(("127.0.0.1", 0), _make_mock_handler(self.state))
        self.port = self.server.server_address[1]
        self.endpoint = f"http://127.0.0.1:{self.port}"
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_objc_encrypt_upload_retry_and_python_decrypt_triage(self) -> None:
        if not OBJC_RUNNER.is_file():
            self.skipTest("build/test_runner not built; run `make test`")
        fixture_zip = self.tmp / "objc-fixture.zip"
        _make_fixture_bundle_zip(fixture_zip, payload_bytes=160000, redacted=False)

        # Inject a simulated transient chunk_checksum_mismatch on chunk 1 to verify Obj-C retry logic
        self.state.fail_next_chunk_index = 1
        env = os.environ.copy()
        env.update(
            {
                "PATCHCRAFT_UPLOAD_ENDPOINT": self.endpoint,
                "PATCHCRAFT_UPLOAD_PUBKEY": str(self.pub1),
                "PATCHCRAFT_UPLOAD_KEY_ID": "pc-log-2026-01",
                "PCD_TEST_UPLOAD_ZIP": str(fixture_zip),
                "PCD_TEST_UPLOAD_MODE": "github",
            }
        )
        run = subprocess.run([str(OBJC_RUNNER)], env=env, capture_output=True, text=True, check=False)
        self.assertEqual(run.returncode, 0, msg=run.stdout + "\n" + run.stderr)
        self.assertIn("OBJC_UPLOAD_BRIDGE_OK:log_", run.stdout)
        self.assertTrue(self.state.injected_chunk_mismatch_once)

        ref_id = run.stdout.strip().split("OBJC_UPLOAD_BRIDGE_OK:")[-1].strip()
        stored_pcenc = self.state.completed[ref_id]
        self.assertTrue(stored_pcenc.is_file())
        self.assertEqual(self.state.completed_meta[ref_id]["redacted_identifiers"], False)

        # Decrypt and triage transparently via --key-dir and verify --decrypt-out permissions
        dec_out = self.tmp / "decrypted.zip"
        triage = subprocess.run(
            [
                sys.executable,
                str(TRIAGE),
                str(stored_pcenc),
                "--key-dir",
                str(self.key_dir),
                "--decrypt-out",
                str(dec_out),
                "--json",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(triage.returncode, 0, msg=triage.stderr)
        report = json.loads(triage.stdout)
        self.assertEqual(report["manifest"]["host"]["real_model"], "MacBookPro15,1")
        self.assertTrue(dec_out.is_file())
        self.assertEqual(dec_out.stat().st_mode & 0o777, 0o600)

        # Also verify Obj-C upload via maintainer X-Upload-Code (no GitHub Device Flow)
        env["PCD_TEST_UPLOAD_MODE"] = "code"
        env["PCD_TEST_UPLOAD_CODE"] = "PCUP-TEST-1234"
        run_code = subprocess.run([str(OBJC_RUNNER)], env=env, capture_output=True, text=True, check=False)
        self.assertEqual(run_code.returncode, 0, msg=run_code.stdout + "\n" + run_code.stderr)
        self.assertIn("OBJC_UPLOAD_BRIDGE_OK:log_", run_code.stdout)

    def test_release_public_key_is_valid_and_synced_with_collector(self) -> None:
        pub_path = REPO_ROOT / "resources" / "upload_recipient_pub.pem"
        pub_text = pub_path.read_text(encoding="utf-8")
        if "-----BEGIN PUBLIC KEY-----" not in pub_text:
            res = subprocess.run(
                ["/usr/bin/env", "bash", str(REPO_ROOT / "scripts" / "build-app.sh"), "--release"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("upload_recipient_pub.pem is not configured", res.stderr)
            return

        # Extract exact PEM block from resources/upload_recipient_pub.pem and collector script
        def extract_pem(text: str) -> str:
            lines = text.splitlines()
            start = lines.index("-----BEGIN PUBLIC KEY-----")
            end = lines.index("-----END PUBLIC KEY-----", start)
            return "\n".join(lines[start : end + 1]) + "\n"

        res_pem = extract_pem(pub_text)
        cli_pem = extract_pem(COLLECTOR.read_text(encoding="utf-8"))
        self.assertEqual(res_pem, cli_pem, msg="Collector embedded public key does not match resources/upload_recipient_pub.pem")

        check_pub = subprocess.run(
            ["/usr/bin/openssl", "pkey", "-pubin", "-in", str(pub_path), "-text", "-noout"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(check_pub.returncode, 0, msg=check_pub.stderr)
        self.assertTrue(
            any(bits in check_pub.stdout for bits in ("(3072 bit)", "(4096 bit)")),
            msg=f"Expected RSA-3072 or RSA-4096 public key, got:\n{check_pub.stdout[:300]}",
        )

    def test_version_constants_are_synced(self) -> None:
        build_sh = (REPO_ROOT / "scripts" / "build-app.sh").read_text(encoding="utf-8")
        collector_sh = COLLECTOR.read_text(encoding="utf-8")
        config_h = (REPO_ROOT / "src" / "PCDUploadConfig.h").read_text(encoding="utf-8")

        m_build = re.search(r'^VERSION="\$\{VERSION:-([0-9]+\.[0-9]+\.[0-9]+)\}"$', build_sh, re.MULTILINE)
        m_cli = re.search(r'^SCRIPT_VERSION="([0-9]+\.[0-9]+\.[0-9]+)"$', collector_sh, re.MULTILINE)
        m_app = re.search(r'kPCDUploadClientVersion\s*=\s*@"([0-9]+\.[0-9]+\.[0-9]+)";', config_h)

        self.assertIsNotNone(m_build, msg="Could not parse default VERSION in scripts/build-app.sh")
        self.assertIsNotNone(m_cli, msg="Could not parse SCRIPT_VERSION in collector script")
        self.assertIsNotNone(m_app, msg="Could not parse kPCDUploadClientVersion in src/PCDUploadConfig.h")
        assert m_build and m_cli and m_app
        self.assertEqual(m_cli.group(1), m_build.group(1), msg="Collector SCRIPT_VERSION drifted from build-app.sh VERSION")
        self.assertEqual(m_app.group(1), m_build.group(1), msg="PCDUploadConfig.h kPCDUploadClientVersion drifted from build-app.sh VERSION")

    def test_triage_safety_audit_blocks_executables_disguised_macho_and_zip_bombs(self) -> None:
        # 1. Clean bundle passes --check-safety and extracts with 0644 non-executable mode
        clean_zip = self.tmp / "clean.zip"
        _make_fixture_bundle_zip(clean_zip, payload_bytes=4096, redacted=True)
        res_clean = subprocess.run(
            [sys.executable, str(TRIAGE), str(clean_zip), "--check-safety", "--json"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_clean.returncode, 0, msg=res_clean.stderr)
        self.assertTrue(json.loads(res_clean.stdout)["clean"])

        ext_dir = self.tmp / "ext_clean"
        res_ext = subprocess.run(
            [sys.executable, str(TRIAGE), str(clean_zip), "--extract", str(ext_dir)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_ext.returncode, 0, msg=res_ext.stderr)
        extracted_sample = next(ext_dir.rglob("sample.log"))
        self.assertEqual(extracted_sample.stat().st_mode & 0o777, 0o644)

        # 2. Bundle with disguised Mach-O (named .txt), .command script, and .app payload is flagged & blocks --extract
        mal_zip = self.tmp / "malicious.zip"
        with zipfile.ZipFile(mal_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            zf.writestr("patchcraft-diag-Bad-1/manifest.json", json.dumps({"redaction": {"identifiers_redacted": True}}))
            zf.writestr("patchcraft-diag-Bad-1/logs/disguised.txt", b"\xcf\xfa\xed\xfe\x07\x00\x00\x01payload")
            zf.writestr("patchcraft-diag-Bad-1/screenshots/runme.command", b"#!/bin/sh\necho bad\n")
            zf.writestr("patchcraft-diag-Bad-1/evil.app/Contents/Info.plist", b"<plist/>")

        res_mal = subprocess.run(
            [sys.executable, str(TRIAGE), str(mal_zip), "--check-safety", "--json"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_mal.returncode, 1)
        payload = json.loads(res_mal.stdout)
        self.assertFalse(payload["clean"])
        rules = {f["rule"] for f in payload["findings"]}
        self.assertIn("macho_binary", rules)
        self.assertIn("dangerous_extension", rules)
        self.assertIn("bundle_container", rules)

        blocked_ext = self.tmp / "ext_blocked"
        res_block = subprocess.run(
            [sys.executable, str(TRIAGE), str(mal_zip), "--extract", str(blocked_ext)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_block.returncode, 2)
        self.assertIn("Refusing to extract", res_block.stderr)
        self.assertFalse(blocked_ext.exists())

        # 3. High-ratio zip bomb (>1000:1 on >=16 MiB) is rejected at open time before reading
        bomb_zip = self.tmp / "bomb.zip"
        with zipfile.ZipFile(bomb_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
            zf.writestr("patchcraft-diag-Bomb-1/logs/zeroes.log", b"\x00" * (20 * 1024 * 1024))
        res_bomb = subprocess.run(
            [sys.executable, str(TRIAGE), str(bomb_zip), "--json"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_bomb.returncode, 2)
        self.assertIn("zip bomb", res_bomb.stderr.lower())

    def test_zsh_cli_upload_device_flow_code_key_rotation_and_tamper_rejection(self) -> None:
        fixture_zip = self.tmp / "cli-fixture.zip"
        _make_fixture_bundle_zip(fixture_zip, payload_bytes=150000, redacted=True)

        # 1. CLI upload via GitHub Device Flow using key #2 (verifies multi-key rotation lookup)
        run_gh = subprocess.run(
            [
                "/bin/zsh",
                str(COLLECTOR),
                "--non-interactive",
                "--upload-file",
                str(fixture_zip),
                "--upload-url",
                "https://github.com/cook0001/BridgePatcher/issues/42",
                "--upload-endpoint",
                self.endpoint,
                "--upload-pubkey",
                str(self.pub2),
                "--upload-key-id",
                "pc-log-2026-02",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(run_gh.returncode, 0, msg=run_gh.stdout + "\n" + run_gh.stderr)
        self.assertIn("UPLOAD_REFERENCE_ID: log_", run_gh.stdout)
        ref_gh = [line for line in run_gh.stdout.splitlines() if "UPLOAD_REFERENCE_ID:" in line][0].split()[-1]
        pcenc_gh = self.state.completed[ref_gh]
        self.assertEqual(self.state.completed_meta[ref_gh]["key_id"], "pc-log-2026-02")
        self.assertEqual(self.state.completed_meta[ref_gh]["redacted_identifiers"], True)

        # Verify triage_bundle.py automatically picks pc-log-2026-02.pem from --key-dir
        t_gh = subprocess.run(
            [sys.executable, str(TRIAGE), str(pcenc_gh), "--key-dir", str(self.key_dir), "--json"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(t_gh.returncode, 0, msg=t_gh.stderr)
        self.assertEqual(json.loads(t_gh.stdout)["manifest"]["redaction"]["identifiers_redacted"], True)

        # 2. CLI upload via maintainer one-time upload code (X-Upload-Code)
        run_code = subprocess.run(
            [
                "/bin/zsh",
                str(COLLECTOR),
                "--non-interactive",
                "--upload-file",
                str(fixture_zip),
                "--upload-code",
                "PCUP-TEST-1234",
                "--upload-endpoint",
                self.endpoint,
                "--upload-pubkey",
                str(self.pub1),
                "--upload-key-id",
                "pc-log-2026-01",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(run_code.returncode, 0, msg=run_code.stdout + "\n" + run_code.stderr)
        self.assertIn("UPLOAD_REFERENCE_ID: log_", run_code.stdout)

        # 3. Retired key_id is rejected before uploading
        run_retired = subprocess.run(
            [
                "/bin/zsh",
                str(COLLECTOR),
                "--non-interactive",
                "--upload-file",
                str(fixture_zip),
                "--upload-code",
                "PCUP-TEST-1234",
                "--upload-endpoint",
                self.endpoint,
                "--upload-pubkey",
                str(self.pub1),
                "--upload-key-id",
                "pc-log-retired-99",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(run_retired.returncode, 0)
        self.assertIn("retired", run_retired.stderr.lower())

        # 4. Tamper tests: flipping 1 byte in header, wrapped_key, iv, ciphertext, or hmac_tag must fail
        raw = bytearray(pcenc_gh.read_bytes())
        for label, offset in [
            ("magic", 0),
            ("key_id", 16),
            ("wrapped_key", 64),
            ("ciphertext", len(raw) - 64),
            ("hmac_tag", len(raw) - 1),
        ]:
            tampered = bytearray(raw)
            tampered[offset] ^= 0x01
            bad_path = self.tmp / f"tampered-{label}.pcenc"
            bad_path.write_bytes(bytes(tampered))
            res = subprocess.run(
                [sys.executable, str(TRIAGE), str(bad_path), "--key-dir", str(self.key_dir)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(res.returncode, 0, msg=f"Tamper test '{label}' unexpectedly succeeded")


class ZipLimitsChunkingAndOfflineDiagnosticsTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="pcd-limits-diag-test-"))

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def _make_mock_diagnostics_store(self, diag_dir: Path, *, persist_sizes: list[int], special_sizes: list[int]) -> None:
        (diag_dir / "Persist").mkdir(parents=True, exist_ok=True)
        (diag_dir / "Special").mkdir(parents=True, exist_ok=True)
        (diag_dir / "HighVolume").mkdir(parents=True, exist_ok=True)
        (diag_dir / "Signpost").mkdir(parents=True, exist_ok=True)
        (diag_dir / "timesync").mkdir(parents=True, exist_ok=True)

        version_plist = (
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
            '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
            '<plist version="1.0"><dict>'
            '<key>Identifier</key><string>6C169851-2F0C-49EF-8699-5E34EC3293A6</string>'
            '<key>Version</key><integer>7</integer>'
            '</dict></plist>\n'
        )
        (diag_dir / "version.plist").write_text(version_plist, encoding="utf-8")

        ts_path = diag_dir / "timesync" / "0000000000000002.timesync"
        ts_path.write_bytes(b"\xb0\xbb\x30\x00" + b"\x00" * 512)

        # Write oldest -> newest with strictly increasing mtimes so (N.om) order is deterministic
        base_mtime = 1700000000
        for idx, sz in enumerate(persist_sizes, 1):
            p = diag_dir / "Persist" / f"000000000000000{idx}.tracev3"
            payload = b"\x00\x10\x00\x00\x11\x00\x00\x00" + os.urandom(max(0, sz - 8))
            p.write_bytes(payload[:sz])
            os.utime(p, (base_mtime + idx * 10, base_mtime + idx * 10))

        for idx, sz in enumerate(special_sizes, 1):
            p = diag_dir / "Special" / f"000000000000010{idx}.tracev3"
            payload = b"\x00\x10\x00\x00\x11\x00\x00\x00" + os.urandom(max(0, sz - 8))
            p.write_bytes(payload[:sz])
            os.utime(p, (base_mtime + idx * 10, base_mtime + idx * 10))

        (diag_dir / "Signpost" / "0000000000000001.tracev3").write_bytes(b"\x00\x10\x00\x00" + b"S" * 4096)
        os.symlink("/etc/hosts", diag_dir / "Persist" / "0000000000000099.tracev3")

        uuid_dir = diag_dir.parent / "uuidtext" / "00"
        uuid_dir.mkdir(parents=True, exist_ok=True)
        (uuid_dir / "deadbeef").write_bytes(b"UUIDTEXT_SHOULD_NOT_BE_COPIED")

    def test_triage_zip_limits_offline_diagnostics_and_chunked_unified_logs(self) -> None:
        tools_dir = str(REPO_ROOT / "tools")
        if tools_dir not in sys.path:
            sys.path.insert(0, tools_dir)
        import triage_bundle  # type: ignore

        self.assertEqual(triage_bundle.MAX_ZIP_ENTRY_BYTES, 512 * 1024 * 1024)
        self.assertEqual(triage_bundle.MAX_ZIP_TOTAL_UNCOMPRESSED_BYTES, 2 * 1024 * 1024 * 1024)

        # Verify single-entry limit and cumulative multi-part total limit are enforced
        z1 = self.tmp / "part1.zip"
        z2 = self.tmp / "part2.zip"
        with zipfile.ZipFile(z1, "w", compression=zipfile.ZIP_STORED) as zf:
            zf.writestr("patchcraft-diag-Lim-1/logs/a.log", b"A" * 1000)
        with zipfile.ZipFile(z2, "w", compression=zipfile.ZIP_STORED) as zf:
            zf.writestr("patchcraft-diag-Lim-1/logs/b.log", b"B" * 1000)

        orig_entry = triage_bundle.MAX_ZIP_ENTRY_BYTES
        orig_total = triage_bundle.MAX_ZIP_TOTAL_UNCOMPRESSED_BYTES
        try:
            triage_bundle.MAX_ZIP_ENTRY_BYTES = 512
            with self.assertRaises(ValueError) as ctx_entry:
                triage_bundle.BundleReader([z1])
            self.assertIn("Zip safety limit exceeded", str(ctx_entry.exception))

            triage_bundle.MAX_ZIP_ENTRY_BYTES = 1200
            triage_bundle.MAX_ZIP_TOTAL_UNCOMPRESSED_BYTES = 1500
            with self.assertRaises(ValueError) as ctx_total:
                triage_bundle.BundleReader([z1, z2])
            self.assertIn("total uncompressed size", str(ctx_total.exception))
        finally:
            triage_bundle.MAX_ZIP_ENTRY_BYTES = orig_entry
            triage_bundle.MAX_ZIP_TOTAL_UNCOMPRESSED_BYTES = orig_total

        # Build a clean bundle with chunked unified_boot_full_part001..002.log and offline_target/diagnostics/
        bundle_zip = self.tmp / "chunked-offline.zip"
        root = "patchcraft-diag-MacBookPro15,4-20261213-120000"
        manifest = {
            "host": {"real_model": "MacBookPro15,4", "macos_version": "15.6", "macos_build": "24G84"},
            "redaction": {"enabled": True, "identifiers_redacted": False},
        }
        version_plist = (
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
            '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
            '<plist version="1.0"><dict>'
            '<key>Identifier</key><string>6C169851-2F0C-49EF-8699-5E34EC3293A6</string>'
            '<key>Version</key><integer>7</integer>'
            '</dict></plist>\n'
        )
        with zipfile.ZipFile(bundle_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            zf.writestr(f"{root}/manifest.json", json.dumps(manifest))
            zf.writestr(f"{root}/logs/unified_full/unified_boot_full_part001.log", "2026-12-13 01:00:00 MARKER_PART_ONE\n")
            zf.writestr(f"{root}/logs/unified_full/unified_boot_full_part002.log", "2026-12-13 02:00:00 MARKER_PART_TWO\n")
            zf.writestr(f"{root}/offline_target/target_info.txt", "Target System Root: /Volumes/Tahoe\n")
            zf.writestr(f"{root}/offline_target/diagnostics/version.plist", version_plist)
            zf.writestr(f"{root}/offline_target/diagnostics/timesync/0000000000000002.timesync", b"\xb0\xbb\x30\x00" + b"\x00" * 64)
            zf.writestr(f"{root}/offline_target/diagnostics/Persist/0000000000000001.tracev3", b"\x00\x10\x00\x00" + b"\x11" * 128)
            zf.writestr(f"{root}/offline_target/diagnostics/Special/0000000000000002.tracev3", b"\x00\x10\x00\x00" + b"\x22" * 128)

        res_safe = subprocess.run(
            [sys.executable, str(TRIAGE), str(bundle_zip), "--check-safety", "--json"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_safe.returncode, 0, msg=res_safe.stderr)
        self.assertTrue(json.loads(res_safe.stdout)["clean"])

        res_red = subprocess.run(
            [sys.executable, str(TRIAGE), str(bundle_zip), "--check-redaction"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_red.returncode, 0, msg=res_red.stderr)

        res_grep = subprocess.run(
            [sys.executable, str(TRIAGE), str(bundle_zip), "--grep", "MARKER_PART_"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_grep.returncode, 0, msg=res_grep.stderr)
        grep_lines = res_grep.stdout.strip().splitlines()
        self.assertEqual(len(grep_lines), 2)
        self.assertIn("unified_boot_full_part001.log", grep_lines[0])
        self.assertIn("unified_boot_full_part002.log", grep_lines[1])

        res_json = subprocess.run(
            [sys.executable, str(TRIAGE), str(bundle_zip), "--json"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_json.returncode, 0, msg=res_json.stderr)
        rep = json.loads(res_json.stdout)
        ds = rep["offline_target"]["diagnostics_store"]
        self.assertTrue(ds["present"])
        self.assertTrue(ds["has_version_plist"])
        self.assertEqual(ds["tracev3_count"], 2)
        self.assertEqual(ds["timesync_count"], 1)

        res_txt = subprocess.run(
            [sys.executable, str(TRIAGE), str(bundle_zip)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_txt.returncode, 0, msg=res_txt.stderr)
        self.assertIn("diagnostics_store=2 tracev3", res_txt.stdout)

        ext_dir = self.tmp / "extracted"
        res_ext = subprocess.run(
            [sys.executable, str(TRIAGE), str(bundle_zip), "--extract", str(ext_dir)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_ext.returncode, 0, msg=res_ext.stderr)
        ext_trace = ext_dir / root / "offline_target" / "diagnostics" / "Persist" / "0000000000000001.tracev3"
        self.assertTrue(ext_trace.is_file())
        self.assertEqual(ext_trace.stat().st_mode & 0o777, 0o644)

        # Disguised Mach-O or shebang script inside offline_target/diagnostics/ must still be caught
        bad_diag_zip = self.tmp / "bad-diag.zip"
        with zipfile.ZipFile(bad_diag_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            zf.writestr(f"{root}/manifest.json", json.dumps(manifest))
            zf.writestr(f"{root}/offline_target/diagnostics/Persist/evil.tracev3", b"\xcf\xfa\xed\xfe\x07\x00\x00\x01")
            zf.writestr(f"{root}/offline_target/diagnostics/Special/script.tracev3", b"#!/bin/sh\necho bad\n")
        res_bad = subprocess.run(
            [sys.executable, str(TRIAGE), str(bad_diag_zip), "--check-safety", "--json"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_bad.returncode, 1)
        bad_rules = {f["rule"] for f in json.loads(res_bad.stdout)["findings"]}
        self.assertIn("macho_binary", bad_rules)
        self.assertIn("shebang_script", bad_rules)

    def test_collector_helpers_chunking_split_packaging_and_bounded_offline_store(self) -> None:
        # Load collector function definitions without invoking main "$@"
        src_lines = COLLECTOR.read_text(encoding="utf-8").splitlines()
        self.assertEqual(src_lines[-1].strip(), 'main "$@"')
        lib_script = self.tmp / "collector_lib.zsh"
        lib_script.write_text("\n".join(src_lines[:-1]) + "\n", encoding="utf-8")

        # 1. Bounded offline diagnostics store copy respects byte budget, prefers newest, skips symlinks/Signpost/uuidtext
        src_diag = self.tmp / "fake_target" / "private" / "var" / "db" / "diagnostics"
        self._make_mock_diagnostics_store(
            src_diag,
            persist_sizes=[40000, 40000, 40000],  # 1=oldest, 3=newest
            special_sizes=[15000, 15000],  # 1=oldest, 2=newest
        )
        dst_diag = self.tmp / "copied_diag"
        # Cap at 100000 bytes: Special limit = 25000 -> picks newest Special (15000); Persist gets remaining -> picks 2 newest (80000)
        run_copy = subprocess.run(
            [
                "/bin/zsh",
                "-c",
                f'source "{lib_script}" && copy_offline_diagnostics_store "{src_diag}" "{dst_diag}" 100000',
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(run_copy.returncode, 0, msg=run_copy.stdout + "\n" + run_copy.stderr)
        self.assertTrue((dst_diag / "version.plist").is_file())
        self.assertTrue((dst_diag / "timesync" / "0000000000000002.timesync").is_file())
        self.assertEqual(
            sorted(p.name for p in (dst_diag / "Special").glob("*.tracev3")),
            ["0000000000000102.tracev3"],
        )
        self.assertEqual(
            sorted(p.name for p in (dst_diag / "Persist").glob("*.tracev3")),
            ["0000000000000002.tracev3", "0000000000000003.tracev3"],
        )
        self.assertFalse((dst_diag / "Persist" / "0000000000000099.tracev3").exists())
        self.assertFalse((dst_diag / "Signpost").exists())
        self.assertFalse((dst_diag / "uuidtext").exists())
        total_copied = sum(p.stat().st_size for p in dst_diag.rglob("*") if p.is_file())
        self.assertLessEqual(total_copied, 100000)

        # 2. chunk_unified_full_log + package_archives (both SPLIT_MB=0 and SPLIT_MB=1 with pre-chunked logs + offline diagnostics)
        work_dir = self.tmp / "work"
        out_nosplit = self.tmp / "out_nosplit"
        out_split = self.tmp / "out_split"
        bundle_name = "patchcraft-diag-MacBookPro15,4-20261213-120000"
        stage_dir = work_dir / bundle_name
        (stage_dir / "logs" / "unified_full").mkdir(parents=True)
        out_nosplit.mkdir()
        out_split.mkdir()
        (stage_dir / "SUMMARY.md").write_text("# Summary\n", encoding="utf-8")
        (stage_dir / "manifest.json").write_text(
            json.dumps({"host": {"real_model": "MacBookPro15,4"}, "redaction": {"identifiers_redacted": False}}),
            encoding="utf-8",
        )

        # Create 2.4 MiB incompressible-ish text log (random hex tokens) so both chunking and zip splitting engage
        full_log = stage_dir / "logs" / "unified_full" / "unified_boot_full.log"
        rng_lines = [f"2026-12-13 01:00:00 {os.urandom(36).hex()}\n" for _ in range(26000)]
        original_log_bytes = "".join(rng_lines).encode("ascii")
        full_log.write_bytes(original_log_bytes)

        # Add ~1.6 MiB of incompressible offline_target/diagnostics .tracev3 files to force part4 split in SPLIT_MB=1 mode
        self._make_mock_diagnostics_store(
            stage_dir / "offline_target" / "diagnostics",
            persist_sizes=[700000, 700000],
            special_sizes=[250000],
        )
        # Remove test symlink & signpost from staged dir since copy_offline_diagnostics_store wouldn't put them there
        (stage_dir / "offline_target" / "diagnostics" / "Persist" / "0000000000000099.tracev3").unlink()
        shutil.rmtree(stage_dir / "offline_target" / "diagnostics" / "Signpost")
        shutil.rmtree(stage_dir / "offline_target" / "uuidtext")

        zsh_driver = f"""
source "{lib_script}"
WORK_DIR="{work_dir}"
STAGE_DIR="{stage_dir}"
BUNDLE_NAME="{bundle_name}"
LOG_FILE="{work_dir}/test.log"
UNIFIED_LOG_CHUNK_MB=1
parts="$(chunk_unified_full_log "{full_log}" 1)"
print -r -- "PARTS=$parts"
OUT_DIR="{out_nosplit}"
SPLIT_MB=0
OUTPUT_ARCHIVES=()
package_archives
OUT_DIR="{out_split}"
SPLIT_MB=1
OUTPUT_ARCHIVES=()
package_archives
"""
        run_pkg = subprocess.run(["/bin/zsh", "-c", zsh_driver], capture_output=True, text=True, check=False)
        self.assertEqual(run_pkg.returncode, 0, msg=run_pkg.stdout + "\n" + run_pkg.stderr)
        self.assertIn("PARTS=3", run_pkg.stdout)

        # Verify single-archive (--no-split / --upload) zip contains chunked part001..003 and byte-exact log
        nosplit_zips = sorted(out_nosplit.glob("*.zip"))
        self.assertEqual(len(nosplit_zips), 1)
        with zipfile.ZipFile(nosplit_zips[0], "r") as zf:
            names = set(zf.namelist())
            self.assertNotIn(f"{bundle_name}/logs/unified_full/unified_boot_full.log", names)
            part_names = sorted(n for n in names if "/logs/unified_full/unified_boot_full_part" in n)
            self.assertEqual(len(part_names), 3)
            reconstructed = b"".join(zf.read(n) for n in part_names)
            self.assertEqual(reconstructed, original_log_bytes)

        # Verify split-archive (SPLIT_MB=1) created core + unified-log + offline-diagnostics parts and merges cleanly
        split_zips = sorted(out_split.glob("*.zip"))
        split_names = [p.name for p in split_zips]
        self.assertTrue(any("part1-core.zip" in n for n in split_names), msg=split_names)
        self.assertTrue(any("unified-log.zip" in n for n in split_names), msg=split_names)
        self.assertTrue(any("offline-diagnostics.zip" in n for n in split_names), msg=split_names)

        merged_dir = self.tmp / "merged_split"
        res_merge = subprocess.run(
            [sys.executable, str(TRIAGE), *[str(p) for p in split_zips], "--extract", str(merged_dir)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_merge.returncode, 0, msg=res_merge.stderr)
        merged_root = merged_dir / bundle_name
        merged_log_parts = sorted((merged_root / "logs" / "unified_full").glob("unified_boot_full_part*.log"))
        self.assertGreaterEqual(len(merged_log_parts), 2)
        self.assertEqual(b"".join(p.read_bytes() for p in merged_log_parts), original_log_bytes)
        self.assertTrue((merged_root / "offline_target" / "diagnostics" / "version.plist").is_file())
        self.assertTrue((merged_root / "offline_target" / "diagnostics" / "Persist" / "0000000000000001.tracev3").is_file())
        self.assertTrue((merged_root / "offline_target" / "diagnostics" / "Persist" / "0000000000000002.tracev3").is_file())
        self.assertTrue((merged_root / "offline_target" / "diagnostics" / "Special" / "0000000000000101.tracev3").is_file())

    def test_collector_end_to_end_target_offline_diagnostics_and_redact_skip(self) -> None:
        # Build a mock APFS System + Data target pair ("MockTahoe" + "MockTahoe - Data")
        sys_vol = self.tmp / "MockTahoe"
        data_vol = self.tmp / "MockTahoe - Data"
        (sys_vol / "System" / "Library" / "CoreServices").mkdir(parents=True)
        (sys_vol / "System" / "Library" / "CoreServices" / "SystemVersion.plist").write_text(
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
            '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
            '<plist version="1.0"><dict>'
            '<key>ProductVersion</key><string>26.7.3</string>'
            '<key>ProductBuildVersion</key><string>25G342</string>'
            '</dict></plist>\n',
            encoding="utf-8",
        )
        self._make_mock_diagnostics_store(
            data_vol / "private" / "var" / "db" / "diagnostics",
            persist_sizes=[16384],
            special_sizes=[8192],
        )

        # Load collector functions without main "$@" to exercise collect_offline_target + summary + packaging
        # across all offline diagnostics modes without scanning the host's live unified log datastore.
        src_lines = COLLECTOR.read_text(encoding="utf-8").splitlines()
        lib_script = self.tmp / "collector_lib_offline.zsh"
        lib_script.write_text("\n".join(src_lines[:-1]) + "\n", encoding="utf-8")

        def run_offline_stage(name: str, target_path: Path, *, include_unified: int, redact: int) -> Path:
            wdir = self.tmp / f"w_{name}"
            odir = self.tmp / f"o_{name}"
            bname = f"patchcraft-diag-MacBookPro15,4-20261213-12000{name[-1]}"
            sdir = wdir / bname
            sdir.mkdir(parents=True)
            odir.mkdir()
            driver = f"""
source "{lib_script}"
WORK_DIR="{wdir}"
STAGE_DIR="{sdir}"
OUT_DIR="{odir}"
BUNDLE_NAME="{bname}"
LOG_FILE="{sdir}/collection.log"
: > "$LOG_FILE"
TARGET_VOL="{target_path}"
INCLUDE_UNIFIED_LOG={include_unified}
REDACT_IDENTIFIERS={redact}
SPLIT_MB=0
OUTPUT_ARCHIVES=()
collect_offline_target
generate_summary_and_manifest
package_archives
"""
            res = subprocess.run(["/bin/zsh", "-c", driver], capture_output=True, text=True, check=False)
            self.assertEqual(res.returncode, 0, msg=res.stdout + "\n" + res.stderr)
            zips = sorted(odir.glob("patchcraft-diag-*.zip"))
            self.assertEqual(len(zips), 1)
            return zips[0]

        # 1. Default private mode captures bounded offline_target/diagnostics/ and skips uuidtext/Signpost/symlinks
        priv_zip = run_offline_stage("priv1", sys_vol, include_unified=1, redact=0)
        res_priv_json = subprocess.run(
            [sys.executable, str(TRIAGE), str(priv_zip), "--json"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_priv_json.returncode, 0, msg=res_priv_json.stderr)
        priv_rep = json.loads(res_priv_json.stdout)
        ds = priv_rep["offline_target"]["diagnostics_store"]
        self.assertTrue(ds["present"])
        self.assertTrue(ds["has_version_plist"])
        self.assertEqual(ds["tracev3_count"], 2)
        self.assertEqual(ds["timesync_count"], 1)
        self.assertEqual(priv_rep["manifest"]["panic_install"]["offline_diagnostics_files"], 2)

        with zipfile.ZipFile(priv_zip, "r") as zf:
            names = zf.namelist()
            self.assertFalse(any("uuidtext" in n for n in names))
            self.assertFalse(any("Signpost" in n for n in names))
            self.assertFalse(any("0000000000000099.tracev3" in n for n in names))

        res_priv_safe = subprocess.run(
            [sys.executable, str(TRIAGE), str(priv_zip), "--check-safety"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_priv_safe.returncode, 0, msg=res_priv_safe.stderr)

        # 2. --redact-identifiers mode skips raw binary .tracev3 so unredacted binaries never enter public bundles
        red_zip = run_offline_stage("red2", sys_vol, include_unified=1, redact=1)
        res_red_json = subprocess.run(
            [sys.executable, str(TRIAGE), str(red_zip), "--json"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_red_json.returncode, 0, msg=res_red_json.stderr)
        red_rep = json.loads(res_red_json.stdout)
        self.assertFalse(red_rep["offline_target"]["diagnostics_store"]["present"])
        self.assertIn("--redact-identifiers", red_rep["manifest"]["panic_install"]["offline_diagnostics_status"])

        res_red_chk = subprocess.run(
            [sys.executable, str(TRIAGE), str(red_zip), "--check-redaction"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_red_chk.returncode, 0, msg=res_red_chk.stderr)

        # 3. Empty readable diagnostics dir reports "not found" rather than "unavailable (needs admin access)"
        empty_sys = self.tmp / "EmptyVol"
        (empty_sys / "private" / "var" / "db" / "diagnostics").mkdir(parents=True)
        empty_zip = run_offline_stage("empty3", empty_sys, include_unified=1, redact=0)
        res_empty_json = subprocess.run(
            [sys.executable, str(TRIAGE), str(empty_zip), "--json"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_empty_json.returncode, 0, msg=res_empty_json.stderr)
        empty_rep = json.loads(res_empty_json.stdout)
        self.assertEqual(empty_rep["manifest"]["panic_install"]["offline_diagnostics_status"], "not found")

        # 4. Full CLI run with --target and --no-unified-log records skip status cleanly
        out_cli = self.tmp / "e2e_cli_nounified"
        out_cli.mkdir()
        run_cli = subprocess.run(
            [
                "/bin/zsh",
                str(COLLECTOR),
                "--non-interactive",
                "--no-sudo",
                "--no-reveal",
                "--no-split",
                "--no-unified-log",
                "--target",
                str(sys_vol),
                "--out",
                str(out_cli),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(run_cli.returncode, 0, msg=run_cli.stdout + "\n" + run_cli.stderr)
        cli_zip = sorted(out_cli.glob("patchcraft-diag-*.zip"))[0]
        res_cli_json = subprocess.run(
            [sys.executable, str(TRIAGE), str(cli_zip), "--json"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_cli_json.returncode, 0, msg=res_cli_json.stderr)
        cli_rep = json.loads(res_cli_json.stdout)
        self.assertFalse(cli_rep["offline_target"]["diagnostics_store"]["present"])
        self.assertIn("--no-unified-log", cli_rep["manifest"]["panic_install"]["offline_diagnostics_status"])

    def test_triage_recent_t2_failure_signatures_and_efi_hygiene(self) -> None:
        # 1. Synthetic dropped-T2 Tahoe bundle hitting down-level Safari Cryptex panic,
        #    IOKitWaitQuiet userspace stall, mid-install NVRAM clear, Wi-Fi staging/error,
        #    and EFI hygiene issues.
        bad_dir = self.tmp / "t2_recent_bad"
        (bad_dir / "efi" / "disk0s1").mkdir(parents=True)
        (bad_dir / "system").mkdir(parents=True)
        (bad_dir / "installer" / "install_data_files").mkdir(parents=True)

        (bad_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "collector_version": "1.3.0",
                    "environment": {"is_recovery": False},
                    "host": {
                        "real_model": "MacBookAir8,2",
                        "reported_model": "MacBookAir8,2",
                        "macos_version": "26.7.3",
                        "xnu_release": "25.6.0",
                    },
                }
            ),
            encoding="utf-8",
        )
        (bad_dir / "system" / "t2_arv_status.txt").write_text(
            "=== T2 Secure Boot & HardwareModel NVRAM (94B73556-2197-4702-82A8-3E1337DAFBFB) ===\n"
            "HardwareModel:         j140aap\n"
            "AppleSecureBootPolicy: 0 (%00)\n"
            "=== IODeviceTree:/efi/platform (Coprocessor & DataHub) ===\n"
            "apple-coprocessor-version: <00000200>\n"
            "=== Preboot Down-Level Cryptexes ===\n"
            "--- Down-Level Preboot: AAAA-BBBB ---\n"
            "-rw-r--r-- 1 root wheel 1234 app.dmg\n"
            "=== T2 Local Wi-Fi Firmware Staging ===\n"
            "(not staged: /usr/local/share/firmware/wifi missing)\n",
            encoding="utf-8",
        )
        (bad_dir / "system" / "t2_boot_signals.txt").write_text(
            "AppleImage4: BORD: enforcing[manifest -- chip]: 0x3e -- 0xc: 1\n"
            "libignition: 1: graft: down-level safari: graftdmg: 80\n"
            "bluetoothd: IOKitWaitQuiet(240s) timed out\n"
            "IOImageLoader: hash verification failed for C-4355__s-C1/hawaii.trx\n",
            encoding="utf-8",
        )
        (bad_dir / "installer" / "install_data_files" / "ia.log").write_text(
            "OSInstaller: NVRAM has been cleared / failed to save. Falling back to using boot-uuid\n",
            encoding="utf-8",
        )
        long_args = " ".join(["-v", "igfxonln=1", "-igfxvesa", "-no_compat_check"] + [f"pad{i}=1" for i in range(40)])
        cfg_bad = {
            "Booter": {"Patch": [{"Comment": "Redirect T2 ARV root-hash manifest to x86legacyap", "Enabled": True}]},
            "Kernel": {
                "Add": [
                    {"BundlePath": "Lilu.kext", "Enabled": True},
                    {"BundlePath": "T2TahoeFixup.kext", "Enabled": True, "MinKernel": "25.0.0"},
                    {"BundlePath": "WhateverGreen.kext", "Enabled": True},
                    {"BundlePath": "AMFIPass.kext", "Enabled": True},
                ],
                "Quirks": {"DisableIoMapper": True, "DisableIoMapperMapping": False},
            },
            "Misc": {"Security": {"SecureBootModel": "Default"}},
            "PlatformInfo": {"UpdateSMBIOS": False, "Generic": {"SystemProductName": "MacBookAir8,2"}},
            "NVRAM": {
                "Add": {
                    "7C436110-AB2A-4BBB-A880-FE41995C9F82": {"boot-args": long_args},
                    "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102": {"BridgePatcher-Model": "MacBookAir8,2"},
                }
            },
        }
        (bad_dir / "efi" / "disk0s1" / "config.plist").write_bytes(plistlib.dumps(cfg_bad))
        (bad_dir / "efi" / "disk0s1" / "inventory.txt").write_text("T2TahoeFixup.kext | 1.1.8\n", encoding="utf-8")

        res_bad = subprocess.run(
            [sys.executable, str(TRIAGE), str(bad_dir), "--json"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_bad.returncode, 0, msg=res_bad.stderr)
        rep_bad = json.loads(res_bad.stdout)
        codes_bad = {w["code"] for w in rep_bad["t2_arv"]["warnings"]}
        expected_codes = {
            "downlevel_safari_cryptex_panic",
            "t2tahoefixup_downlevel_cryptex_risk",
            "userspace_iokit_wait_stall",
            "mid_install_nvram_cleared",
            "t2_efi_boot_args_over_255",
            "t2_efi_nonzero_secure_boot_model",
            "t2_efi_iomapper_enabled",
            "t2_efi_amfipass_unneeded",
            "t2_efi_workaround_leftover",
            "t2_wifi_firmware_missing",
            "t2_wifi_hashstore_error",
        }
        self.assertTrue(expected_codes.issubset(codes_bad), f"Missing codes: {expected_codes - codes_bad} (got {codes_bad})")

        # 2. Clean modern dropped-T2 Tahoe EFI (T2TahoeFixup 1.1.9, no WEG/AMFIPass, short args,
        #    staged C-4355__s-C1) produces zero warnings; native-SMBIOS WEG without -igfxvesa warns.
        clean_dir = self.tmp / "t2_recent_clean"
        (clean_dir / "efi" / "disk0s1").mkdir(parents=True)
        (clean_dir / "system").mkdir(parents=True)
        (clean_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "collector_version": "1.3.0",
                    "environment": {"is_recovery": False},
                    "host": {
                        "real_model": "MacBookAir8,2",
                        "reported_model": "MacBookAir8,2",
                        "macos_version": "26.7.3",
                        "xnu_release": "25.6.0",
                    },
                }
            ),
            encoding="utf-8",
        )
        (clean_dir / "system" / "t2_arv_status.txt").write_text(
            "=== T2 Secure Boot & HardwareModel NVRAM (94B73556-2197-4702-82A8-3E1337DAFBFB) ===\n"
            "HardwareModel:         j140aap\n"
            "AppleSecureBootPolicy: 0 (%00)\n"
            "=== IODeviceTree:/efi/platform (Coprocessor & DataHub) ===\n"
            "apple-coprocessor-version: <00000200>\n"
            "=== Preboot Down-Level Cryptexes ===\n"
            "--- Down-Level Preboot: AAAA-BBBB ---\n"
            "-rw-r--r-- 1 root wheel 1234 app.dmg\n"
            "=== T2 Local Wi-Fi Firmware Staging ===\n"
            "C-4355__s-C1: 35 file(s)\n"
            "  120 0 0xffffff8000100000 org.t2tahoefixup.T2WLANHashstore (1.1.9)\n",
            encoding="utf-8",
        )
        cfg_clean = {
            "Booter": {"Patch": [{"Comment": "Redirect T2 ARV root-hash manifest to x86legacyap", "Enabled": True}]},
            "Kernel": {
                "Add": [
                    {"BundlePath": "Lilu.kext", "Enabled": True},
                    {"BundlePath": "T2TahoeFixup.kext", "Enabled": True, "MinKernel": "25.0.0"},
                    {"BundlePath": "T2WLANHashstore.kext", "Enabled": True, "MinKernel": "25.0.0"},
                ],
                "Quirks": {"DisableIoMapper": False, "DisableIoMapperMapping": False},
            },
            "Misc": {"Security": {"SecureBootModel": "Disabled"}},
            "PlatformInfo": {"UpdateSMBIOS": False, "Generic": {"SystemProductName": "MacBookAir8,2"}},
            "NVRAM": {
                "Add": {
                    "7C436110-AB2A-4BBB-A880-FE41995C9F82": {"boot-args": "keepsyms=1 debug=0x104 -v -no_compat_check"},
                    "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102": {"BridgePatcher-Model": "MacBookAir8,2"},
                }
            },
        }
        (clean_dir / "efi" / "disk0s1" / "config.plist").write_bytes(plistlib.dumps(cfg_clean))
        (clean_dir / "efi" / "disk0s1" / "inventory.txt").write_text("T2TahoeFixup.kext | 1.1.9\n", encoding="utf-8")

        res_clean = subprocess.run(
            [sys.executable, str(TRIAGE), str(clean_dir), "--json"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_clean.returncode, 0, msg=res_clean.stderr)
        rep_clean = json.loads(res_clean.stdout)
        self.assertEqual(rep_clean["t2_arv"]["warnings"], [])
        self.assertEqual(rep_clean["t2_arv"]["wifi_firmware_chips"], {"C-4355__s-C1": 35})

        # Enabling WhateverGreen without -igfxvesa on native SMBIOS triggers t2_efi_whatevergreen_native_smbios
        cfg_clean["Kernel"]["Add"].append({"BundlePath": "WhateverGreen.kext", "Enabled": True})
        (clean_dir / "efi" / "disk0s1" / "config.plist").write_bytes(plistlib.dumps(cfg_clean))
        res_weg = subprocess.run(
            [sys.executable, str(TRIAGE), str(clean_dir), "--json"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res_weg.returncode, 0, msg=res_weg.stderr)
        codes_weg = {w["code"] for w in json.loads(res_weg.stdout)["t2_arv"]["warnings"]}
        self.assertIn("t2_efi_whatevergreen_native_smbios", codes_weg)

    def test_collector_plist_spaces_pci_ssid_and_username_redaction(self) -> None:
        src_lines = COLLECTOR.read_text(encoding="utf-8").splitlines()
        self.assertEqual(src_lines[-1].strip(), 'main "$@"')
        lib_script = self.tmp / "collector_lib_redact.zsh"
        lib_script.write_text("\n".join(src_lines[:-1]) + "\n", encoding="utf-8")

        plist_path = self.tmp / "OpenCore-Legacy-Patcher.plist"
        plist_path.write_bytes(
            plistlib.dumps(
                {
                    "OpenCore Legacy Patcher": "v3.0.0",
                    "Time Patched": "December 08, 2026 @ 21:37:09",
                }
            )
        )
        run_plist = subprocess.run(
            [
                "/bin/zsh",
                "-c",
                f'source "{lib_script}" && '
                f'v="$(plist_read_key "{plist_path}" "OpenCore Legacy Patcher")" && '
                f't="$(plist_read_key "{plist_path}" "Time Patched")" && '
                f'print -r -- "$v|$t"',
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(run_plist.returncode, 0, msg=run_plist.stderr)
        self.assertEqual(run_plist.stdout.strip(), "v3.0.0|December 08, 2026 @ 21:37:09")

        sample = "\n".join(
            [
                " PCIe Device: [6:0:0], DID=0x679e, RID=0x0, SSID=0x125",
                "WiFi join SSID=MyHomeNetwork, BSSID=aa:bb:cc:dd:ee:ff",
                "cfprefsd: rejecting read of { com.apple.triald, aliceuser, kCFPreferencesAnyHost, /Users/aliceuser/Library/Preferences/com.apple.triald.plist, managed: 0 }",
                "-rw-r--r--@   1 aliceuser  staff  1060 Nov 14 22:09 com.example.agent.plist",
                "-rw-r--r--    1 root       wheel  512 Nov 14 22:09 com.apple.system.plist",
            ]
        ) + "\n"
        run_red = subprocess.run(
            [
                "/bin/zsh",
                "-c",
                f'source "{lib_script}" && REAL_USER="aliceuser" LOCAL_HOST="TestMac" REDACT_IDENTIFIERS=0 sanitize_text',
            ],
            input=sample,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(run_red.returncode, 0, msg=run_red.stderr)
        out_lines = run_red.stdout.splitlines()
        self.assertIn("SSID=0x125", out_lines[0])
        self.assertNotIn("[REDACTED_WIFI]", out_lines[0])
        self.assertNotIn("MyHomeNetwork", out_lines[1])
        self.assertIn("[REDACTED_WIFI]", out_lines[1])
        self.assertNotIn("aliceuser", out_lines[2])
        self.assertIn(", [REDACTED], kCFPreferencesAnyHost,", out_lines[2])
        self.assertNotIn("aliceuser", out_lines[3])
        self.assertIn("[REDACTED]", out_lines[3])
        self.assertIn("root", out_lines[4])


if __name__ == "__main__":
    unittest.main()
