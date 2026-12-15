"""Synthetic regressions. Run from the archive or set PEER_REVIEW_TEST_SOURCE."""

import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


TEST_DIR = Path(__file__).resolve().parent
SOURCE = Path(os.environ.get(
    "PEER_REVIEW_TEST_SOURCE", Path.cwd() / "Index Tools/Source/build_index.py"
))
spec = importlib.util.spec_from_file_location("test_subject_build_index", SOURCE)
builder = importlib.util.module_from_spec(spec)
exec(compile(SOURCE.read_bytes(), str(SOURCE), "exec"), builder.__dict__)


class EvidenceTests(unittest.TestCase):
    def inspect(self, filename, *lines):
        return builder.inspect(Path(filename), lines, "")

    def test_review_confirmation_carries_the_review_date(self):
        metadata = self.inspect(
            "receipt.eml",
            "Thank you for submitting your peer review",
            "Manuscript ID: SAMPLE-26-013",
            "Review submitted on: 08-Nov-2026",
        )
        self.assertEqual(metadata["id"], "SAMPLE-26-013")
        self.assertEqual(metadata["status"], "Submitted (verified)")
        self.assertEqual(metadata["date"], "2026-11-08")

    def test_portal_requires_an_actual_return_date(self):
        name = "Personal — ScholarOne Manuscripts.pdf"
        fields = ("Manuscript ID: SAMPLE-26-013", "Date Review Returned:")
        self.assertNotEqual(self.inspect(name, *fields).get("status"), "Submitted (verified)")
        metadata = self.inspect(name, *fields, "Nov 8, 2026")
        self.assertEqual(metadata["status"], "Submitted (verified)")
        self.assertEqual(metadata["date"], "2026-11-08")

    def test_author_submission_does_not_verify_review_service(self):
        metadata = self.inspect(
            "author-receipt.eml",
            "Thank you for submitting your manuscript",
            "Manuscript ID: SAMPLE-26-013",
            "Date submitted: 2026-11-07",
        )
        self.assertNotEqual(metadata.get("status"), "Submitted (verified)")
        self.assertFalse(metadata.get("date"))

    def test_declared_submission_remains_self_reported(self):
        metadata = self.inspect(
            "review.txt", "Peer Review Entry", "Title: Synthetic review entry",
            "Venue: Journal of Synthetic Samples", "Status: Submitted",
            "Date submitted: 2026-11-08",
            "Thank you for submitting your review",
        )
        self.assertEqual(metadata["status"], "Submitted (reported)")

    def test_venue_requires_source_evidence(self):
        fields = ("Peer Review Entry", "Title: Fictional study", "Manuscript ID: DEMO-2026-9999", "Status: Assigned")
        self.assertFalse(self.inspect("review.txt", *fields).get("venue"))
        self.assertEqual(self.inspect("review.txt", *fields, "Venue: Fictional Journal")["venue"], "Fictional Journal")

    def test_blank_entry_sheet_creates_no_record(self):
        metadata = self.inspect(
            "review.txt", "Peer Review Entry", "Title:", "Venue:", "Status:"
        )
        rows, shared = builder.assemble({"New Reviews/Sample/review.txt": metadata}, {})
        self.assertEqual((rows, shared), ([], []))


