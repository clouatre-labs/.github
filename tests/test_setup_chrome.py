"""Tests for actions/setup-chrome/install.sh against a local archive."""

import hashlib
import os
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "actions" / "setup-chrome" / "install.sh"
VERSION = "0.0.0-test"
PLATFORM = {"aarch64": "linux-arm64", "x86_64": "linux64"}[os.uname().machine]


def make_archive(tmp: Path) -> tuple[Path, str]:
    """Write a fake chrome-headless-shell zip for this machine's platform that echoes the version; return (zip, sha256)."""
    member = f"chrome-headless-shell-{PLATFORM}/chrome-headless-shell"
    payload = f"#!/bin/sh\necho 'Chrome for Testing {VERSION}'\n"
    archive = tmp / f"chrome-headless-shell-{PLATFORM}.zip"
    with zipfile.ZipFile(archive, "w") as zf:
        zf.writestr(member, payload)
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    return archive, digest


@unittest.skipUnless(sys.platform.startswith("linux"), "install.sh supports Linux only")
class InstallScriptTest(unittest.TestCase):
    def run_script(self, archive: Path, sha256: str, tmp: Path) -> subprocess.CompletedProcess:
        env = {
            **os.environ,
            "RUNNER_TEMP": str(tmp),
            "GITHUB_OUTPUT": str(tmp / "output"),
            "GITHUB_ENV": str(tmp / "env"),
            "SETUP_CHROME_VERSION": VERSION,
            "SETUP_CHROME_SHA256_LINUX_ARM64": sha256,
            "SETUP_CHROME_SHA256_LINUX64": sha256,
            "SETUP_CHROME_URL": archive.as_uri(),
        }
        return subprocess.run(["bash", str(SCRIPT)], env=env, capture_output=True, text=True)

    def test_installs_and_exports_the_binary(self):
        with tempfile.TemporaryDirectory() as raw:
            tmp = Path(raw)
            archive, digest = make_archive(tmp)
            result = self.run_script(archive, digest, tmp)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn(f"Chrome for Testing {VERSION}", result.stdout)
            exported = (tmp / "env").read_text().strip()
            self.assertTrue(exported.startswith("CHROME_BIN="), exported)
            self.assertTrue(Path(exported.split("=", 1)[1]).is_file())

    def test_fails_on_checksum_mismatch(self):
        with tempfile.TemporaryDirectory() as raw:
            tmp = Path(raw)
            result = self.run_script(make_archive(tmp)[0], "0" * 64, tmp)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse((tmp / f"chrome-headless-shell-{PLATFORM}").exists())


if __name__ == "__main__":
    unittest.main()
