import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
COLLECTOR = REPO_ROOT / "collector" / "Collect-PatchCraft-Diagnostics.command"
TRIAGE = REPO_ROOT / "tools" / "triage_bundle.py"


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


if __name__ == "__main__":
    unittest.main()
