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
                    cmd.append("--redact-identifiers")
                run = subprocess.run(cmd, capture_output=True, text=True, check=False)
                self.assertEqual(run.returncode, 0, msg=run.stdout + "\n" + run.stderr)

                zips = sorted(out_dir.glob("patchcraft-diag-*.zip"))
                self.assertGreaterEqual(len(zips), 1)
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

                t_red = subprocess.run(
                    [sys.executable, str(TRIAGE), str(bundle_zip), "--check-redaction"],
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertEqual(t_red.returncode, 0, msg=t_red.stderr)
        finally:
            shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
