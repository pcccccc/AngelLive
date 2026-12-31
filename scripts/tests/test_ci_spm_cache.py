"""Security and workflow contracts for the shared CI SwiftPM cache."""

from __future__ import annotations

import hashlib
import hmac
import io
import json
import netrc
import os
import re
import shlex
import stat
import subprocess
import sys
import tarfile
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/ci_spm_cache.py"
WORKFLOW = ROOT / ".github/workflows/ci.yml"
sys.path.insert(0, str(ROOT / "scripts"))
import ci_spm_cache as cache  # noqa: E402

TOKEN = b"fixture-cache-secret-for-tests"
MAINTAINER = "github.repository == 'pcccccc/AngelLive'"
FORK = "github.repository != 'pcccccc/AngelLive'"


class CacheTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.cache = self.root / "SwiftPMCache"
        self.repo = self.cache / "repositories/source-a"
        self.repo.mkdir(parents=True)
        self.config = self.repo / "config"
        self.config.write_bytes(b'[remote "origin"]\n\turl = https://example.invalid/source-a.git\n')
        self.archive = self.root / "spm.enc"
        self.target = self.root / "restored"
        self.outputs = self.root / "outputs"

    def assert_rejected(self):
        with redirect_stdout(io.StringIO()) as messages:
            self.assertFalse(cache.restore(self.target, self.archive, TOKEN))
        self.assertIn("::warning::", messages.getvalue())
        self.assertNotIn(TOKEN.decode(), messages.getvalue())
        self.assertEqual(set(self.root.iterdir()), {self.cache})

    def cli(self, operation, token=TOKEN, status=0):
        result = subprocess.run(
            [sys.executable, str(SCRIPT), operation, "--archive", str(self.archive),
             "--cache-dir", str(self.cache if operation == "save" else self.target)],
            env={**os.environ, "FFMPEGKIT_TOKEN": token.decode(), "GITHUB_OUTPUT": str(self.outputs)},
            capture_output=True,
        )
        self.assertEqual(result.returncode, status, result.stderr)
        for secret in (TOKEN, token):
            if secret:
                self.assertNotIn(secret, result.stdout + result.stderr)
        return result.stdout

    def test_round_trip_keeps_modes_and_only_shared_repositories_and_artifacts(self):
        (self.repo / "empty").mkdir(mode=0o750)
        (self.repo / "empty").chmod(0o750)
        self.config.chmod(0o444)
        tool = self.cache / "artifacts/source-b"
        tool.parent.mkdir()
        tool.write_bytes(os.urandom(cache.CHUNK + 19))
        tool.chmod(0o751)
        for ignored in ("DerivedData", "checkouts", "manifests"):
            (self.cache / ignored).mkdir()
            (self.cache / ignored / "file").write_bytes(b"excluded")
        self.cli("save")
        encrypted = self.archive.read_bytes()
        self.assertNotIn(self.config.read_bytes(), encrypted)
        self.assertNotIn(TOKEN, encrypted)
        self.assertIn(b"cache_hit=true", self.cli("restore"))
        self.assertEqual(self.outputs.read_text(), "cache_hit=true\n")
        self.assertEqual({p.name for p in self.target.iterdir()}, {"repositories", "artifacts"})
        for source in [tool, self.repo / "empty", self.config]:
            restored = self.target / source.relative_to(self.cache)
            self.assertEqual(stat.S_IMODE(restored.stat().st_mode), stat.S_IMODE(source.stat().st_mode))
            if source.is_file():
                self.assertEqual(restored.read_bytes(), source.read_bytes())
            else:
                self.assertTrue(restored.is_dir())

    def test_format_authenticates_header_salts_iv_and_ciphertext_with_separate_key(self):
        with mock.patch.object(subprocess, "Popen", wraps=subprocess.Popen) as spawn:
            cache.save(self.cache, self.archive, TOKEN)
        data = self.archive.read_bytes()
        salt = data[6:22]
        self.assertEqual(data[:6], b"ALSPM\x01")
        self.assertEqual(data[54:62], b"Salted__")
        self.assertEqual(len(data[70:]) % 16, 0)
        keys = hashlib.pbkdf2_hmac("sha256", TOKEN, salt, 600_000, dklen=64)
        password = keys[:32].hex().encode()
        iv = hashlib.pbkdf2_hmac("sha256", password, data[62:70], 10_000, dklen=48)[32:]
        self.assertEqual(data[22:54], hmac.digest(keys[32:], data[:22] + iv + data[54:], "sha256"))
        command = spawn.call_args.args[0]
        self.assertIn("-aes-256-cbc", command)
        self.assertRegex(command[command.index("-pass") + 1], r"^fd:\d+$")
        self.assertEqual(spawn.call_args.kwargs["env"], {})
        for secret in (TOKEN, password, keys[32:].hex().encode(), iv.hex().encode()):
            self.assertNotIn(secret, " ".join(command).encode())
        cache.save(self.cache, self.archive, TOKEN)
        self.assertNotEqual(salt, self.archive.read_bytes()[6:22])

    def test_absent_and_rotated_keys_and_damaged_cache_are_clean_misses(self):
        self.assertIn(b"cache_hit=false", self.cli("restore"))
        self.cli("save")
        message = self.cli("restore", b"rotated-test-key")
        self.assertIn(b"::warning::", message)
        self.assertIn(b"cache_hit=false", message)
        self.assertEqual(set(self.root.iterdir()), {self.cache, self.outputs})
        self.archive.write_bytes(b"truncated")
        self.assertIn(b"cache_hit=false", self.cli("restore"))
        self.assertEqual(self.outputs.read_text().splitlines(), ["cache_hit=false"] * 3)
        self.assertEqual(set(self.root.iterdir()), {self.cache, self.outputs})
        self.cli("save", b"", status=1)
        self.assertFalse(self.archive.exists())

    def test_tampering_never_reaches_openssl_or_tar(self):
        cache.save(self.cache, self.archive, TOKEN)
        encrypted = self.archive.read_bytes()
        for offset in (0, 8, 24, 63, 70, len(encrypted) // 2, -1):
            with self.subTest(offset=offset):
                corrupt = bytearray(encrypted)
                corrupt[offset] ^= 0x10
                self.archive.write_bytes(corrupt)
                with mock.patch.object(cache, "_openssl") as openssl, mock.patch.object(tarfile, "open") as tar, \
                        mock.patch.object(hmac, "compare_digest", wraps=hmac.compare_digest) as compare:
                    self.assert_rejected()
                if offset != 0:
                    compare.assert_called_once()
                openssl.assert_not_called()
                tar.assert_not_called()

    def test_authenticated_bad_members_do_not_publish_even_earlier_files(self):
        outside = self.root / "escape"
        for name, kind, link in [
            ("../escape", tarfile.REGTYPE, ""),
            (str(outside), tarfile.REGTYPE, ""),
            ("repositories/../../escape", tarfile.REGTYPE, ""),
            ("repositories/link", tarfile.SYMTYPE, "../../escape"),
            ("repositories/link", tarfile.LNKTYPE, "../escape"),
            ("repositories/fifo", tarfile.FIFOTYPE, ""),
            ("repositories/.netrc", tarfile.REGTYPE, ""),
        ]:
            with self.subTest(name=name, kind=kind):
                def add(tar, *args, **kwargs):
                    if tar.members:
                        return
                    first = tarfile.TarInfo("repositories/first")
                    first.size = 1
                    tar.addfile(first, io.BytesIO(b"x"))
                    member = tarfile.TarInfo(name)
                    member.type = kind
                    member.linkname = link
                    tar.addfile(member)

                # Sign a malformed fixture so rejection must occur at extraction.
                with mock.patch.object(tarfile.TarFile, "add", add):
                    cache.save(self.cache, self.archive, TOKEN)
                self.assert_rejected()
                self.assertFalse(outside.exists())

    def test_reject_credentials_links_and_build_trees_before_packaging(self):
        (self.repo / "HEAD").write_bytes(b"refs/heads/main")
        for name, content in [
            ("pack", b"x" * (cache.CHUNK - 3) + TOKEN),
            (TOKEN.decode(), b"private path"),
            ("config", b"url = https://user:other@example.invalid/repo.git\n"),
            ("config", b"url = https://example.invalid/repo.git?auth=other\n"),
            ("config", b"\textraheader = AUTHORIZATION: basic fixture\n"),
            (".netrc", b"fixture"),
            ("ffmpegkit_git_credentials", b"fixture"),
            ("DerivedData", b"fixture"),
            ("link", None),
        ]:
            with self.subTest(name=name):
                path = self.repo / name
                if content is None:
                    path.symlink_to(self.root)
                else:
                    path.write_bytes(content)
                with mock.patch.object(cache, "_openssl") as openssl:
                    with self.assertRaises(cache.InvalidCache):
                        cache.save(self.cache, self.archive, TOKEN)
                    openssl.assert_not_called()
                self.assertFalse(self.archive.exists())
                path.unlink()
        self.config.write_bytes(TOKEN)
        self.cli("save", status=1)
        self.assertEqual(set(self.root.iterdir()), {self.cache})

    def test_oversize_cache_is_not_published(self):
        with mock.patch.object(cache, "MAX_BYTES", 8):
            with self.assertRaises(cache.InvalidCache):
                cache.save(self.cache, self.archive, TOKEN)
        self.assertFalse(self.archive.exists())


class WorkflowTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # macOS ships Ruby with Psych. No pip installation or network access.
        cls.text = WORKFLOW.read_text()
        cls.workflow = json.loads(subprocess.check_output(
            ["ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.safe_load(STDIN.read))"],
            input=cls.text, text=True,
        ))
        cls.jobs = cls.workflow["jobs"]
        cls.core = cls.jobs["core-tests"]["steps"]
        cls.steps = cls.jobs["dependencies-and-builds"]["steps"]

    def step(self, fragment, steps=None):
        matches = [s for s in (self.steps if steps is None else steps) if fragment in s["name"]]
        self.assertEqual(len(matches), 1, fragment)
        return matches[0]

    def test_two_serial_jobs_and_fork_guard(self):
        self.assertEqual(set(self.jobs), {"core-tests", "dependencies-and-builds"})
        self.assertEqual(self.workflow["permissions"], {"contents": "read"})
        self.assertNotIn("pull_request_target", self.text)
        self.assertNotIn("continue-on-error", self.text)
        job = self.jobs["dependencies-and-builds"]
        self.assertEqual(job["needs"], ["core-tests"])
        self.assertEqual(job["timeout-minutes"], 90)
        self.assertEqual(job["if"], FORK + " || github.event_name != 'pull_request' || "
                         "github.event.pull_request.head.repo.full_name == github.repository")
        self.assertNotIn("secrets.", json.dumps(self.jobs["core-tests"]))
        self.assertNotIn("secrets.", json.dumps(job["env"]))
        for entry in self.jobs.values():
            self.assertEqual(entry["runs-on"], "xcode-27")
            self.assertNotIn("strategy", entry)
            self.assertFalse(self.step("Check out", entry["steps"])["with"]["persist-credentials"])
            check = self.step("Verify Xcode 27.1", entry["steps"])["run"]
            self.assertIn('xcode_version="$(xcodebuild -version)"', check)
            self.assertIn("27[.]1", check)
        self.assertEqual(self.text.count("xcodebuild -downloadComponent metalToolchain"), 1)
        self.assertIn("xcrun --sdk macosx metal -v", self.step("Install Metal")["run"])
        self.assertEqual(self.step("Prepare public")["if"], FORK)
        self.assertEqual(self.step("Check maintainer", self.core)["if"], MAINTAINER)
        for package, steps in [("AngelLiveCore", self.core), ("AngelLiveDependencies", self.steps)]:
            command = shlex.split(self.step("Test " + package, steps)["run"].replace("\\\n", ""))
            self.assertEqual(command[:4], ["swift", "test", "--package-path", "Shared/" + package])
            self.assertTrue((ROOT / command[3] / "Package.swift").is_file())
            self.assertIn("--no-parallel", command)
            self.assertIn("--disable-automatic-resolution", command)
            if steps is self.steps:
                self.assertEqual(command[command.index("--cache-path") + 1], "$RUNNER_TEMP/SwiftPMCache")
                self.assertEqual(command[command.index("--scratch-path") + 1], "$RUNNER_TEMP/DerivedData/dependencies")
                self.assertEqual(command[-4:], ["rm", "-rf", "--", "${RUNNER_TEMP:?}/DerivedData/dependencies"])
        order = ["Prepare public", "Install Metal", "Identify SwiftPM", "Restore encrypted",
                 "Authenticate", "Configure in-memory", "Test AngelLiveDependencies", "Build Debug",
                 "Forget temporary", "Encrypt SwiftPM", "Save encrypted"]
        positions = [self.steps.index(self.step(fragment)) for fragment in order]
        self.assertEqual(positions, sorted(positions))

    def test_step_references_shell_syntax_and_pinned_actions(self):
        for job in self.jobs.values():
            earlier = set()
            for step in job["steps"]:
                for name in re.findall(r"\bsteps\.([\w-]+)\.outputs\.", json.dumps(step)):
                    self.assertIn(name, earlier)
                if "id" in step:
                    self.assertNotIn(step["id"], earlier)
                    earlier.add(step["id"])
                if "uses" in step:
                    self.assertRegex(step["uses"], r"^actions/(?:checkout|cache(?:/restore|/save)?)@[0-9a-f]{40}$")
                if "run" in step:
                    run = step["run"]
                    subprocess.run(["bash", "-n"], input=run, text=True, check=True)
                    for path in re.findall(r"scripts/[\w/]+\.py", run):
                        self.assertTrue((ROOT / path).is_file())
        for operation, step in [("save", self.step("Encrypt SwiftPM")), ("restore", self.step("Authenticate"))]:
            self.assertEqual(shlex.split(step["run"]), [
                "python3", "scripts/ci_spm_cache.py", operation,
                "--cache-dir", "$RUNNER_TEMP/SwiftPMCache", "--archive", "$RUNNER_TEMP/spm.enc",
            ])

    def test_only_ciphertext_can_cross_the_maintainer_cache_boundary(self):
        public = self.step("Cache public Swift", self.core)
        self.assertEqual(public["with"]["path"].splitlines(),
                         ["~/Library/Caches/org.swift.swiftpm", "~/.cache/org.swift.swiftpm"])
        fork = self.step("Cache public fork")
        self.assertEqual(fork["if"], FORK)
        self.assertEqual(fork["with"]["path"].splitlines(), [
            "${{ runner.temp }}/SwiftPMCache/repositories", "${{ runner.temp }}/SwiftPMCache/artifacts",
        ])
        self.assertEqual(fork["with"]["key"], "spm-public-${{ steps.spm.outputs.key }}")
        encrypted = self.step("Restore encrypted")
        save = self.step("Save encrypted")
        caches = [s for s in self.core + self.steps if s.get("uses", "").startswith("actions/cache")]
        self.assertEqual(caches, [public, fork, encrypted, save])
        self.assertIn("actions/cache/restore@", encrypted["uses"])
        self.assertIn("actions/cache/save@", save["uses"])
        self.assertEqual(encrypted["if"], MAINTAINER)
        self.assertEqual(self.step("Authenticate")["if"], MAINTAINER)
        for step in (encrypted, save):
            self.assertEqual(step["with"]["path"], "${{ runner.temp }}/spm.enc")
        for step in (self.step("Encrypt SwiftPM"), save):
            self.assertEqual(step["if"], "success() && " + MAINTAINER + " && steps.restore.outputs.cache_hit == 'false'")
        for step in self.steps:
            if "secrets." in json.dumps(step):
                self.assertIn(MAINTAINER, step["if"])
                self.assertEqual(step["env"], {"FFMPEGKIT_TOKEN": "${{ secrets.FFMPEGKIT_TOKEN }}"})
                self.assertNotIn("secrets.", step["run"])
        self.assertEqual([s for s in self.core + self.steps if ".netrc" in json.dumps(s)],
                         [self.step("Configure in-memory"), self.step("Forget temporary")])
        self.assertNotIn("ffmpegkit_git_credentials", self.text)
        self.assertNotIn("store --file", self.text)

    def test_keys_follow_all_pins_and_allow_authenticated_refresh(self):
        inputs = self.step("Identify SwiftPM")
        paths = re.findall(r"'([^']+)'", inputs["env"]["INPUT_HASH"])
        tracked = subprocess.check_output(
            ["git", "ls-files", "*/Package.swift", "*/Package.resolved"], cwd=ROOT, text=True
        ).splitlines()
        self.assertCountEqual(paths, tracked)
        self.assertIn("v1-${{ runner.os }}-${{ runner.arch }}-xcode-27-$INPUT_HASH", inputs["run"])
        restore = self.step("Restore encrypted")["with"]
        self.assertEqual(restore["restore-keys"], "spm-private-${{ steps.spm.outputs.key }}-")
        self.assertEqual(restore["key"], restore["restore-keys"] + "${{ github.run_id }}-${{ github.run_attempt }}")
        self.assertEqual(self.step("Save encrypted")["with"]["key"], "${{ steps.encrypted.outputs.cache-primary-key }}")
        for step in self.steps + self.core:
            self.assertNotIn("TOKEN", json.dumps(step.get("with", {})))

    def test_player_credentials_are_scoped_and_forgotten(self):
        # Use a short path for the Unix socket and an isolated Git configuration.
        with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
            home = Path(tmp) / "home"
            home.mkdir()
            auth_file = home / ".netrc"
            env = dict(HOME=str(home), RUNNER_TEMP=tmp, PATH=os.environ["PATH"],
                       GIT_CONFIG_GLOBAL=tmp + "/gitconfig", GIT_CONFIG_NOSYSTEM="1", GIT_TERMINAL_PROMPT="0")
            private = (b"TracyPlayer/KSPlayer", b"TracyPlayer/KSPlayer.git",
                       b"TracyPlayer/FFmpegKit.git", b"TracyPlayer/FFmpegKit")

            def fill(path):
                return subprocess.run(
                    ["git", "credential", "fill"], cwd=tmp, env=env,
                    input=b"url=https://github.com/" + path + b"\n\n", capture_output=True,
                )

            setup = self.step("Configure in-memory")
            cleanup = self.step("Forget temporary")
            self.assertEqual(setup["if"], MAINTAINER)
            self.assertEqual(cleanup["if"], "always() && " + MAINTAINER)
            try:
                result = subprocess.run(
                    ["bash", "-eo", "pipefail", "-c", setup["run"]], cwd=tmp, umask=0o022,
                    env=dict(env, FFMPEGKIT_TOKEN=TOKEN.decode()), check=True, capture_output=True,
                )
                self.assertNotIn(TOKEN, result.stdout + result.stderr)
                for path in private:
                    with self.subTest(path=path):
                        result = fill(path)
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertIn(b"username=x-access-token", result.stdout.splitlines())
                        self.assertIn(b"password=" + TOKEN, result.stdout.splitlines())
                for path in (b"fixture/other.git", b"TracyPlayer/other"):
                    self.assertNotEqual(fill(path).returncode, 0)
                self.assertEqual(stat.S_IMODE(auth_file.stat().st_mode), 0o600)
                credentials = netrc.netrc(str(auth_file))
                self.assertEqual(set(credentials.hosts), {"github.com"})
                login, _, password = credentials.authenticators("github.com")
                self.assertEqual((login, password), ("x-access-token", TOKEN.decode()))
                for file in Path(tmp).rglob("*"):
                    if file.is_file() and file != auth_file:
                        self.assertNotIn(TOKEN, file.read_bytes())
            finally:
                subprocess.run(["bash", "-ec", cleanup["run"]], cwd=tmp, env=env, check=True)
            self.assertFalse(auth_file.exists())
            self.assertFalse((Path(tmp) / "git-auth").exists())
            for path in private:
                with self.subTest(path=path, phase="after cleanup"):
                    self.assertNotEqual(fill(path).returncode, 0)

    def test_cleanup_removes_files_and_reports_cache_shutdown_failure(self):
        with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
            auth_dir = Path(tmp) / "git-auth"
            auth_dir.mkdir()
            auth_file = Path(tmp) / ".netrc"
            auth_file.write_bytes(TOKEN)
            fake_git = Path(tmp) / "git"
            fake_git.write_text('#!/bin/sh\n[ "$1" = credential-cache ] && [ "$3" = exit ] || exit 1\nexit 37\n')
            fake_git.chmod(0o700)
            result = subprocess.run(
                ["bash", "-eo", "pipefail", "-c", self.step("Forget temporary")["run"]],
                cwd=tmp, env=dict(HOME=tmp, RUNNER_TEMP=tmp, PATH=tmp + ":" + os.environ["PATH"]), capture_output=True,
            )
            self.assertEqual(result.returncode, 37)
            self.assertFalse(auth_file.exists())
            self.assertFalse(auth_dir.exists())

    def test_build_order_destinations_incremental_reuse_cleanup_and_failure(self):
        script = self.step("Build Debug")["run"]
        schemes = ["AngelLive", "AngelLiveMacOS", "AngelLiveMacOS-AppStore", "AngelLiveTVOS", "AngelLiveTVOS-SimpleLive"]
        for private in (True, False):
            with self.subTest(private=private), tempfile.TemporaryDirectory() as tmp:
                runner = Path(tmp)
                fake = runner / "xcodebuild"
                fake.write_text("""#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
dd = Path(args[args.index("-derivedDataPath")+1])
print(json.dumps([args, [p.name for p in dd.parent.glob("*")]]))
dd.mkdir(parents=True, exist_ok=True)
if args[args.index("-scheme")+1] == os.environ["FAIL"]:
    sys.exit(37)
""")
                fake.chmod(0o700)
                result = subprocess.run(
                    ["bash", "-eo", "pipefail", "-c", script], cwd=ROOT,
                    env=dict(RUNNER_TEMP=tmp, USE_PRIVATE_FFMPEG=str(private).lower(),
                             FAIL="AngelLiveMacOS" if private else "", PATH=tmp + ":" + os.environ["PATH"]),
                    capture_output=True, text=True,
                )
                self.assertEqual(result.returncode, 37 if private else 0, result.stderr)
                records = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("[")]
                self.assertEqual([r[1] for r in records], [[], [], ["macos"], [], ["tvos"]])
                self.assertFalse(list((runner / "DerivedData").iterdir()))
                tv = "generic/platform=tvOS Simulator" if private else "generic/platform=tvOS"
                for index, (args, _) in enumerate(records):
                    scheme = schemes[index]
                    self.assertTrue(list(ROOT.glob(f"*/*.xcodeproj/xcshareddata/xcschemes/{scheme}.xcscheme")))
                    platform = ["ios", "macos", "macos", "tvos", "tvos"][index]
                    options = {
                        "-workspace": "AngelLive.xcworkspace", "-scheme": scheme, "-configuration": "Debug",
                        "-destination": ["generic/platform=iOS Simulator", "generic/platform=macOS",
                                         "generic/platform=macOS", tv, tv][index],
                        "-clonedSourcePackagesDirPath": tmp + "/SourcePackages",
                        "-packageCachePath": tmp + "/SwiftPMCache",
                        "-derivedDataPath": tmp + "/DerivedData/" + platform,
                        "-scmProvider": "system",
                    }
                    for flag, value in options.items():
                        self.assertEqual(args[args.index(flag) + 1], value)
                    self.assertEqual("-packageAuthorizationProvider" in args, private)
                    if private:
                        self.assertEqual(args[args.index("-packageAuthorizationProvider") + 1], "netrc")
                    self.assertIn("-onlyUsePackageVersionsFromResolvedFile", args)
                    self.assertIn("-skipPackageUpdates", args)
                    self.assertIn("-skipPackagePluginValidation", args)
                    self.assertIn("CODE_SIGNING_ALLOWED=NO", args)
                    self.assertEqual(args[-1], "build")


if __name__ == "__main__":
    unittest.main()
