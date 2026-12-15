"""Synthetic lifecycle/calendar regressions; never load real peer-review material."""

from copy import deepcopy
from datetime import datetime
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from zoneinfo import ZoneInfo

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Index Tools/Source"
sys.path.insert(0, str(SOURCE))
import review_workflow as workflow

spec = importlib.util.spec_from_file_location("workflow_builder", SOURCE / "build_index.py")
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)


def row(key, status="Materials only"):
    return {"key": key, "id": key, "title": "PRIVATE_SYNTHETIC_TITLE", "status": status,
            "sources": [{"path": "PRIVATE_SYNTHETIC_SOURCE.pdf"}]}


class LifecycleTests(unittest.TestCase):
    def setUp(self):
        self.rows = [row("EXAMPLE-26-001"), row("EXAMPLE-26-002", "Assigned"),
                     row("EXAMPLE-26-003", "Submitted (verified)")]
        self.at = "2026-11-30T11:00:00+01:00"

    def confirm(self, rows=None, current=None):
        return workflow.confirm_all_except(rows or self.rows, current or workflow.DEFAULTS,
                                           "EXAMPLE-26-002", "2026-12-09", self.at, 3)

    def test_confirmation_changes_lifecycle_without_promoting_evidence(self):
        control = self.confirm()
        applied, _ = workflow.apply_workflow(self.rows, control)
        self.assertEqual([r["status"] for r in applied], [r["status"] for r in self.rows])
        self.assertEqual(workflow.workflow_summary(applied), {
            "completed": 2, "open": 1, "needs_confirmation": 0, "user_confirmed_completed": 2})
        self.assertIsNone(applied[0]["workflow"]["confirmation"]["completed_on"])
        self.assertEqual(applied[1]["workflow"]["due_date"], "2026-12-09")
        self.assertIsNone(applied[1]["workflow"]["deadline_time"])
        self.assertNotIn("workflow", self.rows[0])

    def test_future_intake_is_not_bulk_confirmed(self):
        control = self.confirm()
        applied, _ = workflow.apply_workflow(self.rows + [row("NEW-27-001")], control)
        self.assertEqual(applied[-1]["workflow"]["state"], "needs_confirmation")
        self.assertNotIn("NEW-27-001", control["records"])

    def test_bulk_aborts_on_count_unique_key_or_open_id_mismatch(self):
        with self.assertRaises(ValueError): self.confirm(self.rows[:-1])
        with self.assertRaises(ValueError): self.confirm([self.rows[0], self.rows[0], self.rows[1]])
        with self.assertRaises(ValueError): workflow.confirm_all_except(self.rows, workflow.DEFAULTS, "missing", "2026-12-09", self.at, 3)

    def test_reconfirmation_preserves_known_completion_date_and_history(self):
        config = self.confirm()
        old = config["records"]["EXAMPLE-26-001"]["confirmation"]
        old["completed_on"] = "2026-09-20"
        old["confirmed_at"] = "2026-09-20T14:00:00+02:00"
        changed = self.confirm(current=config)
        self.assertEqual(changed["records"]["EXAMPLE-26-001"]["confirmation"]["completed_on"], "2026-09-20")
        self.assertEqual(changed["records"]["EXAMPLE-26-001"]["confirmation_history"], [old])

    def test_repeating_same_frozen_confirmation_is_idempotent(self):
        config = self.confirm()
        self.assertEqual(self.confirm(current=config), config)

    def test_equal_count_replacement_changes_snapshot_token(self):
        replaced = self.rows[:-1] + [row("NEW-26-100")]
        self.assertEqual(len(replaced), len(self.rows))
        self.assertNotEqual(workflow.snapshot_token(replaced), workflow.snapshot_token(self.rows))

    def test_invalid_confirmation_or_deadline_is_rejected(self):
        config = self.confirm()
        config["records"]["EXAMPLE-26-001"]["confirmation"]["basis"] = "document_verified"
        with self.assertRaises(ValueError): workflow.validate_workflow(config)
        config = self.confirm()
        config["records"]["EXAMPLE-26-002"]["due_date"] = "2026-02-31"
        with self.assertRaises(ValueError): workflow.validate_workflow(config)


