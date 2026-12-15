"""Portable setup and evidence checks using synthetic data only."""

import hashlib
import importlib.util
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from zipfile import ZipFile


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Index Tools/Source"


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


builder = load("public_builder", SOURCE / "build_index.py")
installer = load("public_installer", SOURCE / "install_watcher.py")


class SetupTests(unittest.TestCase):
    def test_explicit_workbook_update_preserves_path_and_earlier_copy(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            builder.initialize(root)
            workbook = root / "Index Tools/Source/reviewer_helper.html"
            before = b"fictional old workbook"
            workbook.write_bytes(before)
            builder.ensure_helper_assets(root)
            self.assertEqual(workbook.read_bytes(), before)
            with self.assertRaisesRegex(ValueError, "custom"):
                builder.update_workbook(root)
            self.assertEqual(workbook.read_bytes(), before)
            digest = hashlib.sha256(before).hexdigest()
            with patch.dict(builder.WORKBOOK_RELEASES, {digest: "example"}):
                builder.update_workbook(root)
                builder.update_workbook(root)
            self.assertEqual(workbook.read_bytes(), (SOURCE / workbook.name).read_bytes())
            self.assertEqual(workbook.with_name("reviewer_helper.vexample.bak").read_bytes(), before)

    def test_setup_starts_without_reminders_and_preserves_a_custom_schedule(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            builder.initialize(root)
            path = root / "Index Tools/Review Workflow.json"
            config = json.loads(path.read_text())
            self.assertEqual(config["timezone"], "UTC")
            self.assertEqual(config["reminder_days"], [])
            self.assertIsNone(config["reminder_time"])
            config.update(timezone="America/Toronto", reminder_days=[3], reminder_time="08:30")
            path.write_text(json.dumps(config))
            builder.initialize(root)
            self.assertEqual(json.loads(path.read_text()), config)

    def test_workbook_update_refuses_links_and_conflicting_backups(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            builder.initialize(root)
            workbook = root / "Index Tools/Source/reviewer_helper.html"
            before = b"fictional example"
            workbook.write_bytes(before)
            backup = workbook.with_name("reviewer_helper.vexample.bak")
            backup.write_bytes(b"keep this backup")
            with patch.dict(builder.WORKBOOK_RELEASES, {hashlib.sha256(before).hexdigest(): "example"}):
                with self.assertRaisesRegex(ValueError, "different contents"):
                    builder.update_workbook(root)
                self.assertEqual(workbook.read_bytes(), before)
                self.assertEqual(backup.read_bytes(), b"keep this backup")
                workbook.unlink()
                workbook.symlink_to(backup)
                with self.assertRaisesRegex(ValueError, "local workbook"):
                    builder.update_workbook(root)
                self.assertEqual(backup.read_bytes(), b"keep this backup")

    def test_referee_brand_keeps_browser_storage_and_workbook_link(self):
        index = (SOURCE / "index.html").read_text(encoding="utf-8")
        workbook = (SOURCE / "reviewer_helper.html").read_text(encoding="utf-8")
        self.assertIn("<title>referee · review index</title>", index)
        self.assertIn("<h1>referee</h1>", index)
        self.assertIn("peer-review-index:lowercase-metadata", index)
        self.assertIn("Index%20Tools/Source/reviewer_helper.html", index)
        self.assertIn("<title>referee · reviewer workbook</title>", workbook)
        self.assertIn("<h1>referee · reviewer workbook</h1>", workbook)
        self.assertIn("../../Peer-Review-Index.html", workbook)

    def test_initialize_outside_source_and_build_example(self):
        with TemporaryDirectory() as directory:
            root = Path(directory) / "private archive"
            command = [sys.executable, str(SOURCE / "build_index.py"),
                       "--root", str(root), "--pdf-helper", sys.executable]
            subprocess.run([*command, "--init"], capture_output=True, check=True)
            (root / "New Reviews/review.txt").write_text(
                (ROOT / "examples/review.txt").read_text(encoding="utf-8"), encoding="utf-8"
            )
            subprocess.run(command, capture_output=True, check=True)
            self.assertTrue((root / "Index Tools/Review-Entry-Template.txt").is_file())
            handoff = json.loads((root / "Index Tools/Peer-Review-Status.json").read_text())
            self.assertEqual(handoff["summary"]["records"], 1)

    def test_pdf_discovery_ignores_archive_executables_and_inherited_path(self):
        with TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            tools = root / "Index Tools"
            (tools / "Source").mkdir(parents=True)
            for path in (tools / ".peer-review-pdf", tools / "Source/peer-review-pdf", tools / "pdftotext"):
                path.write_text("#!/bin/sh\\nexit 1\\n")
                path.chmod(0o700)
            with patch.dict(builder.os.environ, {"PATH": str(tools), "PEER_REVIEW_BUNDLED": "0"}), \
                    patch.object(builder.sys, "platform", "linux"), \
                    patch.object(builder.subprocess, "run") as run:
                with builder.pdf_reader(root) as helper:
                    if helper:
                        self.assertFalse(Path(helper).resolve().is_relative_to(root))
                for untrusted in ("pdftotext", tools / ".peer-review-pdf", tools / "Source/peer-review-pdf"):
                    with self.assertRaisesRegex(ValueError, "outside the archive"):
                        with builder.pdf_reader(root, untrusted):
                            self.fail("unsafe explicit helper accepted")
                run.assert_not_called()

    def test_external_helper_symlink_to_archive_is_refused(self):
        with TemporaryDirectory() as directory:
            root = Path(directory) / "archive"
            root.mkdir()
            inside = root / "helper"
            inside.touch(mode=0o700)
            outside = root.parent / "pdf-helper"
            outside.symlink_to(inside)
            with self.assertRaisesRegex(ValueError, "outside the archive"):
                with builder.pdf_reader(root, outside):
                    self.fail("indirect helper accepted")

    def test_temporary_pdf_reader_lifetime(self):
        def compiler(command, **kwargs):
            if command[0] == "/usr/bin/clang":
                Path(command[-1]).touch(mode=0o700)

        with TemporaryDirectory() as directory, patch.object(builder.sys, "platform", "darwin"), \
                patch.object(builder.shutil, "which", return_value=None), \
                patch.object(builder.subprocess, "run", side_effect=compiler):
            root = Path(directory).resolve()
            with builder.pdf_reader(root) as helper:
                self.assertTrue(Path(helper).is_file())
                self.assertFalse(Path(helper).resolve().is_relative_to(root))
            self.assertFalse(Path(helper).exists())

    def test_unquoted_email_receipt_and_example_are_distinguished(self):
        quote = Path("history.eml")
        with TemporaryDirectory() as directory:
            path = Path(directory) / quote
            path.write_text("Subject: Re: Earlier review\n\nPlease see history.\n"
                            "> Thank you for submitting your review.\n"
                            "-----Original Message-----\nThank you for submitting your review.\n")
            text = builder.read_text(path).splitlines()
            self.assertNotEqual(builder.inspect(path, text, "")["id"], "history")
            self.assertNotIn("status", builder.inspect(path, text, ""))
            path.write_text("Subject: Review received\nContent-Type: text/html; charset=utf-8\n\n"
                            "<p>Thank you for submitting your review.</p>"
                            "<p>Review submitted on: 2026-11-29</p>")
            meta = builder.inspect(path, builder.read_text(path).splitlines(), "")
            self.assertEqual(meta["status"], "Submitted (verified)")
            self.assertEqual(meta["date"], "2026-11-29")
        draft = builder.inspect(Path("article.pdf"), ["Examples", "Thank you for submitting your review."], "")
        self.assertNotIn("status", draft)

    @unittest.skipUnless(shutil.which("git"), "requires git")
    def test_source_staging_excludes_private_archive_outputs(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            shutil.copyfile(ROOT / ".gitignore", root / ".gitignore")
            shutil.copyfile(ROOT / "README.md", root / "README.md")
            for name in (
                "New Reviews/fictional-manuscript.txt", "2029/fictional-review.pdf",
                "Peer-Review-Index.html", "Index Tools/Review Workflow.json",
                "Index Tools/Peer-Review-Status.json", "Index Tools/Peer-Review-Calendar.json",
                "Index Tools/Archive Metadata.json", "Index Tools/.metadata-cache-v4.json",
                "Index Tools/Workflow Backups/receipt.json", "workbook-recovery.json",
            ):
                canary = root / name
                canary.parent.mkdir(exist_ok=True, parents=True)
                canary.write_text("fictional private canary", encoding="utf-8")
            subprocess.run(["git", "init", "-q"], cwd=root, check=True, timeout=10)
            subprocess.run(["git", "add", "--all"], cwd=root, check=True, timeout=10)
            staged = subprocess.check_output(["git", "ls-files"], cwd=root, text=True, timeout=10)
            self.assertEqual(set(staged.splitlines()), {".gitignore", "README.md"})

    def test_docx_fallback_extracts_text_without_office(self):
        with TemporaryDirectory() as directory:
            path = Path(directory) / "paper.docx"
            with ZipFile(path, "w") as archive:
                archive.writestr("word/document.xml",
                                 '<w:document xmlns:w="urn:fictional"><w:body><w:p><w:r>'
                                 '<w:t>Fictional paper title</w:t></w:r></w:p></w:body></w:document>')
            self.assertEqual(builder.docx_text(path), "Fictional paper title")


class InstallerTests(unittest.TestCase):
    def setUp(self):
        home = TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.home = Path(home.name)
        mock_home = patch.object(Path, "home", return_value=self.home)
        mock_home.start()
        self.addCleanup(mock_home.stop)

    def test_installer_rejects_archive_source(self):
        with TemporaryDirectory() as directory, patch.object(installer, "run_launchctl") as launch:
            root = Path(directory)
            with patch.object(installer, "SOURCE", root / "Index Tools/Source"):
                with self.assertRaisesRegex(ValueError, "separate software checkout"):
                    installer.install(root, "test.archive", root / "a.plist", root / "b.plist", "gui/123")
            launch.assert_not_called()

    def test_registered_agent_requires_explicit_replacement(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "New Reviews").mkdir()
            (root / "Index Tools").mkdir()
            plist = root / "test.archive.plist"
            prior = plistlib.dumps({"WorkingDirectory": str(root), "Label": "test.archive"})
            plist.write_bytes(prior)
            with patch.object(installer, "run_launchctl") as launch:
                with self.assertRaisesRegex(ValueError, "--replace"):
                    installer.install(root, "test.archive", plist, root / "other.plist", "gui/123")
                launch.assert_not_called()
            self.assertEqual(plist.read_bytes(), prior)
            with patch.object(installer, "run_launchctl",
                              return_value=SimpleNamespace(returncode=1, stderr="Synthetic rejection")):
                with self.assertRaisesRegex(RuntimeError, "Synthetic rejection"):
                    installer.install(root, "test.archive", plist, root / "other.plist", "gui/123", replace=True)
            self.assertEqual(plist.read_bytes(), prior)

    def test_failed_first_refresh_restores_running_legacy_agent(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "New Reviews").mkdir()
            (root / "Index Tools").mkdir()
            plist = root / "test.archive.plist"
            legacy = root / (installer.LEGACY_LABEL + ".plist")
            original = plistlib.dumps({"WorkingDirectory": str(root), "Label": installer.LEGACY_LABEL})
            legacy.write_bytes(original)
            loaded = {legacy.stem}

            def launchctl(action, *args):
                label = args[0].split("/")[-1]
                if action == "bootout":
                    loaded.remove(label)
                if action == "bootstrap":
                    loaded.add(Path(args[-1]).stem)
                return SimpleNamespace(returncode=int(action == "print" and label not in loaded), stderr="")

            with patch.object(installer, "run_launchctl", side_effect=launchctl), \
                    patch.object(installer, "wait_for_refresh", return_value=False), \
                    patch.object(installer.fcntl, "flock", side_effect=BlockingIOError):
                with self.assertRaisesRegex(RuntimeError, "first refresh"):
                    installer.install(root, plist.stem, plist, legacy, "gui/123", replace=True)
            self.assertEqual(loaded, {legacy.stem})
            self.assertEqual(legacy.read_bytes(), original)
            self.assertFalse(plist.exists())

    def test_log_destination_cannot_redirect_into_archive(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            log, error_log = installer.private_logs(root, "test.archive")
            log.symlink_to(root / "private.txt")
            with self.assertRaisesRegex(ValueError, "regular files"):
                installer.private_logs(root, "test.archive")
            self.assertFalse((root / "private.txt").exists())

    def test_bootstrap_configuration_is_root_scoped(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "New Reviews").mkdir()
            (root / "Index Tools").mkdir()
            plist = root / "test.archive.plist"
            other = root / "other.plist"
            commands = []

            def launchctl(*command):
                commands.append(command)
                return SimpleNamespace(returncode=1 if command[0] == "print" else 0, stderr="")

            with patch.object(installer, "run_launchctl", side_effect=launchctl), \
                    patch.object(installer, "wait_for_refresh", return_value=True):
                installer.install(root, "test.archive", plist, other, "gui/123")
            handle = plistlib.loads(plist.read_bytes())
            self.assertEqual(handle["WorkingDirectory"], str(root))
            self.assertEqual(handle["ProgramArguments"][1], "-I")
            for name in ("StandardOutPath", "StandardErrorPath"):
                self.assertEqual(Path(handle[name]).parent, self.home / "Library/Logs/referee/test.archive")
            self.assertEqual(handle["Umask"], 0o077)
            self.assertEqual(handle["ProgramArguments"][-3:], ["--root", str(root), "--watch"])
            self.assertEqual(commands[-1], ("bootstrap", "gui/123", str(plist)))

    def test_failed_bootstrap_leaves_no_new_login_file(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "New Reviews").mkdir()
            (root / "Index Tools").mkdir()
            plist = root / "test.archive.plist"
            with patch.object(installer, "run_launchctl",
                              return_value=SimpleNamespace(returncode=1, stderr="Synthetic rejection")):
                with self.assertRaisesRegex(RuntimeError, "Synthetic rejection"):
                    installer.install(root, "test.archive", plist, root / "other.plist", "gui/123")
            self.assertFalse(plist.exists())


if __name__ == "__main__":
    unittest.main()
