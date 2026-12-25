"""The shared compile cache must never delete data that another worktree's build is using."""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path

_SCRIPTS_DIR = str(Path(__file__).resolve().parent.parent.parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from lutty_dev.compile_cache import CompileCache, cache_link
from lutty_dev.config import DevConfig


class TestCompileCache(unittest.TestCase):
    def test_full_cache_is_replaced_and_deleted_only_when_unused(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()

            def worktree(name: str, limit_gb: float) -> DevConfig:
                (root / name).mkdir(exist_ok=True)
                config = DevConfig(repo_root=root / name)
                config.build.compile_cache_dir = str(root / "cache")
                config.build.compile_cache_generation_gb = limit_gb
                return config

            first, second = worktree("first", 1.0), worktree("second", 0.0)
            with CompileCache(first):
                kept = cache_link(first).resolve() / "entry"
                kept.write_bytes(b"x" * 100_000)
                with CompileCache(second):
                    self.assertNotEqual(cache_link(first).resolve(), cache_link(second).resolve())
                self.assertTrue(kept.is_file())
            self.assertFalse(kept.exists())
            self.assertTrue(cache_link(second).resolve().is_dir())


if __name__ == "__main__":
    unittest.main()