class DecisionPreviewTests(unittest.TestCase):
    def test_native_preview_rejects_stale_or_changed_edits(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            builder.initialize(root)
            (root / "New Reviews/review.txt").write_bytes((ROOT / "examples/review.txt").read_bytes())
            builder.build_index(root, None)
            config = root / "Index Tools/Review Workflow.json"
            original = config.read_bytes()
            status = json.loads((root / "Index Tools/Peer-Review-Status.json").read_text())
            command = [sys.executable, "-B", str(SOURCE / "manage_reviews.py"), "--root", directory]
            change = ["set-review", "--record", "EXAMPLE-2025-1001", "--state", "open",
                      "--expected-state", "completed", "--expected-revision", status["source_revision"],
                      "--deadline", "2027-01-02"]
            result = subprocess.run(command + change, check=True, capture_output=True)
            preview = json.loads(result.stdout)
            self.assertEqual(preview["result"], "preview")
            self.assertEqual(config.read_bytes(), original)
            token = ["--expected-version", preview["version"]]

            def reject(args, reason):
                before = config.read_bytes()
                attempt = subprocess.run(command + ["--apply"] + args, capture_output=True, text=True)
                self.assertNotEqual(attempt.returncode, 0)
                self.assertIn(reason, attempt.stderr)
                self.assertEqual(config.read_bytes(), before)

            reject(change, "require --expected-version")
            reject(change[:-1] + ["2027-02-02"] + token, "differs from the preview")
            reject(change + ["--expected-state", "open"] + token, "review state changed")
            reject(change + ["--expected-revision", "stale"] + token, "index revision changed")
            config.write_bytes(original + b" ")
            reject(change + token, "differs from the preview")
            config.write_bytes(original)
            saved = subprocess.run(command + ["--apply"] + change + token, capture_output=True, check=True)
            self.assertEqual(json.loads(saved.stdout)["result"], "saved, verified and rebuilt")
            self.assertEqual(next(iter(json.loads(config.read_text())["records"].values()))["due_date"], "2027-01-02")
            reject(change + token, "index revision changed")


class CalendarTests(unittest.TestCase):
    def test_reminders_are_opt_in_and_require_a_time(self):
        config = workflow.validate_workflow({"version": 1})
        self.assertEqual(config["reminder_days"], [])
        self.assertIsNone(config["reminder_time"])
        self.assertEqual(workflow.reminder_plan("2027-01-21", "UTC", [], None), [])
        with self.assertRaises(ValueError):
            workflow.validate_workflow({"version": 1, "reminder_days": [3]})

    def test_expired_two_week_reminder_is_not_replayed(self):
        plan = workflow.reminder_plan("2026-12-09", "Europe/Paris", [14,7,2,1], "09:00",
                                      now=datetime.fromisoformat("2026-11-30T11:00:00+01:00"))
        self.assertEqual([p["days_before"] for p in plan], [7,2,1])
        self.assertEqual([p["minutes_before"] for p in plan], [9540,2340,900])
        self.assertTrue(all("T09:00:00+01:00" in p["at"] for p in plan))

    def test_dst_preserves_local_reminder_time(self):
        for due, expected in [("2027-03-29", 2280), ("2027-11-01", 2400)]:
            plan = workflow.reminder_plan(due, "Europe/Paris", [2], "09:00")
            self.assertEqual(plan[0]["minutes_before"], expected)
            self.assertIn("T09:00:00", plan[0]["at"])

    def test_native_alert_capacity_rolls_next_and_final(self):
        alerts = workflow.reminder_plan("2026-12-09", "Europe/Paris", [14,7,2,1], "09:00")
        selected = workflow.select_native_alerts(alerts, datetime.fromisoformat("2026-11-30T11:00:00+01:00"))
        self.assertEqual([a["days_before"] for a in selected], [7,1])
        selected = workflow.select_native_alerts(alerts, datetime.fromisoformat("2026-12-03T08:00:00+01:00"))
        self.assertEqual([a["days_before"] for a in selected], [2,1])
        self.assertEqual(workflow.select_native_alerts(alerts, datetime.fromisoformat("2026-12-10T08:00:00+01:00")), [])

    def test_handoff_has_no_confidential_source_fields(self):
        raw = [row("SECRET-26-001", "Assigned"),row("SECRET-26-002")]
        config = workflow.confirm_all_except(raw, workflow.DEFAULTS, "SECRET-26-001", "2026-12-09", "2026-11-30T11:00:00+01:00",2)
        rows, config = workflow.apply_workflow(raw, config)
        payload = workflow.calendar_payload(rows,config,"revision")
        text = json.dumps(payload)
        for secret in ["SECRET-26", "PRIVATE_SYNTHETIC_TITLE", "PRIVATE_SYNTHETIC_SOURCE", "scope"]:
            self.assertNotIn(secret,text)
        self.assertEqual(len(payload["open_reviews"]),1)
        self.assertEqual(payload["open_reviews"][0]["alerts"], [])
        self.assertIsNone(payload["open_reviews"][0]["deadline_time"])

    def test_reschedule_reuses_identity_and_completion_moves_to_closed(self):
        raw = [row("EXAMPLE-26-001", "Assigned")]
        config = workflow.confirm_all_except(raw,workflow.DEFAULTS,"EXAMPLE-26-001","2026-12-09","2026-11-30T11:00:00+01:00",1)
        config.update(reminder_days=[3], reminder_time="08:30")
        rows, config = workflow.apply_workflow(raw,config)
        first=workflow.calendar_payload(rows,config,"rev1")["open_reviews"][0]
        config["records"][raw[0]["key"]]["due_date"]="2026-12-16"
        rows, config=workflow.apply_workflow(raw,config)
        second=workflow.calendar_payload(rows,config,"rev2")["open_reviews"][0]
        self.assertEqual(first["deadline_uid"],second["deadline_uid"])
        self.assertNotEqual(first["alerts"],second["alerts"])
        config["records"][raw[0]["key"]] |= {"state":"completed","confirmation":{"basis":"user_confirmed","confirmed_at":"2026-12-07T10:00:00+01:00"}}
        rows, config=workflow.apply_workflow(raw,config)
        final=workflow.calendar_payload(rows,config,"rev3")
        self.assertFalse(final["open_reviews"])
        self.assertEqual(final["closed_reviews"][0]["review_key"],first["review_key"])
        self.assertNotIn("alerts",final["closed_reviews"][0])

    def test_generation_receipt_stable_same_day_and_refreshes_next_day(self):
        first=workflow.snapshot_document({"version":1,"open_reviews":[]},{},"2026-11-30T08:00:00+01:00")
        self.assertEqual(workflow.snapshot_document({"version":1,"open_reviews":[]},first,"2026-11-30T09:00:00+01:00"),first)
        later=workflow.snapshot_document({"version":1,"open_reviews":[]},first,"2026-12-01T00:00:01+01:00")
        self.assertEqual(first["revision"],later["revision"])
        self.assertNotEqual(first["generated_at"],later["generated_at"])


class IntegrationTests(unittest.TestCase):
    def test_external_archive_assets_and_shared_revision(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory)
            builder.initialize(root)
            self.assertTrue((root/"Index Tools/Source/reviewer_helper.html").exists())
            self.assertTrue((root/"Index Tools/Reviewer-Methodological-Guide.md").exists())
            (root/"New Reviews/review.txt").write_text("Peer Review Entry\nTitle: fictional title\nVenue: fictional venue\nManuscript ID: SAMPLE-26-101\nStatus: Assigned\n")
            builder.build_index(root,None,ZoneInfo("Europe/Paris"))
            aggregate=json.loads((root/"Index Tools/Peer-Review-Status.json").read_text())
            calendar=json.loads((root/"Index Tools/Peer-Review-Calendar.json").read_text())
            self.assertEqual(aggregate["version"],2)
            self.assertEqual(aggregate["source_revision"],calendar["source_revision"])
            self.assertEqual(aggregate["workflow"]["open"],1)
            self.assertEqual(len(calendar["undated_open_reviews"]),1)

    def test_invalid_workflow_cannot_replace_existing_index_or_aggregate(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory);builder.initialize(root)
            index=root/"Peer-Review-Index.html";aggregate=root/"Index Tools/Peer-Review-Status.json"
            index.write_text("prior index");aggregate.write_text("prior aggregate")
            (root/"Index Tools/Review Workflow.json").write_text('{"version":99}')
            with self.assertRaises(ValueError):builder.build_index(root,None)
            self.assertEqual(index.read_text(),"prior index")
            self.assertEqual(aggregate.read_text(),"prior aggregate")


if __name__=="__main__":unittest.main()
