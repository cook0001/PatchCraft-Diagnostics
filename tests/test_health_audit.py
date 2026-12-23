# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Tests for local Health Audit BSD-awk normalization, privacy auditing, .pcenc round-trip, and fleet aggregation."""

from __future__ import annotations

import hashlib
import hmac
import json
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
COLLECTOR_PATH = REPO_ROOT / "collector" / "Collect-PatchCraft-Diagnostics.command"
sys.path.insert(0, str(REPO_ROOT / "tools"))
import triage_bundle  # noqa: E402


def _extract_awk_program(func_name: str) -> str:
    """Extract the single-quoted awk script inside a shell function in the collector."""
    text = COLLECTOR_PATH.read_text(encoding="utf-8")
    m = re.search(rf"{re.escape(func_name)}\(\)\s*\{{.*?/usr/bin/awk\s+'(.*?)'\n\}}", text, re.DOTALL)
    if not m:
        raise AssertionError(f"Could not extract awk script from {func_name}")
    # Unescape zsh single-quote escape pattern '"'"' back to literal '
    return m.group(1).replace("'\"'\"'", "'")


def _build_pcenc_v1(pub_pem: Path, key_id: str, content_type: str, plaintext: bytes) -> bytes:
    enc_key = hashlib.sha256(b"test-enc-key").digest()
    mac_key = hashlib.sha256(b"test-mac-key").digest()
    iv = hashlib.md5(b"test-iv").digest()

    wrapped = subprocess.run(
        [
            "openssl",
            "pkeyutl",
            "-encrypt",
            "-pubin",
            "-inkey",
            str(pub_pem),
            "-pkeyopt",
            "rsa_padding_mode:oaep",
            "-pkeyopt",
            "rsa_oaep_md:sha256",
            "-pkeyopt",
            "rsa_mgf1_md:sha256",
        ],
        input=enc_key + mac_key,
        capture_output=True,
        check=True,
    ).stdout
    ct_bytes = subprocess.run(
        ["openssl", "enc", "-aes-256-cbc", "-K", enc_key.hex(), "-iv", iv.hex()],
        input=plaintext,
        capture_output=True,
        check=True,
    ).stdout

    kid_b = key_id.encode("ascii")
    ct_hdr = content_type.encode("ascii")
    header = (
        b"PCENC01\x00"
        + struct.pack(">HHH", 1, 1, len(kid_b))
        + kid_b
        + struct.pack(">H", len(ct_hdr))
        + ct_hdr
        + struct.pack(">H", len(wrapped))
        + wrapped
        + iv
    )
    tag = hmac.new(mac_key, header + ct_bytes, hashlib.sha256).digest()
    return header + ct_bytes + tag


