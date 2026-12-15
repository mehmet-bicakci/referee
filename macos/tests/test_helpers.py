"""Integration checks with an empty archive, a fictional review and a temporary home."""
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
HELPERS = ROOT / "macos/helpers"
sys.path.insert(0, str(HELPERS))
import build_index
from review_workflow import select_native_alerts, setup_workflow


class ArchiveTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        home = Path(scratch.name).resolve()
        self.support = home / "Library/Application Support"
        self.support.mkdir(parents=True)
        self.archive = home / "Fictional Reviews"
        self.tools = self.archive / "index tools"
        self.source = self.tools / "source"
        self.source.mkdir(parents=True)
        self.marker = self.tools / "referee-3.txt"
        self.marker.write_bytes(b"referee-public-3\n")
        for name in ("index.html", "reviewer_helper.html"):
            shutil.copyfile(ROOT / "Index Tools/Source" / name, self.source / name)
        self.env = dict(os.environ, HOME=str(home), PYTHONPATH=str(self.source), PATH=str(self.source))
        self.invoke("build_index", "--init", "--timezone", "UTC")

    def invoke(self, script, *args):
        return subprocess.run(
            [sys.executable, "-I", "-B", str(HELPERS / (script + ".py")), "--root", str(self.archive), *args],
            env=self.env, cwd=self.archive, check=True, text=True, stdout=subprocess.PIPE, timeout=30
        ).stdout

    def rows(self):
        html = (self.archive / "peer-review-index.html").read_text(encoding="utf-8")
        return json.loads(re.search(r'id="index-data">(.+?)</script>', html, re.DOTALL)[1])["rows"]

    def workflow(self):
        return json.loads((self.tools / "review workflow.json").read_text(encoding="utf-8"))

    def review(self):
        folder = self.archive / "2026/example"
        folder.mkdir(parents=True)
        (folder / "review.txt").write_text(
            "Peer review entry\nTitle: Fictional study of samples\nVenue: Example Journal\n"
            "Type: Journal\nManuscript ID: DEMO-2026-8001\nStatus: Assigned\n", encoding="utf-8"
        )
        self.invoke("build_index")
        row, = self.rows()
        self.assertEqual(row["id"], "DEMO-2026-8001")
        return row

    def test_every_command_refuses_unmarked_or_linked_archives(self):
        def refused(root):
            for name, args in (("build_index", ["--init"]), ("manage_reviews", ["set-review", "--record", "demo"]),
                               ("referee_inbox", ["auto"])):
                result = subprocess.run(
                    [sys.executable, "-I", "-B", str(HELPERS / (name + ".py")), "--root", str(root), *args],
                    env=self.env, cwd=self.archive, text=True, capture_output=True, timeout=30
                )
                self.assertIn("created by Referee 3 setup", result.stdout + result.stderr)
        self.marker.unlink()
        refused(self.archive)
        self.marker.write_bytes(b"referee-public-3\nextra")
        refused(self.archive)
        self.marker.unlink()
        original = self.archive / "marker"
        original.write_bytes(b"referee-public-3\n")
        self.marker.symlink_to(original)
        refused(self.archive)
        self.marker.unlink()
        os.link(original, self.marker)
        refused(self.archive)
        self.marker.unlink()
        original.rename(self.marker)
        alias = self.archive.parent / "alias"
        alias.symlink_to(self.archive, target_is_directory=True)
        refused(alias)
        other = self.archive / "original tools"
        self.tools.rename(other)
        self.tools.symlink_to(other, target_is_directory=True)
        refused(self.archive)
        self.assertFalse((self.support / "Referee 3").exists())

    def calendar(self):
        return json.loads((self.tools / "peer-review-calendar.json").read_text(encoding="utf-8"))

    def set_deadline(self):
        row = self.review()
        edit = ["set-review", "--record", row["id"], "--state", "open",
                "--expected-state", "open", "--deadline", "2099-12-01"]
        preview = json.loads(self.invoke("manage_reviews", *edit))
        self.invoke("manage_reviews", "--apply", *edit, "--expected-version", preview["version"])

    def test_deadlines_have_no_alerts_by_default(self):
        self.assertEqual(self.workflow(), setup_workflow())
        self.set_deadline()
        calendar = self.calendar()
        self.assertEqual(calendar["reminder_days"], [])
        self.assertIsNone(calendar["reminder_time"])
        deadline, = calendar["open_reviews"]
        self.assertEqual(deadline["due_date"], "2099-12-01")
        self.assertEqual(deadline["alerts"], [])
        self.assertEqual(select_native_alerts(deadline["alerts"], datetime.now(timezone.utc)), [])

    def test_existing_schedule_survives_preview_edit_and_rebuild(self):
        plan = setup_workflow("Asia/Tokyo", "3,10", "16:30")
        settings = self.tools / "review workflow.json"
        settings.write_text(json.dumps(plan), encoding="utf-8")
        self.set_deadline()
        self.assertEqual(self.workflow(), plan | {"records": self.workflow()["records"]})
        calendar = self.calendar()
        deadline, = calendar["open_reviews"]
        self.assertEqual(deadline["timezone"], "Asia/Tokyo")
        alerts = deadline["alerts"]
        self.assertEqual([item["days_before"] for item in alerts], [10, 3])
        self.assertEqual([item["at"] for item in alerts],
                         ["2099-11-21T16:30:00+09:00", "2099-11-28T16:30:00+09:00"])
        self.assertEqual(select_native_alerts(alerts, datetime(2100, 1, 1, tzinfo=timezone.utc)), [])
        saved = settings.read_bytes()
        self.invoke("build_index", "--init", "--timezone", "UTC")
        self.invoke("build_index")
        self.assertEqual(settings.read_bytes(), saved)
        self.assertEqual(self.calendar()["open_reviews"], calendar["open_reviews"])

    def test_schedule_requires_explicit_offsets_and_time(self):
        self.assertEqual(setup_workflow("Pacific/Auckland")["reminder_days"], [])
        for days, hour in ((None, "08:00"), ("3", None), ("", "08:00"), ("-1", "08:00"),
                           ("0,5", "08:00"), ("366", "08:00"), ("1,2,3,4,5,6,7,8,9", "08:00"),
                           ("1", "24:00"), ("1", "14:60"), ("2", "9:00")):
            with self.subTest(days=days, hour=hour), self.assertRaises(ValueError):
                setup_workflow("UTC", days, hour)

    @unittest.skipUnless(sys.platform == "darwin", "macOS setup")
    def test_setup_rejects_bad_options_before_creating_a_folder(self):
        setup = ["/bin/zsh", "-f", str(ROOT / "macos/setup.sh")]
        target = self.archive.parent / "New archive"
        for args in ([], [str(target), "--timezone", "Unknown/City"],
                     [str(target), "--reminder-days", "3"], [str(target), "--reminder-time", "09:45"]):
            with self.subTest(args=args):
                result = subprocess.run([*setup, *args], env=self.env, cwd=self.archive,
                                        capture_output=True, text=True, timeout=30)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertFalse(target.exists())

    def test_initialization_and_human_revision(self):
        self.assertEqual(self.rows(), [])
        self.assertEqual(self.workflow()["timezone"], "UTC")
        row = self.review()
        edit = ["set-review", "--record", row["id"], "--state"]
        finish = [*edit, "completed", "--completed-on", "2025-01-01",
                  "--expected-state", row["workflow"]["state"]]
        preview = json.loads(self.invoke("manage_reviews", *finish))
        self.assertEqual(self.workflow()["records"], {})
        self.invoke("manage_reviews", "--apply", *finish, "--expected-version", preview["version"])
        self.invoke("manage_reviews", "--apply", *edit, "open", "--deadline", "2099-12-01")
        saved = self.workflow()
        control = saved["records"][row["key"]]
        self.assertEqual(len(control["native_rounds"]), 1)
        self.assertEqual(control["confirmation_history"][0]["completed_on"], "2025-01-01")
        self.assertEqual(self.rows()[0]["workflow"]["state"], "open")
        self.invoke("build_index", "--init", "--timezone", "Asia/Tokyo")
        self.assertEqual(saved, self.workflow())

    def test_inbox_verifies_copy_before_filing(self):
        key = self.review()["workflow"]["review_key"]
        pending = self.archive / "new reviews/supplement.csv"
        data = b"example,value\nrow,1234\n"
        pending.write_bytes(data)
        self.assertEqual(json.loads(self.invoke("referee_inbox", "auto"))["filed"], 0)
        waiting, = json.loads(self.invoke("referee_inbox", "status"))["waiting"]
        filed = json.loads(self.invoke("referee_inbox", "attach", "--file", waiting["token"],
                                       "--review", key, "--role", "supplement"))
        self.assertEqual(filed["keys"], [key])
        digest = hashlib.sha256(str(self.archive).encode()).hexdigest()
        case = self.support / "Referee 3" / digest / key
        item, = json.loads((case / "collection.json").read_text(encoding="utf-8"))["items"]
        self.assertEqual(item["role"], "supplement")
        self.assertEqual((case / (item["hash"] + ".csv")).read_bytes(), data)
        self.assertFalse(pending.exists())
        self.assertFalse((self.support / "Referee").exists())

    def test_manual_first_review_survives_rebuild(self):
        incoming = self.archive / "new reviews/manuscript.txt"
        incoming.write_text("A synthetic example with no external identifier.", encoding="utf-8")
        waiting, = json.loads(self.invoke("referee_inbox", "auto"))["waiting"]
        filed = json.loads(self.invoke("referee_inbox", "new", "--file", waiting["token"],
                                       "--role", "manuscript", "--title", "An example study",
                                       "--venue", "Example Journal"))
        self.assertEqual(filed["filed"], 1, filed)
        self.invoke("build_index")
        row, = self.rows()
        self.assertEqual(row["title"], "An example study")
        self.assertEqual(row["workflow"]["review_key"], filed["keys"][0])
        self.assertEqual(row["workflow"]["state"], "needs_confirmation")

    def test_invitation_is_not_a_confirmed_assignment(self):
        (self.archive / "new reviews/invite.eml").write_text(
            "Subject: Review invitation\nContent-Type: text/plain\n\nWe invite you to review.\n",
            encoding="utf-8"
        )
        self.invoke("build_index")
        row, = self.rows()
        self.assertTrue(row["invited"])
        self.assertEqual(row["status"], "Materials only")
        self.assertEqual(row["workflow"]["state"], "needs_confirmation")

    def test_archive_code_is_ignored_and_pdf_reader_is_optional(self):
        (self.source / "review_workflow.py").write_text("raise RuntimeError('wrong import')\n")
        for path in (self.tools / ".peer-review-pdf", self.source / "peer-review-pdf", self.source / "pdftotext"):
            path.write_text("#!/bin/sh\nprintf called > called\n")
            path.chmod(0o700)
        pdf = self.archive / "new reviews/example.pdf"
        pdf.write_bytes(b"%PDF-1.7\n%%EOF\n")
        self.invoke("build_index")
        self.assertFalse((self.archive / "called").exists())
        with patch.object(Path, "is_file", return_value=False):
            self.assertIsNone(build_index.pdf_reader(self.archive))
        docs, _ = build_index.read_entries(self.archive, None, self.tools / "empty-cache.json")
        self.assertEqual(docs["new reviews/example.pdf"]["problem"], "PDF reader unavailable")


if __name__ == "__main__":
    unittest.main()
