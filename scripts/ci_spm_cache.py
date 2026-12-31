#!/usr/bin/env python3
"""Authenticated, bounded SwiftPM cache for trusted CI builds.

v1 stores magic | salt | HMAC | openssl enc payload (Salted__ | salt | CBC).
Only the ciphertext file is passed to actions/cache for private dependencies.
The shared cache contains bare Git mirrors and binary downloads.
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import hmac
import os
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import zlib
from contextlib import contextmanager
from itertools import chain
from pathlib import Path, PurePosixPath
from typing import BinaryIO, Iterator

MAGIC = b"ALSPM\x01"
SALT_SIZE = 16
TAG_SIZE = 32
KDF_ROUNDS = 600_000
OPENSSL_ROUNDS = 10_000
CHUNK = 1024 * 1024
MAX_BYTES = 4 * 1024**3
MAX_MEMBERS = 100_000
ROOTS = ("repositories", "artifacts")
FORBIDDEN = {".netrc", "ffmpegkit_git_credentials", ".git-credentials", "deriveddata", ".build"}
CREDENTIAL = re.compile(
    rb"(?:https?|ssh|git)://[^\s/@]+@|https?://\S+[?#]|^\s*(?:extraheader|helper)\s*=", re.I
)


class InvalidCache(ValueError):
    """Do not include paths, Git configuration or rejected content in diagnostics."""


def _keys(token: bytes, salt: bytes) -> tuple[bytes, bytes]:
    material = hashlib.pbkdf2_hmac("sha256", token, salt, KDF_ROUNDS, dklen=64)
    enc_key, mac_key = material[:32], material[32:]
    # enc -pass reads a line, so use an ASCII representation with no embedded LF.
    return enc_key.hex().encode("ascii"), mac_key


@contextmanager
def _openssl(cipher: BinaryIO, password: bytes, *, decrypt: bool) -> Iterator[BinaryIO]:
    # A separate anonymous pipe keeps both the token and key out of argv and
    # the child environment. stdin/stdout carry only the archive stream.
    reader, writer = os.pipe()
    with os.fdopen(reader, "rb"):
        with os.fdopen(writer, "wb") as key_output:
            key_output.write(password + b"\n")
        process = subprocess.Popen(
            [
                "/usr/bin/openssl", "enc", "-aes-256-cbc", "-d" if decrypt else "-e",
                "-salt", "-pbkdf2", "-md", "sha256", "-iter", str(OPENSSL_ROUNDS),
                "-pass", f"fd:{reader}",
            ],
            pass_fds=(reader,),
            env={},
            stdin=cipher if decrypt else subprocess.PIPE,
            stdout=subprocess.PIPE if decrypt else cipher,
            stderr=subprocess.DEVNULL,
        )
    with process:
        with (process.stdout if decrypt else process.stdin) as stream:
            yield stream
        if process.wait() != 0:
            raise InvalidCache


def _tag(
    payload: BinaryIO, salt: bytes, password: bytes, mac_key: bytes,
    snapshot: BinaryIO | None = None,
) -> bytes:
    # OpenSSL derives the AES key (32 bytes) and IV (16 bytes) from its own
    # random salt. Bind the actual IV as well as both salts and all ciphertext.
    prefix = payload.read(16)
    if len(prefix) != 16 or not prefix.startswith(b"Salted__"):
        raise InvalidCache
    iv = hashlib.pbkdf2_hmac("sha256", password, prefix[8:], OPENSSL_ROUNDS, dklen=48)[32:]
    mac = hmac.new(mac_key, MAGIC + salt + iv, "sha256")
    for block in chain((prefix,), iter(lambda: payload.read(CHUNK), b"")):
        mac.update(block)
        if snapshot is not None:
            snapshot.write(block)
    return mac.digest()


def _validate_path(name: str) -> PurePosixPath:
    path = PurePosixPath(name)
    if (
        not path.parts or path.parts[0] not in ROOTS or ".." in path.parts
        or str(path) != name or "\\" in name or "\0" in name
        or any(part.casefold() in FORBIDDEN for part in path.parts)
    ):
        raise InvalidCache
    return path


def _scan_file(path: Path, token: bytes) -> None:
    # Inspect multi-gigabyte packfiles in bounded chunks, including tokens
    # spanning a read boundary. Reject other credentials in Git metadata too.
    with path.open("rb") as source:
        tail = b""
        while block := source.read(CHUNK):
            data = tail + block
            if token in data:
                raise InvalidCache
            tail = data[-len(token):]
        if path.name.casefold() in {"config", ".gitmodules", "fetch_head"}:
            source.seek(0)
            if any(CREDENTIAL.search(line) for line in source):
                raise InvalidCache


def _members(cache_dir: Path, token: bytes) -> list[Path]:
    if cache_dir.is_symlink() or not (cache_dir / "repositories").is_dir():
        raise InvalidCache
    total = 0
    members = []
    for root in ROOTS:
        folder = cache_dir / root
        if not folder.exists() and not folder.is_symlink():
            continue
        for path in chain((folder,), folder.rglob("*")):
            relative = path.relative_to(cache_dir)
            _validate_path(relative.as_posix())
            info = path.lstat()
            if token in os.fsencode(relative) or len(members) >= MAX_MEMBERS:
                raise InvalidCache
            if stat.S_ISREG(info.st_mode):
                total += info.st_size
                if total > MAX_BYTES or info.st_nlink != 1:
                    raise InvalidCache
                _scan_file(path, token)
            elif not stat.S_ISDIR(info.st_mode):
                raise InvalidCache
            members.append(relative)
    if not total:
        raise InvalidCache
    return members


def save(cache_dir: Path, archive: Path, token: bytes) -> None:
    members = _members(cache_dir, token)
    salt = os.urandom(SALT_SIZE)
    password, mac_key = _keys(token, salt)
    # Stream gzip into enc. Only publish the complete authenticated file.
    with tempfile.TemporaryDirectory(dir=archive.parent) as tmp:
        pending = Path(tmp) / "pending"
        with pending.open("w+b", buffering=0) as cipher:
            cipher.write(MAGIC + salt + bytes(TAG_SIZE))
            payload_start = cipher.tell()
            with _openssl(cipher, password, decrypt=False) as stream:
                with gzip.GzipFile(fileobj=stream, mode="wb", compresslevel=1) as compressed:
                    with tarfile.open(fileobj=compressed, mode="w|", bufsize=CHUNK) as tar:
                        for relative in members:
                            tar.add(cache_dir / relative, arcname=str(relative), recursive=False)
            if cipher.tell() > MAX_BYTES:
                raise InvalidCache
            cipher.seek(payload_start)
            tag = _tag(cipher, salt, password, mac_key)
            cipher.seek(payload_start - TAG_SIZE)
            cipher.write(tag)
        pending.replace(archive)


def _extract(stream: BinaryIO, stage: Path) -> None:
    # Materialize only ordinary files and directories in a new private tree.
    # Git mirrors need no links. Reject both link types (including link chains),
    # devices and duplicate files without ever calling extract/extractall.
    total = 0
    directories = {}
    with gzip.GzipFile(fileobj=stream, mode="rb") as compressed:
        with tarfile.open(fileobj=compressed, mode="r|", bufsize=CHUNK) as tar:
            for index, member in enumerate(tar):
                target = stage / _validate_path(member.name)
                total += member.size
                if index >= MAX_MEMBERS or member.size < 0 or total > MAX_BYTES:
                    raise InvalidCache
                if member.isdir():
                    target.mkdir(parents=True, exist_ok=True)
                    directories[target] = member.mode & 0o777
                elif member.type in (tarfile.REGTYPE, tarfile.AREGTYPE):
                    target.parent.mkdir(parents=True, exist_ok=True)
                    with tar.extractfile(member) as source, target.open("xb") as dest:
                        shutil.copyfileobj(source, dest, CHUNK)
                    target.chmod(member.mode & 0o777)
                else:
                    raise InvalidCache
        # Consume any tar padding and check the gzip trailer before publishing.
        padding = compressed.read(tarfile.RECORDSIZE + 1)
        if len(padding) > tarfile.RECORDSIZE or padding.strip(b"\0"):
            raise InvalidCache
    if not total or not (stage / "repositories").is_dir():
        raise InvalidCache
    for directory, mode in reversed(directories.items()):
        directory.chmod(mode)


def restore(cache_dir: Path, archive: Path, token: bytes) -> bool:
    if not archive.exists() and not archive.is_symlink():
        return False
    try:
        info = archive.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_size > MAX_BYTES:
            raise InvalidCache
        # Authenticate a private snapshot so a change to the restored file
        # cannot substitute different ciphertext after verification.
        with tempfile.TemporaryFile(dir=archive.parent) as snapshot:
            with archive.open("rb") as cipher:
                if cipher.read(len(MAGIC)) != MAGIC:
                    raise InvalidCache
                salt = cipher.read(SALT_SIZE)
                expected = cipher.read(TAG_SIZE)
                password, mac_key = _keys(token, salt)
                actual = _tag(cipher, salt, password, mac_key, snapshot)
                if not hmac.compare_digest(actual, expected):
                    raise InvalidCache
            archive.unlink()
            snapshot.seek(0)
            with tempfile.TemporaryDirectory(dir=cache_dir.parent) as tmp:
                stage = Path(tmp)
                with _openssl(snapshot, password, decrypt=True) as stream:
                    _extract(stream, stage)
                stage.rename(cache_dir)
        return True
    except (ValueError, OSError, EOFError, tarfile.TarError, zlib.error):
        if not archive.is_dir() or archive.is_symlink():
            archive.unlink(missing_ok=True)
        print("::warning::SwiftPM cache rejected. Resolving dependencies from source.")
        return False


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("restore", "save"))
    parser.add_argument("--cache-dir", required=True, type=Path)
    parser.add_argument("--archive", required=True, type=Path)
    args = parser.parse_args()
    token = os.environ.pop("FFMPEGKIT_TOKEN", "").encode()
    if not token:
        print("::error::Missing Actions secret FFMPEGKIT_TOKEN", file=sys.stderr)
        return 1
    if args.operation == "restore":
        hit = restore(args.cache_dir, args.archive, token)
        result = f"cache_hit={str(hit).lower()}"
        print(result)
        if output := os.getenv("GITHUB_OUTPUT"):
            with open(output, "a", encoding="utf-8") as dest:
                print(result, file=dest)
    else:
        try:
            save(args.cache_dir, args.archive, token)
        except (InvalidCache, OSError, tarfile.TarError):
            print("::error::Cannot safely package SwiftPM cache.", file=sys.stderr)
            return 1
        print(f"Encrypted SwiftPM cache size: {args.archive.stat().st_size} bytes")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
