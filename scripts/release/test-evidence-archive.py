#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later

import hashlib
import io
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest


class EvidenceArchiveTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        self.stage = self.root / "evidence"
        self.stage.mkdir()
        self.data = b"sanitized evidence\n"
        self.sums = f"{hashlib.sha256(self.data).hexdigest()}  record.txt\n".encode()
        (self.stage / "SHA256SUMS").write_bytes(self.sums)
        (self.stage / "record.txt").write_bytes(self.data)
        self.archive = self.root / "evidence.tar.xz"

    def archive_tool(self, *args, check=True):
        tool = Path(__file__).with_name("evidence-archive.py")
        return subprocess.run([sys.executable, "-I", tool, *args], check=check,
                              capture_output=True, text=True)

    def test_normalizes_actual_archive_and_checks_payload(self):
        self.archive_tool("create", self.stage, self.archive)
        result = self.archive_tool("verify", self.archive)
        self.assertIn("3 archive headers and 1 payload checksums", result.stdout)
        with tarfile.open(self.archive) as archive:
            for member in archive:
                self.assertEqual((member.uid, member.gid, member.uname, member.gname), (0, 0, "", ""))
                self.assertFalse(member.pax_headers)
            self.assertEqual(archive.extractfile("evidence/record.txt").read(), self.data)

    def test_rejects_owner_metadata_and_pax_attributes(self):
        for field, value in [("uname", "synthetic-user"),
                             ("pax_headers", {"SCHILY.xattr.com.apple.provenance": "synthetic"})]:
            with self.subTest(field=field):
                with tarfile.open(self.archive, "w:xz", format=tarfile.PAX_FORMAT) as archive:
                    root = tarfile.TarInfo("evidence")
                    root.type = tarfile.DIRTYPE
                    root.mode = 0o755
                    setattr(root, field, value)
                    archive.addfile(root)
                    for name, data in [("SHA256SUMS", self.sums), ("record.txt", self.data)]:
                        member = tarfile.TarInfo("evidence/" + name)
                        member.size = len(data)
                        archive.addfile(member, io.BytesIO(data))
                result = self.archive_tool("verify", self.archive, check=False)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("unexpected archive ownership, timestamp, or extended metadata", result.stderr)

    def test_checksum_mismatch_preserves_existing_archive(self):
        self.archive_tool("create", self.stage, self.archive)
        before = self.archive.read_bytes()
        (self.stage / "record.txt").write_text("changed after staging\n")
        result = self.archive_tool("create", self.stage, self.archive, check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("archive payload does not match SHA256SUMS", result.stderr)
        self.assertEqual(self.archive.read_bytes(), before)


if __name__ == "__main__":
    unittest.main()
