"""Unit tests for scripts/prepare_fork_package_locks.py."""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT_PATH = REPO_ROOT / "scripts/prepare_fork_package_locks.py"

sys.path.insert(0, str(REPO_ROOT / "scripts"))
import prepare_fork_package_locks as locks  # noqa: E402


def make_fixture_repo(root: Path) -> None:
    """Create a minimal synthetic repository with valid maintainer manifest and lockfiles."""
    manifest = root / locks.DEPENDENCIES_MANIFEST_REL
    manifest.parent.mkdir(parents=True, exist_ok=True)
    manifest.write_text(
        """
private let playerPackage: Package.Dependency = usesMaintainerPlayer()
    ? .package(url: "https://github.com/TracyPlayer/KSPlayer", exact: "5.6.8")
    : .package(url: "https://github.com/kingslay/KSPlayer", exact: "5.6.2")
""".strip()
        + "\n",
        encoding="utf-8",
    )

    base_pins = [
        {
            "identity": "alamofire",
            "kind": "remoteSourceControl",
            "location": "https://github.com/Alamofire/Alamofire.git",
            "state": {
                "revision": "e938f8c66708e7352fc7e3512647fa54255b267a",
                "version": "5.11.2",
            },
        },
        {
            "identity": "ffmpegkit",
            "kind": "remoteSourceControl",
            "location": "https://github.com/TracyPlayer/FFmpegKit.git",
            "state": {
                "revision": "8e4937bfa9866bb19b535dd36ee5e5c20c47ff51",
                "version": "9.0.2",
            },
        },
        {
            "identity": "ksplayer",
            "kind": "remoteSourceControl",
            "location": "https://github.com/TracyPlayer/KSPlayer",
            "state": {
                "revision": "a3b2f58d73762ef0ef680bc43c4c0db21288b8af",
                "version": "5.6.8",
            },
        },
    ]

    ws_lock = root / locks.WORKSPACE_LOCK_REL
    ws_lock.parent.mkdir(parents=True, exist_ok=True)
    ws_lock.write_text(
        locks.format_lockfile_json({"pins": base_pins, "version": 2}),
        encoding="utf-8",
    )

    dep_lock = root / locks.DEPENDENCIES_LOCK_REL
    dep_lock.parent.mkdir(parents=True, exist_ok=True)
    dep_lock.write_text(
        locks.format_lockfile_json(
            {
                "originHash": "f5f9f9e179d24b367955e3dfcd3baf85fb78ddb471459cb6ca03c609fe597519",
                "pins": base_pins,
                "version": 3,
            }
        ),
        encoding="utf-8",
    )


class PrepareForkPackageLocksTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tempdir = Path(tempfile.mkdtemp(prefix="angellive-locks-test-"))
        make_fixture_repo(self.tempdir)

    def tearDown(self) -> None:
        shutil.rmtree(self.tempdir, ignore_errors=True)

    def test_check_maintainer_succeeds_for_matching_tracyplayer_locks(self) -> None:
        errors = locks.check_maintainer_locks(self.tempdir)
        self.assertEqual(errors, [])

    def test_check_maintainer_rejects_version_drift_between_lockfiles(self) -> None:
        dep_lock = self.tempdir / locks.DEPENDENCIES_LOCK_REL
        data = json.loads(dep_lock.read_text(encoding="utf-8"))
        for pin in data["pins"]:
            if pin["identity"] == "ffmpegkit":
                pin["state"]["revision"] = "1" * 40
        dep_lock.write_text(locks.format_lockfile_json(data), encoding="utf-8")

        errors = locks.check_maintainer_locks(self.tempdir)
        self.assertTrue(any("Lockfile mismatch for 'ffmpegkit'" in e for e in errors), errors)

    def test_check_maintainer_rejects_manifest_version_mismatch(self) -> None:
        manifest = self.tempdir / locks.DEPENDENCIES_MANIFEST_REL
        manifest.write_text(
            manifest.read_text(encoding="utf-8").replace('exact: "5.6.8"', 'exact: "5.6.9"'),
            encoding="utf-8",
        )

        errors = locks.check_maintainer_locks(self.tempdir)
        self.assertEqual(len(errors), 2, errors)
        self.assertTrue(all("5.6.9" in e for e in errors), errors)

    def test_check_maintainer_rejects_missing_pin(self) -> None:
        ws_lock = self.tempdir / locks.WORKSPACE_LOCK_REL
        data = json.loads(ws_lock.read_text(encoding="utf-8"))
        data["pins"] = [p for p in data["pins"] if p["identity"] != "ksplayer"]
        ws_lock.write_text(locks.format_lockfile_json(data), encoding="utf-8")

        errors = locks.check_maintainer_locks(self.tempdir)
        self.assertTrue(any("Expected exactly 1 'ksplayer' pin" in e for e in errors), errors)

    def test_prepare_fork_locks_rewrites_both_files_preserves_other_pins_and_is_idempotent(self) -> None:
        first_updated = locks.prepare_fork_locks(self.tempdir)
        self.assertEqual(len(first_updated), 2)

        for rel in (locks.WORKSPACE_LOCK_REL, locks.DEPENDENCIES_LOCK_REL):
            data = json.loads((self.tempdir / rel).read_text(encoding="utf-8"))
            self.assertNotIn("originHash", data)
            by_id = {p["identity"]: p for p in data["pins"]}
            self.assertEqual(by_id["ksplayer"]["location"], "https://github.com/kingslay/KSPlayer")
            self.assertEqual(by_id["ksplayer"]["state"]["version"], "5.6.2")
            self.assertEqual(
                by_id["ksplayer"]["state"]["revision"],
                "3df1658c3b4a94edc9c9927b8fcc2553a68e9e54",
            )
            self.assertEqual(
                by_id["ffmpegkit"]["location"], "https://github.com/kingslay/FFmpegKit.git"
            )
            self.assertEqual(by_id["ffmpegkit"]["state"]["version"], "9.0.2")
            self.assertEqual(
                by_id["ffmpegkit"]["state"]["revision"],
                "20e3ba2a4c36978fed7b12a56839fadd92e901ea",
            )
            # Non-player pins must remain untouched.
            self.assertEqual(by_id["alamofire"]["state"]["version"], "5.11.2")

        # Maintainer check must now reject the rewritten fork lockfiles.
        errors = locks.check_maintainer_locks(self.tempdir)
        self.assertTrue(any("must point to TracyPlayer" in e for e in errors), errors)

        # Running a second time must be a no-op.
        second_updated = locks.prepare_fork_locks(self.tempdir)
        self.assertEqual(second_updated, [])

    def test_prepare_fork_locks_rejects_public_manifest_version_drift(self) -> None:
        manifest = self.tempdir / locks.DEPENDENCIES_MANIFEST_REL
        manifest.write_text(
            manifest.read_text(encoding="utf-8").replace('exact: "5.6.2"', 'exact: "5.6.3"'),
            encoding="utf-8",
        )
        with self.assertRaises(locks.LockError):
            locks.prepare_fork_locks(self.tempdir)

    def test_cli_check_maintainer_and_fork_rewrite(self) -> None:
        ok = subprocess.run(
            [sys.executable, str(SCRIPT_PATH), "--check-maintainer", "--root", str(self.tempdir)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(ok.returncode, 0, ok.stderr)

        rewrite = subprocess.run(
            [sys.executable, str(SCRIPT_PATH), "--root", str(self.tempdir)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(rewrite.returncode, 0, rewrite.stderr)

        fail = subprocess.run(
            [sys.executable, str(SCRIPT_PATH), "--check-maintainer", "--root", str(self.tempdir)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(fail.returncode, 0)


if __name__ == "__main__":
    unittest.main()
