#!/usr/bin/env python3
"""Manage KSPlayer/FFmpegKit SwiftPM lockfile pins between maintainer and fork builds.

The official pcccccc/AngelLive repository tracks LGPL TracyPlayer pins in both:
  - AngelLive.xcworkspace/xcshareddata/swiftpm/Package.resolved
  - Shared/AngelLiveDependencies/Package.resolved

Usage:
  python3 scripts/prepare_fork_package_locks.py
      Rewrite both Package.resolved files to the public GPL kingslay pins.

  python3 scripts/prepare_fork_package_locks.py --check-maintainer
      Verify both Package.resolved files pin the same TracyPlayer KSPlayer and
      FFmpegKit versions and match Shared/AngelLiveDependencies/Package.swift.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any

WORKSPACE_LOCK_REL = Path("AngelLive.xcworkspace/xcshareddata/swiftpm/Package.resolved")
DEPENDENCIES_LOCK_REL = Path("Shared/AngelLiveDependencies/Package.resolved")
DEPENDENCIES_MANIFEST_REL = Path("Shared/AngelLiveDependencies/Package.swift")

MAINTAINER_KSPLAYER_URL = "https://github.com/TracyPlayer/KSPlayer"
MAINTAINER_FFMPEGKIT_URL = "https://github.com/TracyPlayer/FFmpegKit.git"

PUBLIC_PLAYER_PINS: dict[str, dict[str, Any]] = {
    "ksplayer": {
        "identity": "ksplayer",
        "kind": "remoteSourceControl",
        "location": "https://github.com/kingslay/KSPlayer",
        "state": {
            "revision": "3df1658c3b4a94edc9c9927b8fcc2553a68e9e54",
            "version": "5.6.2",
        },
    },
    "ffmpegkit": {
        "identity": "ffmpegkit",
        "kind": "remoteSourceControl",
        "location": "https://github.com/kingslay/FFmpegKit.git",
        "state": {
            "revision": "20e3ba2a4c36978fed7b12a56839fadd92e901ea",
            "version": "9.0.2",
        },
    },
}

HEX_SHA_RE = re.compile(r"^[0-9a-f]{40}$")
PACKAGE_EXACT_RE = re.compile(
    r'\.package\(\s*url:\s*"(?P<url>[^"]+)"\s*,\s*exact:\s*"(?P<version>[^"]+)"\s*\)'
)


class LockError(Exception):
    """Raised when lockfiles or manifest declarations fail validation."""


def normalize_github_url(url: str) -> str:
    normalized = url.strip().rstrip("/").lower()
    if normalized.endswith(".git"):
        normalized = normalized[:-4]
    return normalized


def parse_manifest_player_versions(manifest_path: Path) -> tuple[str, str]:
    """Return (maintainer_version, public_version) declared in Package.swift."""
    if not manifest_path.is_file():
        raise LockError(f"Missing manifest: {manifest_path}")
    text = manifest_path.read_text(encoding="utf-8")
    versions_by_url: dict[str, str] = {}
    for match in PACKAGE_EXACT_RE.finditer(text):
        versions_by_url[normalize_github_url(match.group("url"))] = match.group("version")

    maintainer_key = normalize_github_url(MAINTAINER_KSPLAYER_URL)
    public_key = normalize_github_url(PUBLIC_PLAYER_PINS["ksplayer"]["location"])

    maintainer_version = versions_by_url.get(maintainer_key)
    public_version = versions_by_url.get(public_key)
    if not maintainer_version:
        raise LockError(
            f"Could not find exact {MAINTAINER_KSPLAYER_URL} dependency in {manifest_path}"
        )
    if not public_version:
        raise LockError(
            f"Could not find exact {PUBLIC_PLAYER_PINS['ksplayer']['location']} dependency in {manifest_path}"
        )
    return maintainer_version, public_version


def load_lockfile(path: Path) -> dict[str, Any]:
    if not path.is_file():
        raise LockError(f"Missing lockfile: {path}")
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise LockError(f"Invalid JSON in {path}: {exc}") from exc
    if not isinstance(data, dict) or not isinstance(data.get("pins"), list):
        raise LockError(f"Unexpected Package.resolved structure in {path}")
    return data


def find_single_pin(data: dict[str, Any], identity: str, path: Path) -> dict[str, Any]:
    matches = [
        pin
        for pin in data["pins"]
        if isinstance(pin, dict) and str(pin.get("identity", "")).lower() == identity
    ]
    if len(matches) != 1:
        raise LockError(
            f"Expected exactly 1 '{identity}' pin in {path}, found {len(matches)}"
        )
    return matches[0]


def pin_summary(pin: dict[str, Any], identity: str, path: Path) -> tuple[str, str, str]:
    location = pin.get("location")
    state = pin.get("state")
    if not isinstance(location, str) or not isinstance(state, dict):
        raise LockError(f"Malformed '{identity}' pin in {path}")
    version = state.get("version")
    revision = state.get("revision")
    if not isinstance(version, str) or not version:
        raise LockError(f"'{identity}' pin in {path} must specify a tagged version")
    if not isinstance(revision, str) or not HEX_SHA_RE.match(revision):
        raise LockError(f"'{identity}' pin in {path} has invalid revision '{revision}'")
    if "branch" in state:
        raise LockError(f"'{identity}' pin in {path} must not track a branch")
    return location, version, revision


def check_maintainer_locks(repo_root: Path) -> list[str]:
    """Validate maintainer lockfiles; return a list of error messages (empty on success)."""
    errors: list[str] = []
    manifest_path = repo_root / DEPENDENCIES_MANIFEST_REL
    lock_paths = [
        repo_root / WORKSPACE_LOCK_REL,
        repo_root / DEPENDENCIES_LOCK_REL,
    ]

    try:
        maintainer_ksplayer_version, _ = parse_manifest_player_versions(manifest_path)
    except LockError as exc:
        return [str(exc)]

    expected_locations = {
        "ksplayer": normalize_github_url(MAINTAINER_KSPLAYER_URL),
        "ffmpegkit": normalize_github_url(MAINTAINER_FFMPEGKIT_URL),
    }

    observed: dict[str, list[tuple[Path, str, str, str]]] = {
        "ksplayer": [],
        "ffmpegkit": [],
    }

    for lock_path in lock_paths:
        try:
            data = load_lockfile(lock_path)
        except LockError as exc:
            errors.append(str(exc))
            continue

        for identity, expected_norm_url in expected_locations.items():
            try:
                pin = find_single_pin(data, identity, lock_path)
                location, version, revision = pin_summary(pin, identity, lock_path)
            except LockError as exc:
                errors.append(str(exc))
                continue

            if normalize_github_url(location) != expected_norm_url:
                errors.append(
                    f"{lock_path.relative_to(repo_root)}: '{identity}' must point to "
                    f"TracyPlayer ({expected_norm_url}), found '{location}'"
                )

            if identity == "ksplayer" and version != maintainer_ksplayer_version:
                errors.append(
                    f"{lock_path.relative_to(repo_root)}: 'ksplayer' version '{version}' "
                    f"does not match Package.swift exact '{maintainer_ksplayer_version}'"
                )

            observed[identity].append((lock_path, location, version, revision))

    for identity, entries in observed.items():
        if len(entries) == 2:
            (_, loc_a, ver_a, rev_a), (_, loc_b, ver_b, rev_b) = entries
            if (
                normalize_github_url(loc_a) != normalize_github_url(loc_b)
                or ver_a != ver_b
                or rev_a != rev_b
            ):
                errors.append(
                    f"Lockfile mismatch for '{identity}': "
                    f"{WORKSPACE_LOCK_REL}=({loc_a} @ {ver_a} / {rev_a}) vs "
                    f"{DEPENDENCIES_LOCK_REL}=({loc_b} @ {ver_b} / {rev_b})"
                )

    return errors


def format_lockfile_json(data: dict[str, Any]) -> str:
    return json.dumps(data, indent=2, sort_keys=True, separators=(",", " : ")) + "\n"


def prepare_fork_locks(repo_root: Path) -> list[Path]:
    """Rewrite both lockfiles to the public GPL kingslay pins."""
    manifest_path = repo_root / DEPENDENCIES_MANIFEST_REL
    _, public_ksplayer_version = parse_manifest_player_versions(manifest_path)

    pinned_public_version = PUBLIC_PLAYER_PINS["ksplayer"]["state"]["version"]
    if public_ksplayer_version != pinned_public_version:
        raise LockError(
            f"Package.swift declares public KSPlayer exact '{public_ksplayer_version}', "
            f"but prepare_fork_package_locks.py is pinned to '{pinned_public_version}'. "
            "Update PUBLIC_PLAYER_PINS with the matching commit revisions."
        )

    lock_paths = [
        repo_root / WORKSPACE_LOCK_REL,
        repo_root / DEPENDENCIES_LOCK_REL,
    ]
    updated: list[Path] = []

    for lock_path in lock_paths:
        data = load_lockfile(lock_path)
        for identity, replacement in PUBLIC_PLAYER_PINS.items():
            # Verify the target pin exists exactly once before replacing.
            find_single_pin(data, identity, lock_path)
            data["pins"] = [
                json.loads(json.dumps(replacement))
                if isinstance(pin, dict) and str(pin.get("identity", "")).lower() == identity
                else pin
                for pin in data["pins"]
            ]

        # Drop stale maintainer originHash (SwiftPM v3) so fork builds with
        # --disable-automatic-resolution do not carry a mismatched manifest hash.
        data.pop("originHash", None)

        new_content = format_lockfile_json(data)
        if lock_path.read_text(encoding="utf-8") != new_content:
            lock_path.write_text(new_content, encoding="utf-8")
            updated.append(lock_path)

    return updated


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Validate maintainer player lockfiles or rewrite them for public fork builds."
    )
    parser.add_argument(
        "--check-maintainer",
        action="store_true",
        help="Verify both Package.resolved files pin the same TracyPlayer versions matching Package.swift.",
    )
    parser.add_argument(
        "--root",
        type=Path,
        default=Path(__file__).resolve().parents[1],
        help="Repository root directory (defaults to the parent of scripts/).",
    )
    args = parser.parse_args(argv)
    repo_root = args.root.resolve()

    if args.check_maintainer:
        errors = check_maintainer_locks(repo_root)
        if errors:
            for error in errors:
                print(f"ERROR: {error}", file=sys.stderr)
            return 1
        print(
            "OK: workspace and AngelLiveDependencies Package.resolved match maintainer TracyPlayer pins."
        )
        return 0

    try:
        updated = prepare_fork_locks(repo_root)
    except LockError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    if updated:
        rel_list = ", ".join(str(p.relative_to(repo_root)) for p in updated)
        print(f"Updated fork player lockfiles: {rel_list}")
    else:
        print("Fork player lockfiles are already up to date.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
