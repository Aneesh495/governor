import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


class CodeAuditTest(unittest.TestCase):
    def test_audits_real_source_directories_with_bin_like_names(self):
        audit = Path(__file__).with_name("verify_clean_code.py")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "checkout"
            (root / "tools").mkdir(parents=True)
            shutil.copy2(audit, root / "tools" / audit.name)
            for name in (
                "src/combine/matching.sml",
                "src/.git-context/rules.sml",
                "bin/generated.sml",
                ".git/ignored.md",
                "tools/__pycache__/ignored.py",
            ):
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("broken\u2014text\n", encoding="utf-8")
            run = subprocess.run(
                [sys.executable, root / "tools" / audit.name],
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(run.returncode, 1, run.stdout + run.stderr)
            self.assertIn("src/combine/matching.sml:1", run.stdout)
            self.assertIn("src/.git-context/rules.sml:1", run.stdout)
            self.assertNotIn("generated.sml", run.stdout)
            self.assertNotIn("ignored.", run.stdout)


if __name__ == "__main__":
    unittest.main()
