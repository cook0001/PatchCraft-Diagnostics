# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Regression tests for zsh EXIT/signal cleanup traps in Collect-PatchCraft-Diagnostics.command."""

from __future__ import annotations

import os
import re
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
COLLECTOR = REPO_ROOT / "collector" / "Collect-PatchCraft-Diagnostics.command"


def _extract_function_body(script_text: str, func_name: str) -> str:
    pattern = re.compile(rf"^{re.escape(func_name)}\(\)\s*\{{(.*?)^\}}", re.MULTILINE | re.DOTALL)
    match = pattern.search(script_text)
    if not match:
        raise AssertionError(f"Function {func_name}() not found in {COLLECTOR}")
    return match.group(1)


class TestCollectorCleanupTraps(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.collector_text = COLLECTOR.read_text(encoding="utf-8")

    def test_opencore_logs_only_removes_temp_mnt_root(self) -> None:
        with tempfile.TemporaryDirectory(prefix="pcd-test-oclogs-") as base:
            tmp_dir = Path(base) / "tmp"
            out_dir = Path(base) / "out"
            tmp_dir.mkdir()
            env = dict(os.environ, TMPDIR=str(tmp_dir))
            res = subprocess.run(
                ["/bin/zsh", str(COLLECTOR), "--opencore-logs-only", str(out_dir)],
                env=env,
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            self.assertEqual(res.returncode, 0, msg=res.stderr)
            leaked = list(tmp_dir.glob("patchcraft-oclogs.*"))
            self.assertEqual(leaked, [], msg=f"Leaked temp dirs: {leaked}")

    def test_health_audit_removes_temp_work_dir(self) -> None:
        with tempfile.TemporaryDirectory(prefix="pcd-test-health-") as base:
            tmp_dir = Path(base) / "tmp"
            out_json = Path(base) / "health.json"
            tmp_dir.mkdir()
            env = dict(os.environ, TMPDIR=str(tmp_dir))
            res = subprocess.run(
                [
                    "/bin/zsh",
                    str(COLLECTOR),
                    "--health-audit",
                    "--health-window",
                    "1h",
                    "--health-out",
                    str(out_json),
                ],
                env=env,
                capture_output=True,
                text=True,
                timeout=60,
                check=False,
            )
            self.assertEqual(res.returncode, 0, msg=res.stderr)
            self.assertTrue(out_json.is_file(), msg="health audit JSON was not written")
            leaked = list(tmp_dir.glob("patchcraft-health.*"))
            self.assertEqual(leaked, [], msg=f"Leaked temp dirs: {leaked}")

    def test_cleanup_priv_preserves_globals_on_exit_and_makes_files_writable(self) -> None:
        body = _extract_function_body(self.collector_text, "run_privileged_helper")
        match = re.search(r"(cleanup_priv\(\)\s*\{.*?\n    \})", body, re.DOTALL)
        self.assertIsNotNone(match, msg="cleanup_priv() not found inside run_privileged_helper()")
        cleanup_priv_def = match.group(1)

        with tempfile.TemporaryDirectory(prefix="pcd-test-priv-") as base:
            priv_dir = Path(base) / "privileged"
            sub_dir = priv_dir / "diagnostic_reports"
            sub_dir.mkdir(parents=True)
            ro_file = sub_dir / "WindowServer.ips"
            ro_file.write_text("sample\n", encoding="utf-8")
            os.chmod(ro_file, 0o440)
            os.chmod(sub_dir, 0o550)

            mnt_root = Path(base) / "mnt_root"
            mnt_root.mkdir()
            uid = str(os.getuid())
            gid = str(os.getgid())

            harness = f"""
set -euo pipefail
_PRIV_DIR=""
_PRIV_CALLER_UID=""
_PRIV_CALLER_GID=""
_PRIV_MNT_ROOT=""
typeset -a _PRIV_TEMP_MOUNTS
_PRIV_CLEANUP_DONE=0

run_test() {{
    local priv_dir="$1"
    local caller_uid="$2"
    local caller_gid="$3"
    _PRIV_DIR="$priv_dir"
    _PRIV_CALLER_UID="$caller_uid"
    _PRIV_CALLER_GID="$caller_gid"
    _PRIV_MNT_ROOT="$4"
    _PRIV_TEMP_MOUNTS=()
    _PRIV_CLEANUP_DONE=0
{cleanup_priv_def}
    trap cleanup_priv EXIT
    exit 0
}}
run_test "$1" "$2" "$3" "$4"
"""
            try:
                res = subprocess.run(
                    ["/bin/zsh", "-c", harness, "--", str(priv_dir), uid, gid, str(mnt_root)],
                    capture_output=True,
                    text=True,
                    timeout=15,
                    check=False,
                )
                self.assertEqual(res.returncode, 0, msg=res.stderr)
                self.assertFalse(mnt_root.exists(), msg="cleanup_priv did not remove _PRIV_MNT_ROOT")
                dir_mode = stat.S_IMODE(os.stat(sub_dir).st_mode)
                file_mode = stat.S_IMODE(os.stat(ro_file).st_mode)
                self.assertTrue(dir_mode & stat.S_IWUSR, msg=f"sub_dir still not owner-writable: {oct(dir_mode)}")
                self.assertTrue(file_mode & stat.S_IWUSR, msg=f"ro_file still not owner-writable: {oct(file_mode)}")
            finally:
                # Ensure TemporaryDirectory teardown succeeds even if the assertion fails
                os.chmod(sub_dir, 0o700)
                if ro_file.exists():
                    os.chmod(ro_file, 0o600)

    def test_cleanup_main_removes_readonly_work_dir_contents(self) -> None:
        body = _extract_function_body(self.collector_text, "main")
        match = re.search(r"(cleanup_main\(\)\s*\{.*?\n    \})", body, re.DOTALL)
        self.assertIsNotNone(match, msg="cleanup_main() not found inside main()")
        cleanup_main_def = match.group(1)

        with tempfile.TemporaryDirectory(prefix="pcd-test-main-") as base:
            work_dir = Path(base) / "patchcraft-diag-work.test"
            ro_dir = work_dir / "privileged" / "var_log"
            ro_dir.mkdir(parents=True)
            ro_file = ro_dir / "system.log"
            ro_file.write_text("log\n", encoding="utf-8")
            os.chmod(ro_file, 0o444)
            os.chmod(ro_dir, 0o555)

            harness = f"""
set -euo pipefail
WORK_DIR=""
_UPLOAD_WORK_TMP=""
_MAIN_CLEANUP_DONE=0
cleanup_upload() {{
    if [[ -n "${{_UPLOAD_WORK_TMP:-}}" && -d "$_UPLOAD_WORK_TMP" ]]; then
        /bin/rm -rf "$_UPLOAD_WORK_TMP"
    fi
    _UPLOAD_WORK_TMP=""
}}
run_main_test() {{
    WORK_DIR="$1"
    _MAIN_CLEANUP_DONE=0
{cleanup_main_def}
    trap cleanup_main EXIT
}}
run_main_test "$1"
"""
            try:
                res = subprocess.run(
                    ["/bin/zsh", "-c", harness, "--", str(work_dir)],
                    capture_output=True,
                    text=True,
                    timeout=15,
                    check=False,
                )
                self.assertEqual(res.returncode, 0, msg=res.stderr)
                self.assertFalse(work_dir.exists(), msg="cleanup_main failed to remove read-only WORK_DIR")
            finally:
                if ro_dir.exists():
                    os.chmod(ro_dir, 0o700)
                if ro_file.exists():
                    os.chmod(ro_file, 0o600)

    def test_exit_traps_do_not_reference_enclosing_locals(self) -> None:
        """Guard against zsh clearing function locals before EXIT traps execute."""
        for func_name, cleanup_name, forbidden in (
            ("run_opencore_logs_only", "cleanup_oclogs", ("$mnt_root", "${temp_mounts")),
            ("run_privileged_helper", "cleanup_priv", ("$priv_dir", "$caller_uid", "$caller_gid", "$mnt_root", "${temp_mounts")),
            ("run_health_audit", "cleanup_health", ("$work_tmp", "${work_tmp")),
        ):
            body = _extract_function_body(self.collector_text, func_name)
            match = re.search(rf"{re.escape(cleanup_name)}\(\)\s*\{{(.*?)\n    \}}", body, re.DOTALL)
            self.assertIsNotNone(match, msg=f"{cleanup_name}() missing from {func_name}()")
            cleanup_body = match.group(1)
            for token in forbidden:
                self.assertNotIn(
                    token,
                    cleanup_body,
                    msg=f"{cleanup_name}() must not reference local {token} in zsh EXIT trap",
                )


if __name__ == "__main__":
    unittest.main()
