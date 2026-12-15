# Referee 1.x

These instructions are for the existing 1.x tools under `Index Tools`. For Referee 3.0.1, use the [Mac guide](macos/README.md). Keep the two archives separate.

A local workspace for academic peer review. Track deadlines, read manuscripts alongside your notes, and prepare separate reports for authors and editors.

## New in 1.2

Work through one question at a time, flag a point to revisit, or record that you checked it and found no concern. Switch back to the full plan at any time. Both views edit the same notes.

On Mac, bookmark the manuscript and supplement pages behind an assessment, then reopen them while checking the report. Referee checks the PDF contents before following a bookmark. A replacement with the same filename cannot silently stand in for the original.

[Upgrading from 1.0 or 1.1](#upgrade-an-existing-archive) · [Privacy and limits](PRIVACY.md)

## What you can do

- Organize manuscripts, supplements and review records in a searchable index.
- Combine study-specific checklists, clear or remove fields with undo, and reset your review plan.
- Review comments for identifying details before exporting to Word, PDF or plain text.
- Translate or polish one assessment at a time, then turn your selected assessments into a coherent report with optional AI assistance. You retain responsibility for the assessment.

## Try it with a fictional review

On macOS or Linux, install Python 3.9 or later. Download and extract the [current source](https://github.com/mehmet-bicakci/referee/archive/refs/heads/main.zip), then run these commands from the extracted folder.

```sh
archive=$(mktemp -d "${TMPDIR:-/tmp}/referee.XXXXXX")
python3 -I "Index Tools/Source/build_index.py" --root "$archive" --init --timezone UTC
mkdir -p "$archive/New Reviews/Example"
cp examples/review.txt "$archive/New Reviews/Example/review.txt"
python3 -I "Index Tools/Source/build_index.py" --root "$archive"
echo "$archive/Peer-Review-Index.html"
```

Open the printed path in your browser. The example is a completed review. Select it to explore the workbook. Under **Reading and methods**, choose a prompt or select **Next unanswered**. Use **All prompts** to return to the full plan. The browser version works without AI.

### Mac app

For side-by-side reading, encrypted native drafts and optional AI assistance, use macOS 14 or later with Xcode Command Line Tools. In the same terminal, run

```sh
zsh "Index Tools/Mac App/build-app.sh" "$archive"
open "$archive/referee.app"
```

Select a review and choose **Continue reviewing**. The review panel is on the left and the manuscript is on the right.

1. Choose **Focus on one question**. Move through the plan with **Previous** and **Next**, or use Option + ↑ and Option + ↓ outside text fields. Use **Find a question or assessment** to search across active designs.
2. Open a PDF and choose **Bookmark current page**. Keep up to 12 pages per assessment from linked local PDFs of up to 128 MiB each. Type any location the authors should see into **Evidence location**.
3. Choose the audience for each assessment. Flags are private reminders. They do not exclude text already routed to a report. A question marked **Not applicable** must be private.
4. In **Report**, use **Verify sources** to revisit bookmarked pages. Review the changed assessments before replacing manual edits. Check the final text, audience and disclosure before exporting.

Translation, editing and drafting are optional. Review numerical changes, uncertainty and meaning against your original. **Draft report from assessments** uses the questions and assessments selected for one audience. The final disclosure credits human authorship and links to Referee.

## Start a real review

Use a permanent private folder outside the source checkout. Set `archive` to its absolute path and repeat the initialization command with your time zone. Place each assignment in its own folder under `New Reviews`. Run the index build command again after adding files. For the Mac app, repeat the build once in the new archive.

Mac reviews open with AI and external links disabled. Check journal policy before enabling assistance. Browser autosave, manuscripts, the index and exported reports remain outside native draft encryption. Inspect the final text, filename and document properties before submission. Referee cannot guarantee anonymity.

[Archive guide](Index%20Tools/README.md) · [Methodological guide](Index%20Tools/Reviewer-Methodological-Guide.md) · [Privacy](PRIVACY.md) · [Security](SECURITY.md) · [MIT license](LICENSE)

## Upgrade an existing archive

Close the app and workbook tabs. Export draft backups, keep a copy of the archive and retain the previous source. Use the same browser profile, archive location and workbook URL. Run the following from the new source folder after setting `archive` to the existing archive’s absolute path.

```sh
python3 -I "Index Tools/Source/build_index.py" --root "$archive" --update-workbook
```

This updates an unmodified 1.0 or 1.1 workbook in place and keeps the previous HTML beside it as `reviewer_helper.v1.0.bak` or `reviewer_helper.v1.1.bak`. If you customized the workbook, the command stops without replacing it. A normal index rebuild leaves existing workbooks alone.

For the Mac app, move the old `referee.app` outside the archive and repeat the Mac build command. Verify a fictional review before resuming confidential work. If you need to roll back, close the app and tabs, keep a backup of new edits, and restore the earlier app and workbook at their original paths. Older versions may discard newer review marks or bookmarks when saving.

## Tests

Run the following checks with Python and Node.js 18 or later. Mac-specific tests require the Mac build tools.

```sh
python3 -B -m unittest discover -s tests
node --test tests/*.mjs
```
