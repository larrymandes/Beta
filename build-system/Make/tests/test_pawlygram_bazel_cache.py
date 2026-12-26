"""Regression tests for the GitHub Actions Bazel snapshot."""

import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from PawlyGramBazelCache import ENTRY_OVERHEAD, stage_cache  # noqa: E402


class SnapshotTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.original = root / "original"
        self.snapshot = root / "snapshot"
        self.marker = root / "start"
        self.marker.touch()

    def add(self, name, size):
        path = self.original / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"x" * size)
        return path

    def test_only_current_hits_and_outputs_survive(self):
        old = self.add("cas/aa/aa0", 5)
        hit = self.add("cas/ab/ab1", 6)
        for path in (old, hit):
            os.utime(path, (1000, 1000))
        hit.touch()
        self.add("ac/de/de2", 7)
        self.add("tmp/ff/ff3", 1)
        stage_cache(self.original, self.snapshot, self.marker)
        self.assertTrue(old.exists())
        self.assertFalse((self.snapshot / "cas/aa/aa0").exists())
        self.assertTrue(hit.samefile(self.snapshot / "cas/ab/ab1"))
        self.assertTrue((self.snapshot / "ac/de/de2").exists())
        self.assertFalse((self.snapshot / "tmp").exists())

    def test_budget_includes_per_file_cost_and_prefers_small_files(self):
        self.add("cas/aa/aa1", 100)
        self.add("ac/bb/bb2", 4)
        self.add("cas/cc/cc3", 6)
        stage_cache(self.original, self.snapshot, self.marker, budget=2 * ENTRY_OVERHEAD + 10)
        self.assertFalse((self.snapshot / "cas/aa/aa1").exists())
        self.assertTrue((self.snapshot / "ac/bb/bb2").exists())
        self.assertTrue((self.snapshot / "cas/cc/cc3").exists())

    def test_missing_blob_store_cannot_claim_a_cache_key(self):
        self.add("ac/ab/ab0", 1)
        with self.assertRaises(RuntimeError):
            stage_cache(self.original, self.snapshot, self.marker)