class DeduplicationTests(unittest.TestCase):
    def test_editions_and_receipt_merge_by_manuscript_id(self):
        paths = {
            "2025/Sample journal/SAMPLE-25-018.R1.pdf": {
                "venue": "Journal of Synthetic Samples", "title": "Synthetic evidence",
            },
            "2025/Sample journal/SAMPLE-25-018.R2.pdf": {
                "venue": "Journal of Synthetic Samples", "title": "Synthetic evidence",
                "status": "Review recorded", "date": "2025-11-02",
            },
            "New Reviews/Sample journal/current receipt.eml": {
                "id": "SAMPLE-25-018", "status": "Submitted (verified)", "date": "2026-03-05",
            },
        }
        for rel, metadata in paths.items():
            metadata.setdefault("id", builder.canonical_id(Path(rel).stem))
        rows, shared = builder.assemble(paths, {})
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["id"], "SAMPLE-25-018")
        self.assertEqual(rows[0]["status"], "Submitted (verified)")
        self.assertEqual(rows[0]["dates"], ["2026-03-05", "2025-11-02"])
        self.assertEqual(rows[0]["year"], 2025)
        self.assertTrue(rows[0]["inbox"])
        self.assertEqual(len(rows[0]["sources"]), 3)
        self.assertFalse(shared)

    def test_numeric_ids_do_not_merge_across_venues(self):
        rows, _ = builder.assemble({
            "2026/Outlet A/paper.pdf": {"id": "12001", "venue": "Example Journal A"},
            "2026/Outlet A/receipt.eml": {"id": "12001", "status": "Submitted (verified)"},
            "2026/Outlet B/paper.pdf": {"id": "12001", "venue": "Example Journal B"},
        }, {})
        by_venue = {row["venue"]: row for row in rows}
        self.assertEqual(set(by_venue), {"Example Journal A", "Example Journal B"})
        self.assertEqual(len({row["key"] for row in rows}), 2)
        self.assertEqual(by_venue["Example Journal A"]["status"], "Submitted (verified)")
        self.assertEqual(by_venue["Example Journal B"]["status"], "Materials only")

    def test_unidentified_supplement_with_multiple_papers_is_shared(self):
        paths = {
            "2026/Synthetic meeting/a.pdf": {"id": "AERA 2026 · 1234567"},
            "2026/Synthetic meeting/b.pdf": {"id": "AERA 2026 · 2345678"},
            "2026/Synthetic meeting/notes.txt": {"title": "Generic conference notes"},
        }
        rows, shared = builder.assemble(paths, {})
        self.assertEqual(len(rows), 2)
        self.assertEqual([source["path"] for source in shared],
                         ["2026/Synthetic meeting/notes.txt"])
        self.assertTrue(all(len(row["sources"]) == 1 for row in rows))


class FilesystemTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="synthetic-archive-", dir=TEST_DIR)
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.tools = self.root / builder.TOOLS
        (self.tools / "Source").mkdir(parents=True)
        self.inbox = self.root / builder.INBOX
        self.inbox.mkdir()
        self.cache_path = self.tools / "fixture-cache.json"
        self.helper = "/synthetic/test/unused-pdf-helper"

    def source(self, filename, text=""):
        path = self.inbox / filename
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        return path

    def set_cache(self, source, fingerprint, metadata):
        rel = source.relative_to(self.root).as_posix()
        cache = {
            "version": builder.CACHE_VERSION,
            "files": {rel: {"fingerprint": fingerprint, "metadata": metadata}},
        }
        self.cache_path.write_text(json.dumps(cache), encoding="utf-8")
        return rel

    def test_icloud_offloading_keeps_matching_metadata_then_removal_evicts_it(self):
        source = self.source("receipt.txt")
        saved_identity = [11, 22, 33, 44, 0]
        rel = self.set_cache(source, saved_identity, {
            "id": "SAMPLE-26-013", "title": "Synthetic review title",
            "status": "Submitted (verified)", "date": "2026-11-08",
        })
        i_cloud = [11, 22, 33, 45, builder.DATALESS]
        with patch.object(builder, "fingerprint", return_value=i_cloud), \
             patch.object(builder, "read_text", side_effect=AssertionError("Unexpected cloud fetch")):
            docs, cache = builder.read_entries(self.root, self.helper, self.cache_path)
        self.assertTrue(docs[rel]["retained"])
        self.assertEqual(docs[rel]["date"], "2026-11-08")
        self.assertEqual(docs[rel]["status"], "Submitted (verified)")
        self.assertIn(rel, cache["files"])

        source.unlink()
        docs, cache = builder.read_entries(self.root, self.helper, self.cache_path)
        self.assertNotIn(rel, docs)
        self.assertNotIn(rel, cache["files"])

    def test_icloud_changed_content_does_not_inherit_old_evidence(self):
        source = self.source("receipt.txt")
        rel = self.set_cache(source, [11, 22, 33, 44, 0], {
            "status": "Submitted (verified)", "date": "2026-11-08",
        })
        changed = [11, 25, 50, 60, builder.DATALESS]
        with patch.object(builder, "fingerprint", return_value=changed):
            docs, cache = builder.read_entries(self.root, self.helper, self.cache_path)
        self.assertNotEqual(docs[rel].get("status"), "Submitted (verified)")
        self.assertFalse(docs[rel].get("retained"))
        self.assertNotIn(rel, cache["files"])

    def test_text_read_failure_keeps_other_files_available(self):
        bad = self.source("bad.txt")
        good = self.source("good.txt", "Peer Review Entry\nTitle: Synthetic entry")
        original = builder.read_text

        def read(path):
            if path == bad:
                raise OSError("Synthetic provider timeout")
            return original(path)

        with patch.object(builder, "read_text", side_effect=read):
            docs, _ = builder.read_entries(self.root, self.helper, self.cache_path)
        self.assertTrue(docs[bad.relative_to(self.root).as_posix()]["problem"])
        self.assertEqual(docs[good.relative_to(self.root).as_posix()]["title"], "Synthetic entry")

    def test_incomplete_copy_waits_for_stable_signature(self):
        signatures = ([("sample", 10)], [("sample", 20)],
                      [("sample", 20)], [("sample", 20)])
        with patch.object(builder, "archive_signature", side_effect=signatures), \
             patch.object(builder.time, "sleep", return_value=None), \
             patch.object(builder, "build_index", side_effect=KeyboardInterrupt) as rebuild:
            with self.assertRaises(KeyboardInterrupt):
                builder.watch(self.root, self.helper)
        rebuild.assert_called_once_with(self.root, self.helper, None)

    def test_handoff_is_aggregate_only_and_unchanged_build_is_idempotent(self):
        title = "PRIVATE_SYNTHETIC <review>"
        filename = "PRIVATE_SYNTHETIC_REPORT.txt"
        manuscript_id = "SECRET-26-991"
        track = self.tools / "Peer-Review-Status.json"
        self.source(filename, "\n".join((
            "Peer Review Entry", "Title: " + title, "Venue: Private Example Journal",
            "Manuscript ID: " + manuscript_id, "Status: Submitted", "Review date: 2026-11-08",
        )))
        (self.tools / "Source/index.html").write_text(
            '<script id="index-data" type="application/json">{{INDEX_DATA}}</script>'
        )
        builder.build_index(self.root, self.helper)
        index = self.root / "Peer-Review-Index.html"
        self.assertIn("PRIVATE_SYNTHETIC", index.read_text(encoding="utf-8"))
        self.assertIn("\\u003c", index.read_text(encoding="utf-8"))
        handoff = track.read_text(encoding="utf-8")
        for private in (title, filename, manuscript_id, "Private Example Journal", "2026-11-08", str(self.root)):
            self.assertNotIn(private, handoff)
        summary = json.loads(handoff)["summary"]
        self.assertEqual(summary["records"], 1)
        self.assertEqual(summary["by_type"]["Journal"], 1)
        self.assertEqual(summary["by_status"]["Submitted (reported)"], 1)
        with patch.object(builder, "write_atomic", wraps=builder.write_atomic) as write:
            builder.build_index(self.root, self.helper)
        write.assert_not_called()

    def test_bad_override_does_not_replace_existing_reports(self):
        (self.tools / "Archive Metadata.json").write_text('{"invalid JSON":')
        index = self.root / "Peer-Review-Index.html"
        track = self.tools / "Peer-Review-Status.json"
        index.write_text("previous index")
        track.write_text("previous handoff")
        with self.assertRaises(ValueError):
            builder.build_index(self.root, self.helper)
        self.assertEqual(index.read_text(), "previous index")
        self.assertEqual(track.read_text(), "previous handoff")


if __name__ == "__main__":
    unittest.main()
