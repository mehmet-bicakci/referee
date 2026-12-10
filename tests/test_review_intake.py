"""Regression tests for private invitation intake using fictional records."""

from pathlib import Path
import json
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

SOURCE = Path(__file__).resolve().parents[1] / "Index Tools/Source"
sys.path.insert(0, str(SOURCE))
import build_index as builder
from review_workflow import DEFAULTS


PAPER_ID = "AERJ-2026-500101"
ACCEPTANCE = "You have accepted the invitation to review this manuscript."


class IntakeTests(unittest.TestCase):
    def setUp(self):
        scratch = TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.tools = self.root / "Index Tools"
        self.source = self.root / "New Reviews/invitation.eml"
        self.config = self.tools / "Review Workflow.json"
        builder.initialize(self.root)

    def message(self, body, path=None, subject="Invitation to review"):
        (path or self.source).write_text(
            f"Subject: {subject}\nContent-Type: text/plain; charset=utf-8\n\n"
            f"Manuscript ID: {PAPER_ID}\nTitle: Fictional paper\n{body}\n",
            encoding="utf-8",
        )

    def index(self):
        page = (self.root / "Peer-Review-Index.html").read_text(encoding="utf-8")
        return json.loads(re.search(r'<script type="application/json" id="index-data">(.*?)</script>', page, re.S)[1])

    def handoff(self):
        return json.loads((self.tools / "Peer-Review-Calendar.json").read_text())

    def rebuild(self):
        builder.build_index(self.root, None)
        return self.index()["rows"]

    def set_workflow(self, **changes):
        self.config.write_text(json.dumps(DEFAULTS | changes), encoding="utf-8")

    def rebuild_dataless(self):
        source_inode = self.source.stat().st_ino
        original = builder.fingerprint

        def without_local_content(stat):
            result = original(stat)
            if stat.st_ino == source_inode:
                result[4] |= builder.DATALESS
            return result

        with patch.object(builder, "fingerprint", side_effect=without_local_content):
            return self.rebuild()

    def check_unaccepted(self, rows):
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["id"], PAPER_ID)
        self.assertEqual(rows[0]["status"], "Materials only")
        self.assertEqual(rows[0]["workflow"]["state"], "needs_confirmation")
        calendar = self.handoff()
        self.assertEqual(calendar["open_reviews"], [])
        self.assertEqual(calendar["undated_open_reviews"], [])

    def test_invitation_is_not_acceptance_even_with_a_quote(self):
        for text in ("Please confirm availability.", "Please confirm availability.\n> " + ACCEPTANCE):
            with self.subTest(text=text):
                self.message(text)
                self.check_unaccepted(self.rebuild())

    def test_acceptance_merges_with_invitation_and_is_open_without_inventing_a_deadline(self):
        self.message("Please confirm availability.")
        self.message(ACCEPTANCE, self.source.with_name("accepted.eml"), "Review assignment accepted")
        rows = self.rebuild()
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["status"], "Assigned")
        self.assertEqual(rows[0]["workflow"]["state"], "open")
        self.assertEqual(len(rows[0]["sources"]), 2)
        self.assertEqual(self.handoff()["open_reviews"], [])
        self.assertEqual(len(self.handoff()["undated_open_reviews"]), 1)

    def test_explicit_commitment_does_not_promote_invitation_evidence(self):
        self.message("Please confirm availability.")
        self.set_workflow(records={PAPER_ID: {"state": "open", "due_date": "2026-12-09"}})
        row, = self.rebuild()
        self.assertEqual(row["status"], "Materials only")
        self.assertEqual(row["workflow"]["state"], "open")
        self.assertEqual(self.handoff()["open_reviews"][0]["due_date"], "2026-12-09")

    def test_legacy_assignment_revalidates_and_offloaded_metadata_is_retained_safely(self):
        self.message("Please confirm availability.")
        cache = self.tools / ".metadata-cache-v4.json"
        legacy_title = "Fictional title from the old cache"
        legacy = json.dumps({"version": 5, "files": {
            self.source.relative_to(self.root).as_posix(): {
                "fingerprint": builder.fingerprint(self.source.stat()),
                "metadata": {"id": PAPER_ID, "title": legacy_title, "venue": "Fictional venue",
                             "kind": "Journal", "status": "Assigned"},
            },
        }})
        cache.write_text(legacy, encoding="utf-8")
        rows = self.rebuild_dataless()
        self.check_unaccepted(rows)
        self.assertEqual(rows[0]["title"], legacy_title)
        cache.write_text(legacy, encoding="utf-8")
        rows = self.rebuild()
        self.check_unaccepted(rows)
        self.assertEqual(rows[0]["title"], "Fictional paper")

    def test_documented_acceptance_survives_unchanged_offloading(self):
        self.message(ACCEPTANCE, subject="Review assignment accepted")
        self.rebuild()
        row, = self.rebuild_dataless()
        self.assertEqual(row["status"], "Assigned")
        self.assertEqual(row["workflow"]["state"], "open")

    def test_reminder_settings_change_the_common_revision(self):
        self.message(ACCEPTANCE, subject="Review assignment accepted")
        records = {PAPER_ID: {"state": "open", "due_date": "2026-12-09"}}
        aggregate = self.tools / "Peer-Review-Status.json"

        def revision():
            self.rebuild()
            status = json.loads(aggregate.read_text())
            revision = self.index()["revision"]
            self.assertEqual(revision, status["source_revision"])
            self.assertEqual(revision, self.handoff()["source_revision"])
            return revision

        self.set_workflow(records=records, reminder_days=[14, 1], reminder_time="09:00")
        original = revision()
        self.set_workflow(records=records, reminder_days=[7, 1], reminder_time="10:00")
        changed = revision()
        self.assertNotEqual(original, changed)
        self.assertEqual(changed, revision())
        self.assertEqual(self.handoff()["reminder_days"], [7, 1])
        self.assertEqual(self.handoff()["reminder_time"], "10:00")


class InitializationTests(unittest.TestCase):
    def test_explicit_timezone_is_durable_and_does_not_replace_existing_config(self):
        with TemporaryDirectory() as directory:
            root = Path(directory) / "private archive"
            cli = [sys.executable, str(SOURCE / "build_index.py"), "--root", str(root),
                   "--pdf-helper", sys.executable]
            config = root / "Index Tools/Review Workflow.json"
            calendar = root / "Index Tools/Peer-Review-Calendar.json"
            subprocess.run([*cli, "--init", "--timezone", "America/New_York"], capture_output=True,
                           check=True, timeout=20)
            initial = config.read_bytes()
            self.assertEqual(json.loads(initial)["timezone"], "America/New_York")
            subprocess.run([*cli, "--init", "--timezone", "Europe/Berlin"], capture_output=True,
                           check=True, timeout=20)
            self.assertEqual(config.read_bytes(), initial)
            subprocess.run(cli, capture_output=True, check=True, timeout=20)
            self.assertEqual(json.loads(calendar.read_text())["timezone"], "America/New_York")
