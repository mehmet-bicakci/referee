"""Exercise the optional Mac build in a disposable, fictional archive."""
import json
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TOOLS = ROOT / "Index Tools"


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("xcrun"), "Mac build tools required")
class MacInstall(unittest.TestCase):
    def test_install_rebuild_and_upgrade(self):
        with tempfile.TemporaryDirectory() as directory:
            archive = Path(directory) / "Example archive"
            init = [sys.executable, "-B", TOOLS / "Source/build_index.py", "--root", archive]
            subprocess.run([*init, "--init", "--timezone", "UTC"], check=True)
            shutil.copyfile(ROOT / "examples/review.txt", archive / "New Reviews/example.txt")
            subprocess.run(init, check=True)
            build = ["zsh", TOOLS / "Mac App/build-app.sh", archive]
            app = archive / "referee.app"
            legacy = archive / "peer review.app"
            legacy.mkdir()
            blocked = subprocess.run(build, capture_output=True)
            self.assertNotEqual(blocked.returncode, 0)
            self.assertIn(b"peer review.app", blocked.stderr)
            self.assertFalse(app.exists())
            legacy.rmdir()
            verify = [app / "Contents/MacOS/peer-review", "--check-archive", archive]
            tools = archive / "Index Tools"
            workbook = tools / "Source/reviewer_helper.html"
            workflow = tools / "Review Workflow.json"
            expected = (workflow.read_bytes(), workbook.read_bytes())
            subprocess.run(build, check=True)
            info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            self.assertEqual(info["CFBundleShortVersionString"], "1.2")
            self.assertEqual(info["CFBundleVersion"], "3")
            assets = app / "Contents/Resources"
            for name in ("methods.js", "workspace.js", "review-plan.js", "workspace.html"):
                self.assertEqual((assets / name).read_bytes(), (TOOLS / "Mac App" / name).read_bytes())
            self.assertEqual(info["CFBundleDisplayName"], "referee")
            self.assertEqual(info["CFBundleName"], "referee")
            self.assertEqual(info["CFBundleIdentifier"], "local.peer-review-index.app")
            state = json.loads(subprocess.check_output(verify))
            self.assertEqual(sum(state[k] for k in ("open", "completed", "toConfirm")), 1)
            self.assertNotEqual(subprocess.run(build, capture_output=True).returncode, 0)
            bundled = app / "Contents/Resources/Source"
            import os
            env = dict(os.environ, PEER_REVIEW_BUNDLED="1", PYTHONDONTWRITEBYTECODE="1")
            subprocess.run([sys.executable, "-B", bundled / "build_index.py", "--root", archive],
                           check=True, env=env)
            subprocess.run(["codesign", "--verify", "--strict", app], check=True)
            self.assertEqual(state["revision"], json.loads(subprocess.check_output(verify))["revision"])
            draft = tools / "native drafts" / "fictional.json"
            draft.parent.mkdir(exist_ok=True)
            draft.write_text('{"fictional":true}')
            app.rename(archive / "previous.app")
            subprocess.run(build, check=True)
            self.assertEqual((workflow.read_bytes(), workbook.read_bytes()), expected)
            self.assertEqual(draft.read_text(), '{"fictional":true}')
            self.assertEqual(state["revision"], json.loads(subprocess.check_output(verify))["revision"])
            calendar = tools / "Peer-Review-Calendar.json"
            data = json.loads(calendar.read_text())
            data["source_revision"] = "stale"
            calendar.write_text(json.dumps(data))
            self.assertNotEqual(subprocess.run(verify).returncode, 0)
