# Referee 3.0 for Mac

## Install

Use macOS 14 or later with Python 3.9 or later at `/usr/local/bin/python3`, `/opt/homebrew/bin/python3` or `/usr/bin/python3`. No Python packages are needed. An optional local installation of Poppler’s `pdftotext` improves PDF indexing.

Choose the universal Mac download or the source archive. The universal build is ad hoc signed. It has no Developer ID signature or Apple notarization. If macOS prevents opening it, use the source archive with Xcode Command Line Tools. Keep macOS security controls enabled.

Extract the download. From its top-level folder, run the following in Terminal.

```sh
zsh macos/setup.sh "$HOME/Referee 3"
open "$HOME/Referee 3/referee.app"
```

Choose a **new, private local folder** outside other archives and repositories. The parent must exist. Add `--demo` to the setup command to include a fictional record. Setup creates the app, a local index, a browser workbook and a drop folder. The initial workflow uses UTC. No system service or login agent is installed.

## Work through a review

1. Open **Inbox → Open drop folder**. Drop a copy of the manuscript in `new reviews`. Keep your originals separately. While the app is running it can file recognized matches automatically and move them out of the drop folder. Use the inbox menu to resolve pending items or create a review from a file.
2. Select the assignment and choose **Continue reviewing**. Keep the manuscript beside the review, link related files and mark passages for later checks. Use the review plan to record your own judgments.
3. Revisit the evidence and consistency checks. For a revision, compare earlier comments and the new submission. Confirm completion yourself.
4. Route notes to authors or editors. Check the audience, identifying details and disclosure in each report. Review the final document before submission. Referee does not submit reviews.

## Storage and privacy

Drafts are saved locally in `index tools/native drafts`. In **Settings**, protect a round with a passphrase before entering confidential notes. This covers that round’s draft and saved versions. Losing the passphrase can make these inaccessible. It cannot retroactively protect copies or previous backups.

Keep the archive in its original location. Retained files use a separate, path-specific directory under `~/Library/Application Support/Referee 3`. Protect and back up both locations. Moving the archive can break the connection to those files. Deleting the archive alone leaves retained files and any browser data behind. The standalone workbook stores its own drafts in the browser. It does not synchronize them with native drafts.

Reviewing works offline. Every review opens in strict mode with AI off. If the journal explicitly permits the intended use, select an external provider in **Settings**, record the policy and enable the required writing action. Inspect the destination, instructions and complete text before approving a request. Providers can retain data and charge for usage. Linked PDFs are not automatically attached. Selected text can still contain confidential material. Verify every suggestion yourself.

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
