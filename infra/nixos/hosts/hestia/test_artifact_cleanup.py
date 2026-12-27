import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

from artifact_cleanup import DAY, clean


class CleanupTest(unittest.TestCase):
    def test_retention(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp).resolve()
            subprocess.run(["git", "init", "-q", repo], check=True)
            (repo / ".gitignore").write_text("artifacts/\n.godot/\n")
            now = time.time()

            def make(name, days=8):
                path = repo / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.touch()
                for item in (path, path.parent):
                    os.utime(item, (now - days * DAY,) * 2)
                return path

            trace = make("artifacts/boss-check/baseline-one/run-1/seed-1.trace")
            tracked = make("artifacts/boss-check/run-2/seed-2.trace")
            subprocess.run(["git", "-C", repo, "add", "-f", tracked], check=True)
            capture = make("captures/run-1/seed-1.trace")
            recent = make("artifacts/boss-check/run-3/seed-3.trace", 1)
            cache = make(".godot/imported/cache")
            unignored = make(".next/cache/data")
            (repo / ".godot/imported/link").symlink_to(capture)
            log = make("artifacts/demo-check/test-9/report.log", 9)
            demos = [
                make(f"artifacts/demo-check/test-{n}/Stitchback-DEMO.exe", n)
                for n in (9, 6, 5)
            ]
            clean(repo, now, set(), True)
            self.assertTrue(all(p.exists() for p in [trace, cache, *demos]))
            (repo / "project.godot").write_text('config/name="Stitchback"')
            (repo / "package.json").write_text("{}")
            clean(repo, now, set(), False)
            clean(repo, now, {repo}, True)
            self.assertTrue(all(p.exists() for p in [trace, cache, *demos]))
            clean(repo, now, set(), True)
            self.assertTrue(
                all(
                    p.exists()
                    for p in [tracked, capture, recent, unignored, log, *demos[1:]]
                )
            )
            self.assertFalse(any(p.exists() for p in [trace, cache, demos[0]]))
            clean(repo, now, set(), True)


if __name__ == "__main__":
    unittest.main()
