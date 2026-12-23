# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import json
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
COLLECTOR = REPO_ROOT / "collector" / "Collect-PatchCraft-Diagnostics.command"
TRIAGE = REPO_ROOT / "tools" / "triage_bundle.py"


def _extract_function_body(script_text: str, func_name: str) -> str:
    pattern = re.compile(rf"^{re.escape(func_name)}\(\)\s*\{{(.*?)^\}}", re.MULTILINE | re.DOTALL)
    match = pattern.search(script_text)
    if not match:
        raise AssertionError(f"Function {func_name}() not found in {COLLECTOR}")
    return match.group(1)


def _extract_awk_program(func_body: str) -> str:
    match = re.search(
        r"/usr/bin/awk(?:\s+(?:-F'[^']*'|-v\s+\S+))*\s+'(.*?)'",
        func_body,
        re.DOTALL,
    )
    if not match:
        raise AssertionError("No single-quoted awk program found in function body")
    return match.group(1)


class TestEfiBootPathDiscovery(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.collector_text = COLLECTOR.read_text(encoding="utf-8")
        cls.uuid_awk = _extract_awk_program(
            _extract_function_body(cls.collector_text, "extract_boot_path_gpt_uuid")
        )
        cls.ioreg_awk = _extract_awk_program(
            _extract_function_body(cls.collector_text, "parse_ioreg_iomedia_uuid_to_bsd")
        )
        cls.dev_id_awk = _extract_awk_program(
            _extract_function_body(cls.collector_text, "resolve_boot_path_device")
        )
        cls.safe_fs_awk = _extract_awk_program(
            _extract_function_body(cls.collector_text, "is_safe_boot_path_disk_info")
        )

    def _run_awk(self, program: str, stdin_text: str, *extra_args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            ["/usr/bin/awk", *extra_args, program],
            input=stdin_text,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_extract_boot_path_gpt_uuid_real_issue_1153_path(self) -> None:
        raw = (
            r"PciRoot(0x0)/Pci(0x1B,0x0)/Pci(0x0,0x0)/"
            r"SasEx(0x0100000000000000,0x000000007074616C,0x0,NoTopology,0,0,0)/"
            r"HD(4,GPT,142F7946-FC08-48B2-9474-D8D3EDC48752,0xE8F6600,0x11D00)/"
            r"EFI\OC\OpenCore.efi"
        )
        res = self._run_awk(self.uuid_awk, raw + "\n")
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        self.assertEqual(res.stdout.strip(), "142F7946-FC08-48B2-9474-D8D3EDC48752")

    def test_extract_boot_path_gpt_uuid_case_insensitive_and_closing_paren(self) -> None:
        raw = r"PciRoot(0x0)/hd(1,gpt,a1b2c3d4-e5f6-1234-abcd-0123456789ef)/EFI\OC\OpenCore.efi"
        res = self._run_awk(self.uuid_awk, raw + "\n")
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        self.assertEqual(res.stdout.strip(), "A1B2C3D4-E5F6-1234-ABCD-0123456789EF")

    def test_extract_boot_path_gpt_uuid_rejects_mbr_and_malformed(self) -> None:
        for raw in (
            r"PciRoot(0x0)/HD(1,MBR,0x12345678,0x800,0x10000)/EFI\OC\OpenCore.efi",
            r"PciRoot(0x0)/HD(4,GPT,NOT-A-VALID-UUID,0x1,0x2)/EFI\OC\OpenCore.efi",
            r"PciRoot(0x0)/HD(4,GPT,142F7946-FC08-48B2-9474-D8D3EDC4875,0x1,0x2)",
            "",
        ):
            res = self._run_awk(self.uuid_awk, raw + "\n")
            self.assertEqual(res.returncode, 0, msg=res.stderr)
            self.assertEqual(res.stdout.strip(), "", msg=f"unexpectedly matched: {raw}")

    def test_parse_ioreg_iomedia_uuid_to_bsd_matches_slice_and_ignores_whole_disk(self) -> None:
        ioreg_fixture = """\
+-o APPLE SSD AP0512M Media  <class IOMedia, id 0x10000037c>
  | {
  |   "BSD Name" = "disk0"
  |   "UUID" = "142F7946-FC08-48B2-9474-D8D3EDC48752"
  | }
  |
  +-o IOGUIDPartitionScheme  <class IOGUIDPartitionScheme, id 0x100000380>
    | +-o EFI System Partition@1  <class IOMedia, id 0x100000385>
    |   | {
    |   |   "BSD Name" = "disk0s1"
    |   |   "UUID" = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
    |   | }
    |   +-o IOMediaBSDClient  <class IOMediaBSDClient, id 0x100000386>
    | +-o OPENCORE@4  <class IOMedia, id 0x100000399>
    |   | {
    |   |   "Content" = "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"
    |   |   "BSD Name" = "disk0s4"
    |   |   "UUID" = "142f7946-fc08-48b2-9474-d8d3edc48752"
    |   | }
    |   +-o IOMediaBSDClient  <class IOMediaBSDClient, id 0x10000039a>
"""
        res = self._run_awk(
            self.ioreg_awk,
            ioreg_fixture,
            "-v",
            "raw_target=142F7946-FC08-48B2-9474-D8D3EDC48752",
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        self.assertEqual(res.stdout.strip(), "disk0s4")

        # Also verifies END block flushes the last node when there is no trailing +-o line
        last_node_fixture = """\
  +-o OPENCORE@4  <class IOMedia, id 0x100000399>
    {
      "BSD Name" = "disk2s3"
      "UUID" = "11111111-2222-3333-4444-555555555555"
    }
"""
        res_last = self._run_awk(
            self.ioreg_awk,
            last_node_fixture,
            "-v",
            "raw_target=11111111-2222-3333-4444-555555555555",
        )
        self.assertEqual(res_last.returncode, 0, msg=res_last.stderr)
        self.assertEqual(res_last.stdout.strip(), "disk2s3")

        # Non-matching UUID yields empty output
        res_miss = self._run_awk(
            self.ioreg_awk,
            ioreg_fixture,
            "-v",
            "raw_target=99999999-9999-9999-9999-999999999999",
        )
        self.assertEqual(res_miss.returncode, 0, msg=res_miss.stderr)
        self.assertEqual(res_miss.stdout.strip(), "")

    def test_is_safe_boot_path_disk_info_allows_bootable_filesystems(self) -> None:
        safe_cases = {
            "fat32_microsoft_basic_data": (
                "   Device Identifier:         disk0s4\n"
                "   Volume Name:               OPENCORE\n"
                "   Mounted:                   No\n"
                "   Partition Type:            Microsoft Basic Data\n"
                "   File System Personality:   MS-DOS FAT32\n"
                "   Type (Bundle):             msdos\n"
            ),
            "efi_system_partition": (
                "   Device Identifier:         disk0s1\n"
                "   Partition Type:            EFI\n"
                "   File System Personality:   MS-DOS FAT32\n"
                "   Type (Bundle):             msdos\n"
            ),
            "exfat_partition": (
                "   Device Identifier:         disk2s2\n"
                "   Partition Type:            Microsoft Basic Data\n"
                "   File System Personality:   ExFAT\n"
                "   Type (Bundle):             exfat\n"
            ),
            "hfs_plus_partition": (
                "   Device Identifier:         disk0s5\n"
                "   Partition Type:            Apple_HFS\n"
                "   File System Personality:   Journaled HFS+\n"
                "   Type (Bundle):             hfs\n"
            ),
        }
        for name, info in safe_cases.items():
            res = self._run_awk(self.safe_fs_awk, info, "-F", ": *")
            self.assertEqual(res.returncode, 0, msg=f"expected safe for {name}: {res.stderr}")

    def test_is_safe_boot_path_disk_info_rejects_unsafe_or_unknown_partitions(self) -> None:
        unsafe_cases = {
            "apfs_container": (
                "   Device Identifier:         disk0s2\n"
                "   Partition Type:            Apple_APFS\n"
                "   File System Personality:   APFS\n"
                "   Type (Bundle):             apfs\n"
            ),
            "bootcamp_ntfs": (
                "   Device Identifier:         disk0s3\n"
                "   Volume Name:               BOOTCAMP\n"
                "   Partition Type:            Microsoft Basic Data\n"
                "   File System Personality:   NTFS\n"
                "   Type (Bundle):             ntfs\n"
            ),
            "tuxera_ntfs": (
                "   Device Identifier:         disk0s3\n"
                "   Partition Type:            Microsoft Basic Data\n"
                "   Type (Bundle):             tuxera_ntfs\n"
            ),
            "microsoft_reserved": (
                "   Device Identifier:         disk0s3\n"
                "   Partition Type:            Microsoft Reserved\n"
            ),
            "windows_recovery": (
                "   Device Identifier:         disk0s5\n"
                "   Partition Type:            Windows Recovery\n"
            ),
            "unprobed_microsoft_basic_data": (
                "   Device Identifier:         disk0s4\n"
                "   Partition Type:            Microsoft Basic Data\n"
            ),
            "spoofed_volume_name": (
                "   Device Identifier:         disk0s3\n"
                "   Volume Name:               Partition Type: EFI\n"
                "   Partition Type:            Microsoft Basic Data\n"
            ),
            "empty": "",
        }
        for name, info in unsafe_cases.items():
            res = self._run_awk(self.safe_fs_awk, info, "-F", ": *")
            self.assertEqual(res.stderr, "", msg=f"awk stderr for {name}: {res.stderr}")
            self.assertEqual(res.returncode, 1, msg=f"expected rc=1 rejection for {name}")

    def test_resolve_boot_path_device_extracts_device_identifier(self) -> None:
        info = (
            "   Device Identifier:         disk0s4   \n"
            "   Device Node:               /dev/disk0s4\n"
            "   Partition Type:            Microsoft Basic Data\n"
        )
        res = self._run_awk(self.dev_id_awk, info, "-F", ": *")
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        self.assertEqual(res.stdout.strip(), "disk0s4")

    def test_collector_wiring_registers_temp_mounts_and_deduplicates_boot_tag(self) -> None:
        priv_body = _extract_function_body(self.collector_text, "run_privileged_helper")
        collect_efi_body = _extract_function_body(self.collector_text, "collect_efi")

        self.assertIn('nvram_get_clean "${PATCHER_NVRAM_GUID}:boot-path"', priv_body)
        self.assertIn("seen_efi_devs[$boot_dev]=1", priv_body)
        self.assertIn('tmp_mp="$_PRIV_MNT_ROOT/boot_${boot_dev}"', priv_body)
        self.assertIn('_PRIV_TEMP_MOUNTS+=("$tmp_mp")', priv_body)
        self.assertIn('capture_efi_tree_from "$tmp_mp" "boot_${boot_dev}"', priv_body)
        self.assertIn('dev_name="${dev_name#boot_}"', collect_efi_body)

    def test_triage_bundle_summarizes_boot_tagged_non_esp_efi(self) -> None:
        tmp = Path(tempfile.mkdtemp(prefix="pcd-bootpath-triage-"))
        try:
            bundle = tmp / "patchcraft-diag-MacBookPro15,1-20261221-120000"
            boot_dir = bundle / "efi" / "boot_disk0s4"
            boot_dir.mkdir(parents=True)
            (bundle / "manifest.json").write_text(
                json.dumps(
                    {
                        "host": {"real_model": "MacBookPro15,1", "macos_version": "26.4", "macos_build": "25E246"},
                        "redaction": {"enabled": True, "identifiers_redacted": True},
                    }
                ),
                encoding="utf-8",
            )
            (boot_dir / "disk_info.txt").write_text(
                "Device Identifier: disk0s4\n"
                "Parent Whole Disk: disk0\n"
                "Device Location: Internal\n"
                "Protocol: Apple Fabric\n"
                "Media Name: APPLE SSD AP0512M\n"
                "Volume Name: OPENCORE\n",
                encoding="utf-8",
            )
            (boot_dir / "inventory.txt").write_text(
                "Source: /tmp/patchcraft-diag-efi.XXXXXX/boot_disk0s4\n"
                "Disk: disk0s4 | Internal | Apple Fabric | APPLE SSD AP0512M\n\n"
                "=== Kexts & Versions ===\n"
                "  Lilu.kext | 1.7.1 | as.vit9696.Lilu\n"
                "  T2TahoeFixup.kext | 1.2.1 | com.bridgepatcher.T2TahoeFixup\n",
                encoding="utf-8",
            )
            cfg = {
                "PlatformInfo": {"Generic": {"SystemProductName": "MacBookPro15,1"}},
                "Misc": {"Security": {"SecureBootModel": "Disabled", "Vault": "Optional"}},
                "NVRAM": {
                    "Add": {
                        "7C436110-AB2A-4BBB-A880-FE41995C9F82": {
                            "boot-args": "-v",
                            "csr-active-config": b"\x03\x08\x00\x00",
                        },
                        "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102": {
                            "BridgePatcher-Model": "MacBookPro15,1",
                        },
                    }
                },
                "Kernel": {
                    "Add": [
                        {"BundlePath": "Lilu.kext", "Enabled": True},
                        {"BundlePath": "T2TahoeFixup.kext", "Enabled": True, "MinKernel": "25.0.0"},
                    ],
                    "Block": [],
                },
            }
            with (boot_dir / "config.plist").open("wb") as fh:
                plistlib.dump(cfg, fh)

            run = subprocess.run(
                [sys.executable, str(TRIAGE), str(bundle), "--json"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(run.returncode, 0, msg=run.stderr)
            report = json.loads(run.stdout)
            efis = report["efis"]
            self.assertEqual(len(efis), 1)
            self.assertEqual(efis[0]["tag"], "boot_disk0s4")
            self.assertTrue(efis[0]["has_config"])
            self.assertEqual(efis[0]["patcher_model"], "MacBookPro15,1")
            self.assertEqual(efis[0]["disk_info"].get("device_identifier"), "disk0s4")
            self.assertEqual(efis[0]["disk_info"].get("volume_name"), "OPENCORE")
            self.assertEqual(efis[0]["kext_versions"].get("T2TahoeFixup.kext"), "1.2.1")
        finally:
            shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
