# Referee

A local workspace for academic peer review. Track deadlines, read manuscripts alongside your notes, and prepare separate reports for authors and editors.

## What you can do

- Organize manuscripts, supplements and review records in a searchable index.
- Combine study-specific checklists, clear or remove fields with undo, and reset your review plan.
- Review comments for identifying details before exporting to Word, PDF or plain text.
- Translate or polish one assessment at a time, then turn your selected assessments into a coherent report with optional AI assistance. You retain responsibility for the assessment.

## Try it with a fictional review

On macOS or Linux, install Python 3.9 or later. Download and extract the [latest source](https://github.com/mehmet-bicakci/referee/releases/latest), then run these commands from the extracted folder.

```sh
archive=$(mktemp -d "${TMPDIR:-/tmp}/referee.XXXXXX")
python3 -I "Index Tools/Source/build_index.py" --root "$archive" --init --timezone UTC
mkdir -p "$archive/New Reviews/Example"
cp examples/review.txt "$archive/New Reviews/Example/review.txt"
python3 -I "Index Tools/Source/build_index.py" --root "$archive"
echo "$archive/Peer-Review-Index.html"
```

Open the printed path in your browser. Select the example to explore the workbook. The browser version works without AI.

### Mac app

For side-by-side reading, encrypted native drafts and optional AI assistance, use macOS 14 or later with Xcode Command Line Tools. In the same terminal, run

```sh
zsh "Index Tools/Mac App/build-app.sh" "$archive"
open "$archive/referee.app"
```

Select a review and choose **Continue reviewing**. The review panel is on the left and the manuscript is on the right. Each response has separate translation and translation-with-editing actions. Check the original and suggested text before accepting. In Report, use **draft report from assessments** to connect selected questions and your assessments into prose. The final disclosure credits human authorship and links to Referee.

## Start a real review

Use a permanent private folder outside the source checkout. Set `archive` to its absolute path and repeat the initialization command with your time zone. Place each assignment in its own folder under `New Reviews`. Run the index build command again after adding files. For the Mac app, repeat the build once in the new archive.

Mac reviews open with AI and external links disabled. Check journal policy before enabling assistance. Browser autosave, manuscripts, the index and exported reports remain outside native draft encryption. Inspect the final text, filename and document properties before submission. Referee cannot guarantee anonymity.

[Archive guide](Index%20Tools/README.md) · [Methodological guide](Index%20Tools/Reviewer-Methodological-Guide.md) · [Privacy](PRIVACY.md) · [Security](SECURITY.md) · [MIT license](LICENSE)

## Tests

Run the following checks with Python and Node.js 18 or later. Mac-specific tests require the Mac build tools.

```sh
python3 -B -m unittest discover -s tests
node --test tests/*.mjs
```