class HealthAuditTests(unittest.TestCase):
    def test_syslog_awk_normalizes_kepler_flood_sandbox_and_scrubs_pii(self) -> None:
        awk_bin = shutil.which("awk")
        if not awk_bin:
            self.skipTest("requires awk")

        prog = _extract_awk_program("health_audit_analyze_syslog")
        sample_syslog = "\n".join(
            [
                "2026-12-21 10:00:01.100000-0600 0x1a2b Fault 0x0 0 0 kernel: (IOAcceleratorFamily2) IOReturn IOAccelDisplayPipe::display_change_handler(void *, IOFramebuffer *, IOIndex, void *) event = <9> at <10001>",
                "2026-12-21 10:00:01.200000-0600 0x1a2b Fault 0x0 0 0 kernel: (IOAcceleratorFamily2) IOReturn IOAccelDisplayPipe::display_change_handler(void *, IOFramebuffer *, IOIndex, void *) event = <10> at <10099>",
                "2026-12-21 10:00:02.000000-0600 0x1a2c Error 0x0 412 0 nsattributedstringagent: [com.apple.sandbox:default] Sandbox: nsattributedstringagent(412) deny(1) mach-lookup com.apple.windowserver",
                "2026-12-21 10:00:03.000000-0600 0x1a2d Error 0x0 500 0 customd: [com.example:net] failed open /Users/alice/Documents/tax.pdf for alice@example.com from 192.168.1.42 mac aa:bb:cc:dd:ee:ff uuid 12345678-1234-1234-1234-1234567890ab \"SecretSSID\"",
                "2026-12-21 10:00:04.000000-0600 0x1a2e Default 0x0 100 0 launchd: should be ignored because level is Default",
                "2026-12-21 10:00:05.000000-0600 0x1a2f Error 0x0 510 0 sandboxd: Sandbox: previewd(510) deny(1) file-read-data /Users/alice/Private/notes.txt",
            ]
        ) + "\n"

        res = subprocess.run([awk_bin, prog], input=sample_syslog, text=True, capture_output=True, check=True)
        lines = res.stdout.splitlines()

        meta = next(ln for ln in lines if ln.startswith("META\t")).split("\t")
        self.assertEqual(meta[1:], ["2", "3", "1", "3", "2"])

        sigs = [ln.split("\t") for ln in lines if ln.startswith("SIG\t")]
        kepler_sig = next(s for s in sigs if s[4] == "IOAcceleratorFamily2")
        self.assertEqual(kepler_sig[1], "2")  # events 9 and 10 normalized into one template!
        self.assertEqual(kepler_sig[5], "-")  # empty subsystem uses non-empty sentinel so IFS=\t never collapses
        self.assertIn("event = <<NUM>> at <<NUM>>", kepler_sig[6])
        for s in sigs:
            self.assertEqual(len(s), 7)
            self.assertTrue(all(part != "" for part in s))

        # Verify PII scrubbing in customd template
        custom_sig = next(s for s in sigs if s[3] == "customd")
        tmpl = custom_sig[6]
        for forbidden in ("alice", "tax.pdf", "example.com", "192.168.1.42", "aa:bb:cc", "12345678-", "SecretSSID"):
            self.assertNotIn(forbidden, tmpl)
        self.assertIn("<PATH>", tmpl)
        self.assertIn("<EMAIL>", tmpl)
        self.assertIn("<IP>", tmpl)
        self.assertIn("<MAC>", tmpl)
        self.assertIn("<UUID>", tmpl)
        self.assertIn("<STR>", tmpl)

        sbx = [ln.split("\t") for ln in lines if ln.startswith("SBX\t")]
        sbx_map = {(s[2], s[3]): s[4] for s in sbx}
        self.assertEqual(sbx_map[("nsattributedstringagent", "mach-lookup")], "com.apple.windowserver")
        self.assertEqual(sbx_map[("previewd", "file-read-data")], "/Users/<USER>")

    def test_crash_and_gpu_awk_extractors(self) -> None:
        awk_bin = shutil.which("awk")
        if not awk_bin:
            self.skipTest("requires awk")

        crash_prog = _extract_awk_program("health_audit_parse_crash_header")
        ips_sample = (
            '{"app_name":"nsattributedstringagent","bug_type":"309"}\n'
            '{"procName":"nsattributedstringagent","exception":{"type":"EXC_BAD_ACCESS","signal":"SIGSEGV"},"imageName":"GeForceGLDriver"}\n'
        )
        res = subprocess.run(
            [awk_bin, crash_prog],
            input=ips_sample,
            env={"PCD_CRASH_KIND": "crash", "LC_ALL": "C"},
            text=True,
            capture_output=True,
            check=True,
        )
        self.assertEqual(res.stdout.strip(), "crash\tnsattributedstringagent\tEXC_BAD_ACCESS (SIGSEGV)\tGeForceGLDriver")

        gpu_prog = _extract_awk_program("health_audit_collect_gpus")
        ioreg_sample = (
            '  +-o IGPU@2  <class IOPCIDevice>\n'
            '    "vendor-id" = <86800000>\n'
            '    "device-id" = <260d0000>\n'
            '    "class-code" = <00000300>\n'
            '    "model" = <"Intel Iris Pro">\n'
            '  +-o GFX0@0  <class IOPCIDevice>\n'
            '    "vendor-id" = <de100000>\n'
            '    "device-id" = <e90f0000>\n'
            '    "class-code" = <00000300>\n'
            '    "model" = <"NVIDIA GeForce GT 750M">\n'
            '  +-o XHC1@14  <class IOPCIDevice>\n'
            '    "vendor-id" = <86800000>\n'
            '    "device-id" = <318c0000>\n'
            '    "class-code" = <30030c00>\n'
        )
        gres = subprocess.run([awk_bin, gpu_prog], input=ioreg_sample, text=True, capture_output=True, check=True)
        self.assertEqual(
            gres.stdout.splitlines(),
            [
                "0x8086\t0x0d26\tIntel Iris Pro",
                "0x10de\t0x0fe9\tNVIDIA GeForce GT 750M",
            ],
        )

    def test_privacy_audit_pcenc_roundtrip_and_fleet_aggregation(self) -> None:
        report1 = {
            "schema": triage_bundle.HEALTH_AUDIT_SCHEMA,
            "generated_at": "2026-12-21T10:00:00Z",
            "collector_version": "1.3.2",
            "window": "24h",
            "window_hours": 24,
            "host": {
                "smbios_model": "MacBookPro11,3",
                "board_id": "Mac-2BD1B31983FE1663",
                "arch": "x86_64",
                "cpu_brand": "Intel Core i7",
                "macos_version": "15.8.4",
                "macos_build": "24H326",
                "darwin_release": "24.6.0",
                "gpus": [{"vendor_id": "0x10de", "device_id": "0x0fe9", "name": "NVIDIA GeForce GT 750M"}],
            },
            "patcher": {
                "name": "BridgePatcher",
                "version": "2.6.0",
                "opencore_version": "REL-104",
                "root_patched": True,
                "root_patcher_version": "2.6.0",
                "loaded_patcher_kexts": [{"bundle_id": "as.vit9696.Lilu", "version": "1.7.2"}],
            },
            "summary": {
                "total_faults": 14400,
                "total_errors": 20,
                "unique_fault_signatures": 1,
                "unique_error_signatures": 1,
                "crash_reports_7d": 2,
                "kernel_panics_7d": 0,
                "sandbox_denials": 4,
            },
            "top_log_signatures": [
                {
                    "level": "Fault",
                    "process": "kernel",
                    "sender": "IOAcceleratorFamily2",
                    "subsystem": "",
                    "template": "IOAccelDisplayPipe::display_change_handler event = <<NUM>> at <<NUM>>",
                    "template_sha256": "a" * 64,
                    "count": 14400,
                    "rate_per_hour": 600.0,
                }
            ],
            "crashes": [
                {
                    "kind": "crash",
                    "process": "nsattributedstringagent",
                    "exception": "EXC_BAD_ACCESS (SIGSEGV)",
                    "faulting_module": "GeForceGLDriver",
                    "count": 2,
                }
            ],
            "sandbox_denials": [
                {
                    "process": "nsattributedstringagent",
                    "operation": "mach-lookup",
                    "target_class": "com.apple.windowserver",
                    "count": 4,
                }
            ],
        }
        report2 = json.loads(json.dumps(report1))
        report2["host"]["smbios_model"] = "iMac14,2"
        report2["top_log_signatures"][0]["count"] = 7200
        report2["top_log_signatures"][0]["rate_per_hour"] = 300.0

        self.assertEqual(triage_bundle.audit_health_audit_privacy(report1), [])

        leaky = json.loads(json.dumps(report1))
        leaky["top_log_signatures"][0]["template"] = "open /Users/alice/foo alice@example.com 10.0.0.1"
        leaky["unexpected_extra"] = "bad"
        findings = triage_bundle.audit_health_audit_privacy(leaky)
        rules = {f["rule"] for f in findings}
        self.assertEqual(rules, {"unexpected_key", "user_path", "email", "ipv4"})

        # Round-trip encrypt report2 as .pcenc v1 and aggregate directory with report1.json + report2.json.pcenc
        with tempfile.TemporaryDirectory(prefix="pcd-health-test-") as td:
            tmp = Path(td)
            priv = tmp / "pc-log-2026-01.pem"
            pub = tmp / "pc-log-2026-01.pub.pem"
            subprocess.run(
                ["openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048", "-out", str(priv)],
                capture_output=True,
                check=True,
            )
            priv.chmod(0o600)
            subprocess.run(["openssl", "pkey", "-in", str(priv), "-pubout", "-out", str(pub)], capture_output=True, check=True)

            audits_dir = tmp / "audits"
            audits_dir.mkdir()
            (audits_dir / "r1.json").write_text(json.dumps(report1), encoding="utf-8")
            pcenc_bytes = _build_pcenc_v1(
                pub,
                "pc-log-2026-01",
                triage_bundle.HEALTH_AUDIT_CONTENT_TYPE,
                json.dumps(report2).encode("utf-8"),
            )
            (audits_dir / "r2.json.pcenc").write_bytes(pcenc_bytes)

            paths = triage_bundle.collect_health_audit_paths([audits_dir])
            self.assertEqual(len(paths), 2)
            loaded = [triage_bundle.load_health_audit_file(p, key_dir=tmp) for p in paths]
            agg = triage_bundle.aggregate_health_audits(loaded)
            self.assertEqual(agg["report_count"], 2)
            self.assertEqual(agg["privacy_findings_total"], 0)
            self.assertEqual(agg["top_log_signatures"][0]["host_count"], 2)
            self.assertEqual(agg["top_log_signatures"][0]["total_count"], 21600)
            self.assertEqual(agg["top_log_signatures"][0]["max_rate_per_hour"], 600.0)
            self.assertEqual(agg["top_log_signatures"][0]["median_rate_per_hour"], 450.0)
            self.assertEqual(agg["top_log_signatures"][0]["models"], ["MacBookPro11,3", "iMac14,2"])

            text_out = triage_bundle.render_health_aggregate_text(agg)
            self.assertIn("IOAcceleratorFamily2", text_out)
            self.assertIn("GeForceGLDriver", text_out)

            # Verify CLI --aggregate-health --json --check-redaction succeeds
            rc = triage_bundle.main(["--aggregate-health", "--json", "--check-redaction", "--key-dir", str(tmp), str(audits_dir)])
            self.assertEqual(rc, 0)


if __name__ == "__main__":
    unittest.main()
