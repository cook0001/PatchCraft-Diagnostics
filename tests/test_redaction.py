# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import json
import os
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
AWK_BIN = shutil.which("awk") or "/usr/bin/awk"


def _extract_awk_program(func_name: str) -> str:
    text = COLLECTOR.read_text(encoding="utf-8")
    m = re.search(rf"^{func_name}\(\)\s*\{{\n(.*?)\n\}}$", text, re.MULTILINE | re.DOTALL)
    if not m:
        raise AssertionError(f"Function {func_name} not found in {COLLECTOR}")
    body = m.group(1)
    awk_m = re.search(r"/usr/bin/awk\s+'(.*)'\s*$", body, re.DOTALL)
    if not awk_m:
        raise AssertionError(f"Awk block not found inside {func_name}")
    return awk_m.group(1)


def _run_awk(program: str, payload: str, env_vars: dict[str, str]) -> str:
    env = os.environ.copy()
    env["LC_ALL"] = "C"
    env.update(env_vars)
    res = subprocess.run(
        [AWK_BIN, program],
        input=payload,
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0:
        raise AssertionError(f"awk exited {res.returncode}: {res.stderr}")
    return res.stdout


class CollectorRedactionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.sanitize_text_awk = _extract_awk_program("sanitize_text")
        cls.sanitize_plist_awk = _extract_awk_program("sanitize_plist_xml")

    def test_sanitize_text_scrubs_hostnames_usernames_escaped_paths_and_uuids(self) -> None:
        hw_uuid = "7441C477-BF1E-4F5A-9229-27C275AECB68"
        hw_serial = "C02ZZ123ABCD"
        sample = "\n".join(
            [
                "Darwin Alice-MBP.fritz.box 24.6.0 Darwin Kernel Version 24.6.0 x86_64",
                "2026-11-25 21:30:47+01 Alice-MBP softwareupdated[295]: checking updates",
                "Dec 19 00:02:29 alice-mbp newsyslog[23008]: logfile turned over",
                "Bonjour host Alices-MacBook-Pro.local and ALICES-MACBOOK-PRO synced",
                "Sharing label: Alice's MacBook Pro and Alice\u2019s MacBook Pro are online",
                "Alternate scutil HostName work-mbp.lan vs DHCP Alice-MBP.fritz.box",
                'MetaData: {"container":"\\134/Users\\134/aliceuser\\134/Library\\134/Containers\\134/app","shared":"\\134/Users\\134/Shared\\134/x"}',
                '{"home":"\\/Users\\/aliceuser\\/Desktop","pub":"\\/Users\\/Shared\\/pub"}',
                "Path /Users/aliceuser/Documents and /Users/Shared/BridgePatcher.plist",
                "2026-12-19 22:12:40 Df audiomxd[5112] TargetUserSession aliceuser 501",
                "2026-12-19 22:18:16 Df bluetoothd[162] CBUserController TargetUserSession 501 for aliceuser",
                "2026-12-19 22:18:02 Df bluetoothd[162] ConsoleUser changed: 'aliceuser' (501) -> 'NULL' (0)",
                "2026-12-19 22:18:03 Df bluetoothd[162] TargetUserSession 0 for root",
                "Display owner: Alice Example signed in; bare token aliceuser logged",
                f"previous-system-uuid\t{hw_uuid}",
                f"kern.uuid: {hw_uuid}",
                f"Crashpad device={hw_uuid.lower()} serial={hw_serial}",
                " PCIe Device: [6:0:0], DID=0x679e, RID=0x0, SSID=0x125",
                "WiFi join SSID=MyHomeNetwork, BSSID=aa:bb:cc:dd:ee:ff",
                "cfprefsd: rejecting read of { com.apple.triald, aliceuser, kCFPreferencesAnyHost, /Users/aliceuser/Library/Preferences/com.apple.triald.plist, managed: 0 }",
                "-rw-r--r--@   1 aliceuser  staff  1060 Nov 14 22:09 com.example.agent.plist",
                "-rw-r--r--    1 root       wheel  512 Nov 14 22:09 com.apple.system.plist",
            ]
        ) + "\n"

        env = {
            "PCD_RUSER": "aliceuser",
            "PCD_RNAME": "Alice Example",
            "PCD_LHOST": "Alices-MacBook-Pro",
            "PCD_HNAME": "work-mbp.lan",
            "PCD_FQDN": "Alice-MBP.fritz.box",
            "PCD_SHOST": "Alice-MBP",
            "PCD_CNAME": "Alice\u2019s MacBook Pro",
            "PCD_HW_UUID": hw_uuid,
            "PCD_HW_SERIAL": hw_serial,
            "PCD_REDACT_IDS": "1",
        }
        out = _run_awk(self.sanitize_text_awk, sample, env)
        lines = out.splitlines()

        for forbidden in (
            "Alice-MBP",
            "fritz.box",
            "work-mbp.lan",
            "work-mbp",
            "Alices-MacBook-Pro",
            "alices-macbook-pro",
            "Alice's MacBook Pro",
            "Alice\u2019s MacBook Pro",
            "aliceuser",
            "Alice Example",
            hw_uuid,
            hw_uuid.lower(),
            hw_serial,
            "MyHomeNetwork",
        ):
            self.assertNotIn(forbidden, out, msg=f"Leaked {forbidden!r} in:\n{out}")

        self.assertIn("Darwin [REDACTED_HOST] 24.6.0", lines[0])
        self.assertIn("[REDACTED_HOST] softwareupdated[295]", lines[1])
        self.assertIn("[REDACTED_HOST].local", lines[3])
        self.assertIn("\\134/Users\\134/[REDACTED]\\134/Library", lines[6])
        self.assertIn("\\134/Users\\134/Shared\\134/x", lines[6])
        self.assertIn("\\/Users\\/[REDACTED]\\/Desktop", lines[7])
        self.assertIn("\\/Users\\/Shared\\/pub", lines[7])
        self.assertIn("/Users/Shared/BridgePatcher.plist", lines[8])
        self.assertIn("TargetUserSession [REDACTED] 501", lines[9])
        self.assertIn("TargetUserSession 501 for [REDACTED]", lines[10])
        self.assertIn("ConsoleUser changed: '[REDACTED]' (501) -> 'NULL' (0)", lines[11])
        self.assertIn("TargetUserSession 0 for root", lines[12])
        self.assertIn("previous-system-uuid\t[REDACTED]", lines[14])
        self.assertIn("kern.uuid: [REDACTED]", lines[15])
        self.assertIn("SSID=0x125", lines[17])
        self.assertIn(", [REDACTED], kCFPreferencesAnyHost,", lines[19])
        self.assertIn("1 root       wheel", lines[21])

        # Default (REDACT_IDENTIFIERS=0) still scrubs personal/host identifiers but keeps hardware UUID/serial
        env_default = dict(env, PCD_REDACT_IDS="0")
        out_default = _run_awk(self.sanitize_text_awk, sample, env_default)
        self.assertIn(hw_uuid, out_default)
        self.assertIn(hw_serial, out_default)
        self.assertNotIn("aliceuser", out_default)
        self.assertNotIn("Alice-MBP.fritz.box", out_default)
        self.assertNotIn("Alice Example", out_default)

    def test_generic_or_short_username_does_not_corrupt_unrelated_words(self) -> None:
        sample = "\n".join(
            [
                "Standard macOS admin policy check succeeded",
                "User: admin_helper service started",
                "TargetUserSession admin 501",
                "ConsoleUser changed: 'admin' (501) -> 'NULL' (0)",
                "User: admin logged in from /Users/admin/Desktop with user=\"admin\"",
            ]
        ) + "\n"
        env = {
            "PCD_RUSER": "admin",
            "PCD_RNAME": "",
            "PCD_LHOST": "MacBook-Pro",
            "PCD_HNAME": "localhost",
            "PCD_FQDN": "localhost",
            "PCD_SHOST": "localhost",
            "PCD_CNAME": "",
            "PCD_HW_UUID": "",
            "PCD_HW_SERIAL": "",
            "PCD_REDACT_IDS": "1",
        }
        out = _run_awk(self.sanitize_text_awk, sample, env).splitlines()
        self.assertEqual(out[0], "Standard macOS admin policy check succeeded")
        self.assertEqual(out[1], "User: admin_helper service started")
        self.assertEqual(out[2], "TargetUserSession [REDACTED] 501")
        self.assertEqual(out[3], "ConsoleUser changed: '[REDACTED]' (501) -> 'NULL' (0)")
        self.assertEqual(out[4], "User: [REDACTED] logged in from /Users/[REDACTED]/Desktop with user=\"[REDACTED]\"")

    def test_sanitize_plist_xml_scrubs_console_users_previous_uuid_and_preserves_valid_xml(self) -> None:
        hw_uuid = "7441C477-BF1E-4F5A-9229-27C275AECB68"
        sample_xml = f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
\t<key>IOConsoleUsers</key>
\t<array>
\t\t<dict>
\t\t\t<key>CGSSessionUniqueSessionUUID</key>
\t\t\t<string>5EA0F952-02D5-4DDB-970F-3BFF9511184B</string>
\t\t\t<key>kCGSSessionUserIDKey</key>
\t\t\t<integer>501</integer>
\t\t\t<key>kCGSSessionUserNameKey</key>
\t\t\t<string>aliceuser</string>
\t\t\t<key>kCGSessionLongUserNameKey</key>
\t\t\t<string>Alice Example</string>
\t\t</dict>
\t</array>
\t<key>IOPlatformUUID</key>
\t<string>{hw_uuid}</string>
\t<key>previous-system-uuid</key>
\t<data>
\tNzQ0MUM0NzctQkYxRS00RjVBLTkyMjktMjdD
\tMjc1QUVDQjY4
\t</data>
\t<key>platform-uuid</key>
\t<data>NzQ0MUM0NzctQkYxRS00RjVBLTkyMjkt
\tMjdDMjc1QUVDQjY4</data>
\t<key>SomeHostNote</key>
\t<string>Host Alice-MBP.fritz.box (Alice's MacBook Pro) mail alice@private.org user \\/Users\\/aliceuser\\/Desktop uuid {hw_uuid}</string>
\t<key>SafePath</key>
\t<string>/Users/Shared/PatchCraft</string>
</dict>
</plist>
"""
        env = {
            "PCD_RUSER": "aliceuser",
            "PCD_RNAME": "Alice Example",
            "PCD_LHOST": "Alices-MacBook-Pro",
            "PCD_HNAME": "work-mbp.lan",
            "PCD_FQDN": "Alice-MBP.fritz.box",
            "PCD_SHOST": "Alice-MBP",
            "PCD_CNAME": "Alice\u2019s MacBook Pro",
            "PCD_HW_UUID": hw_uuid,
            "PCD_HW_SERIAL": "C02ZZ123ABCD",
            "PCD_REDACT_IDS": "1",
        }
        redacted_xml = _run_awk(self.sanitize_plist_awk, sample_xml, env)
        parsed = plistlib.loads(redacted_xml.encode("utf-8"))
        user_entry = parsed["IOConsoleUsers"][0]
        self.assertEqual(user_entry["CGSSessionUniqueSessionUUID"], "[REDACTED]")
        self.assertEqual(user_entry["kCGSSessionUserNameKey"], "[REDACTED]")
        self.assertEqual(user_entry["kCGSessionLongUserNameKey"], "[REDACTED]")
        self.assertEqual(parsed["IOPlatformUUID"], "[REDACTED]")
        self.assertEqual(parsed["previous-system-uuid"], b"")
        self.assertEqual(parsed["platform-uuid"], b"")
        self.assertNotIn("Alice-MBP", parsed["SomeHostNote"])
        self.assertNotIn("Alice's MacBook Pro", parsed["SomeHostNote"])
        self.assertNotIn("alice@private.org", parsed["SomeHostNote"])
        self.assertNotIn("aliceuser", parsed["SomeHostNote"])
        self.assertNotIn(hw_uuid, parsed["SomeHostNote"])
        self.assertEqual(parsed["SafePath"], "/Users/Shared/PatchCraft")

    def test_triage_check_redaction_catches_and_clears_new_leak_classes(self) -> None:
        tmp = Path(tempfile.mkdtemp(prefix="pcd-redact-audit-"))
        try:
            bundle = tmp / "patchcraft-diag-MacBookPro11,3-20261220-001408"
            (bundle / "hardware").mkdir(parents=True)
            (bundle / "system").mkdir(parents=True)
            (bundle / "logs" / "unified_filtered").mkdir(parents=True)
            (bundle / "manifest.json").write_text(
                json.dumps({"redaction": {"enabled": True, "identifiers_redacted": True}}),
                encoding="utf-8",
            )
            raw_nvram = "previous-system-uuid\t7441C477-BF1E-4F5A-9229-27C275AECB68\n"
            raw_sysctl = "kern.uuid: 7441C477-BF1E-4F5A-9229-27C275AECB68\n"
            raw_log = 'MetaData: {"container":"\\134/Users\\134/aliceuser\\134/Library"}\n'
            raw_plist = (
                '<?xml version="1.0" encoding="UTF-8"?>\n'
                '<plist version="1.0"><dict>\n'
                "\t<key>kCGSSessionUserNameKey</key>\n"
                "\t<string>aliceuser</string>\n"
                "\t<key>kCGSessionLongUserNameKey</key>\n"
                "\t<string>Alice Example</string>\n"
                "\t<key>CGSSessionUniqueSessionUUID</key>\n"
                "\t<string>5EA0F952-02D5-4DDB-970F-3BFF9511184B</string>\n"
                "\t<key>previous-system-uuid</key>\n"
                "\t<data>\n"
                "\tNzQ0MUM0NzctQkYxRS00RjVBLTkyMjktMjdD\n"
                "\tMjc1QUVDQjY4\n"
                "\t</data>\n"
                "</dict></plist>\n"
            )
            (bundle / "system" / "nvram.txt").write_text(raw_nvram, encoding="utf-8")
            (bundle / "hardware" / "sysctl.txt").write_text(raw_sysctl, encoding="utf-8")
            (bundle / "logs" / "unified_filtered" / "kernel.log").write_text(raw_log, encoding="utf-8")
            (bundle / "hardware" / "ioreg_devicetree.plist").write_text(raw_plist, encoding="utf-8")

            bad = subprocess.run(
                [sys.executable, str(TRIAGE), str(bundle), "--check-redaction", "--json"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(bad.returncode, 0)
            rules = {f["rule"] for f in json.loads(bad.stdout)["findings"]}
            self.assertTrue(
                {"previous_system_uuid", "hardware_uuid", "console_session_user", "escaped_user_home_path"}.issubset(rules),
                msg=f"Unexpected audit rules: {rules}",
            )

            env = {
                "PCD_RUSER": "aliceuser",
                "PCD_RNAME": "Alice Example",
                "PCD_LHOST": "Alices-MacBook-Pro",
                "PCD_HNAME": "work-mbp.lan",
                "PCD_FQDN": "Alice-MBP.fritz.box",
                "PCD_SHOST": "Alice-MBP",
                "PCD_CNAME": "Alice's MacBook Pro",
                "PCD_HW_UUID": "7441C477-BF1E-4F5A-9229-27C275AECB68",
                "PCD_HW_SERIAL": "C02ZZ123ABCD",
                "PCD_REDACT_IDS": "1",
            }
            (bundle / "system" / "nvram.txt").write_text(_run_awk(self.sanitize_text_awk, raw_nvram, env), encoding="utf-8")
            (bundle / "hardware" / "sysctl.txt").write_text(_run_awk(self.sanitize_text_awk, raw_sysctl, env), encoding="utf-8")
            (bundle / "logs" / "unified_filtered" / "kernel.log").write_text(_run_awk(self.sanitize_text_awk, raw_log, env), encoding="utf-8")
            (bundle / "hardware" / "ioreg_devicetree.plist").write_text(_run_awk(self.sanitize_plist_awk, raw_plist, env), encoding="utf-8")

            good = subprocess.run(
                [sys.executable, str(TRIAGE), str(bundle), "--check-redaction", "--json"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(good.returncode, 0, msg=good.stdout + "\n" + good.stderr)
            self.assertTrue(json.loads(good.stdout)["clean"])
        finally:
            shutil.rmtree(tmp, ignore_errors=True)

    @unittest.skipUnless(Path("/bin/zsh").exists(), "requires /bin/zsh")
    def test_zsh_sanitize_functions_end_to_end(self) -> None:
        src_lines = COLLECTOR.read_text(encoding="utf-8").splitlines()
        self.assertEqual(src_lines[-1].strip(), 'main "$@"')
        tmp = Path(tempfile.mkdtemp(prefix="pcd-zsh-redact-"))
        try:
            lib = tmp / "collector_lib.zsh"
            lib.write_text("\n".join(src_lines[:-1]) + "\n", encoding="utf-8")
            run = subprocess.run(
                [
                    "/bin/zsh",
                    "-c",
                    f'source "{lib}" && '
                    'REAL_USER="aliceuser" REAL_FULL_NAME="Alice Example" '
                    'LOCAL_HOST="Alices-MacBook-Pro" HOST_NAME="work-mbp.lan" '
                    'FQDN_HOST="Alice-MBP.fritz.box" SHORT_HOST="Alice-MBP" '
                    'COMPUTER_NAME="Alice\'s MacBook [Pro]" '
                    'HOST_HW_UUID="7441C477-BF1E-4F5A-9229-27C275AECB68" '
                    'HOST_SERIAL="C02ZZ123ABCD" REDACT_IDENTIFIERS=1 && '
                    'sanitize_filename "crash-alice-mbp-aliceuser-7441C477-BF1E-4F5A-9229-27C275AECB68.ips"',
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(run.returncode, 0, msg=run.stderr)
            self.assertEqual(run.stdout.strip(), "crash-host-user-uuid.ips")
        finally:
            shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
