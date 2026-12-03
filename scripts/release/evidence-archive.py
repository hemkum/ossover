#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Write or verify a privacy-normalized tar.xz of staged, sanitized evidence."""

import argparse
import hashlib
import os
from pathlib import Path, PurePosixPath
import re
import tarfile
import tempfile


def validate_path(name):
    parts = name.split("/")
    if any(part in {"", ".", "..", ".DS_Store"} or part.startswith("._") for part in parts):
        raise ValueError("unsafe member path or Apple metadata entry")
    return PurePosixPath(name)


def verify(path):
    with tarfile.open(path, "r:xz") as archive:
        files = {}
        directories = set()
        seen = set()
        roots = set()
        sums = None
        for member in archive:
            name = validate_path(member.name)
            roots.add(name.parts[0])
            if name in seen:
                raise ValueError("duplicate archive entry")
            seen.add(name)
            if (
                member.uid != 0 or member.gid != 0 or member.uname or member.gname
                or member.mtime != 0 or member.pax_headers or archive.pax_headers
                or member.offset_data != member.offset + tarfile.BLOCKSIZE
            ):
                raise ValueError("unexpected archive ownership, timestamp, or extended metadata")
            if member.isdir() and member.mode == 0o755:
                directories.add(name)
            elif member.isreg() and member.mode == 0o644:
                with archive.extractfile(member) as content:
                    if name.name == "SHA256SUMS" and len(name.parts) == 2:
                        sums = content.read().decode("utf-8")
                    else:
                        digest = hashlib.sha256()
                        for block in iter(lambda: content.read(1024 * 1024), b""):
                            digest.update(block)
                        files[name] = digest.hexdigest()
            else:
                raise ValueError("unexpected archive member type or mode")
        if len(roots) != 1:
            raise ValueError("archive must have a single top-level directory")
        root = PurePosixPath(next(iter(roots)))
        if root not in directories or sums is None:
            raise ValueError("archive is missing its root directory or SHA256SUMS")
        expected = {}
        for line in sums.splitlines():
            digest, separator, relative_name = line.partition("  ")
            if not separator or not re.fullmatch(r"[0-9a-f]{64}", digest):
                raise ValueError("invalid SHA256SUMS entry")
            name = root / validate_path(relative_name)
            if name in expected:
                raise ValueError("duplicate SHA256SUMS entry")
            expected[name] = digest
        if not files or files != expected:
            raise ValueError("archive payload does not match SHA256SUMS")
        return len(seen), len(files)


def create(source, destination):
    if source.is_symlink() or not source.is_dir() or source.resolve() in destination.resolve().parents:
        raise ValueError("use a staging directory and an output path outside it")
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as pending:
        temporary = Path(pending.name)
    try:
        with tarfile.open(temporary, "w:xz", format=tarfile.USTAR_FORMAT) as archive:
            for path in [source, *sorted(source.rglob("*"))]:
                name = validate_path(path.relative_to(source.parent).as_posix())
                member = tarfile.TarInfo(name.as_posix())
                if path.is_symlink():
                    raise ValueError("evidence cannot contain symbolic links")
                if path.is_dir():
                    member.type = tarfile.DIRTYPE
                    member.mode = 0o755
                    archive.addfile(member)
                elif path.is_file():
                    member.mode = 0o644
                    with path.open("rb") as content:
                        member.size = os.fstat(content.fileno()).st_size
                        archive.addfile(member, content)
                else:
                    raise ValueError("evidence must consist of regular files and directories")
        counts = verify(temporary)
        temporary.chmod(0o644)
        temporary.replace(destination)
        return counts
    finally:
        temporary.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    create_parser = commands.add_parser("create")
    create_parser.add_argument("staging_directory", type=Path)
    create_parser.add_argument("archive", type=Path)
    commands.add_parser("verify").add_argument("archive", type=Path)
    args = parser.parse_args()
    try:
        members, digests = (create(args.staging_directory, args.archive) if args.command == "create"
                            else verify(args.archive))
    except (ValueError, OSError, EOFError, tarfile.TarError) as error:
        parser.exit(1, f"evidence archive: {error}\n")
    print(f"Verified {members} archive headers and {digests} payload checksums")


if __name__ == "__main__":
    main()
