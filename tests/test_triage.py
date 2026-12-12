import hashlib
import http.server
import json
import os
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


if __name__ == "__main__":
    unittest.main()
