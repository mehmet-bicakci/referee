# Referee 3.0.1 for Mac

## Install

Use macOS 14 or later with Python 3.9 or later at `/usr/local/bin/python3`, `/opt/homebrew/bin/python3` or `/usr/bin/python3`. No Python packages are needed. An optional local installation of Poppler’s `pdftotext` improves PDF indexing.

Choose the universal Mac download or the source archive. The universal build is ad hoc signed. It has no Developer ID signature or Apple notarization. If macOS prevents opening it, use the source archive with Xcode Command Line Tools. Keep macOS security controls enabled.

Extract the download. From its top-level folder, run the following in Terminal.

```sh
zsh macos/setup.sh "$HOME/Referee 3"
open "$HOME/Referee 3/referee.app"
```

Choose a **new, private local folder** outside other archives and repositories. The parent must exist. Add `--demo` to the setup command to include a fictional record. Setup creates the app, a local index, a browser workbook and a drop folder. Deadlines use UTC and reminders are off by default. No system service or login agent is installed.

### Choose deadline and reminder settings

For a different time zone, add `--timezone` and an IANA zone name to the setup command. To include reminder times in the local calendar file, specify both `--reminder-days` and `--reminder-time`. For example, this alternative setup records reminders ten and three days before each deadline at 16:30 in Tokyo.

```sh
zsh macos/setup.sh "$HOME/Referee 3" --timezone Asia/Tokyo --reminder-days 10,3 --reminder-time 16:30
```

Choose one to eight comma-separated offsets from 1 to 365 days and a 24-hour time (`HH:MM`). These options work with `--demo`. Setup only creates new archives. Rebuilding an existing archive preserves its saved schedule.

The local file `index tools/peer-review-calendar.json` lists deadlines even when reminders are off. Referee does not send notifications or connect a calendar service. Any calendar integration must be configured separately.

## Update a public 3.0 installation

1. Quit Referee. Back up your public archive and retained files as described below. Keep the original archive in place.
2. Run setup in a new temporary folder. Keep the new app closed. Move the old `referee.app` to a safe backup outside your archive and copy only the new `referee.app` into its place.
3. Open the replacement app in the original folder. Check your reviews, retained files and calendar settings. Existing schedules and saved draft languages are preserved. Previously exported files and standalone browser workbooks are unchanged.

Use these steps only for public 3.0 archives. Keep 1.x and other installations separate.

## Work through a review

1. Open **Inbox → Open drop folder**. Drop a copy of the manuscript in `new reviews`. Keep your originals separately. While the app is running it can file recognized matches automatically and move them out of the drop folder. Use the inbox menu to resolve pending items or create a review from a file.
2. Select the assignment and choose **Continue reviewing**. Choose the left or right side for the manuscript in **Settings**. Link related files and mark passages for later checks. Use the review plan to record your own judgments.
3. Revisit the evidence and consistency checks. For a revision, compare earlier comments and the new submission. Confirm completion yourself.
4. Route notes to authors or editors. Check the audience, identifying details and disclosure in each report. Review the final document before submission. Referee does not submit reviews.

## Storage and privacy

Drafts are saved locally in `index tools/native drafts`. In **Settings**, protect a round with a passphrase before entering confidential notes. This covers that round’s draft and saved versions. Losing the passphrase can make these inaccessible. It cannot retroactively protect copies or previous backups.

Keep the archive in its original location. Retained files use a separate, path-specific directory under `~/Library/Application Support/Referee 3`. Protect and back up both locations. Moving the archive can break the connection to those files. Deleting the archive alone leaves retained files and any browser data behind. The standalone workbook stores its own drafts in the browser. It does not synchronize them with native drafts.

Reviewing works offline. Every review opens in strict mode with AI off. If the journal explicitly permits the intended use, select an external provider in **Settings**, record the policy and enable the required writing action. Choose a target language before translating or drafting a report with AI. Inspect the destination, instructions and complete text before approving a request. Providers can retain data and charge for usage. Linked PDFs are not automatically attached. Selected text can still contain confidential material. Verify every suggestion yourself.

The public app uses separate settings, Keychain entries and archive markers. It does not connect to a local Codex or MCP session. Existing review folders and prior login agents stay independent.

## Verify a source build

Run these checks from the extracted source directory with Xcode Command Line Tools installed.

```sh
python3 -I -B macos/tests/test_helpers.py
python3 -B macos/tests/private-package.py --self-test
python3 -B macos/tests/private-package.py
for script in macos/tests/*.sh; do /bin/zsh "$script" || exit 1; done
```

Source builds target the current Mac by default. Set `REFEREE_UNIVERSAL=1` when running setup to compile for Apple silicon and Intel.
