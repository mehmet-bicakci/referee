# Using Your Private Review Archive in Referee

If you installed the optional Mac app, open `referee.app` in your archive. For the browser interface, open `Peer-Review-Index.html` from the archive. Put related files in one case folder under `New Reviews` or a four-digit archive year. Use `Review-Entry-Template.txt` when a source omits important information. Reload the page after the updater refreshes it.

## Confidentiality

Mac reviews start with AI off, external links blocked and system previews disabled. Check journal instructions and confirm the audience and disclosure before each export. Mac drafts use Keychain encryption when opened in Referee. Protect pre-upgrade backups. Save a separate encrypted recovery copy before changing machines. Browser autosave is unencrypted. Select tab-only editing to pause it and save an encrypted browser backup before closing the tab. Neither mode encrypts the archive or guarantees anonymity.

## Plan Upcoming Work

The open queue orders accepted assignments by confirmed date and keeps undated assignments visible. Invitation-only emails need confirmation before they count as commitments. Review the supporting evidence if a message is classified incorrectly. Use `manage_reviews.py --help` for explicit decisions, known deadlines and existing calendar event adoption.

Completion is separate from documentary evidence. An entry marked `Submitted` is a self-report. Save an actual submission date or receipt only when available. Keep human confirmation and certificate-backed service distinct from a verified submission.

New archives use UTC unless you select an IANA time zone with `--timezone` during initialization. Reminder alerts start off. To opt in, set `reminder_days` to a list of one to eight day offsets from 1 to 365 and `reminder_time` to your chosen 24-hour time (`HH:MM`) in `Index Tools/Review Workflow.json`. Set `reminder_days` to `[]` to disable alerts again. Rebuild the index after editing. Your existing workflow settings are preserved.

## Review Notes and Handoffs

Use the [workbook](Source/reviewer_helper.html) and [methodological guide](Reviewer-Methodological-Guide.md) to structure your own review. Drafts and checklist entries do not advance submission status. Export deliberate workbook backups to approved private storage.

`Peer-Review-Status.json` keeps aggregate evidence and workflow counts. `Peer-Review-Calendar.json` contains a private scheduling handoff for a separate authorized integration. Both share a source revision. Choose a storage location outside cloud sync if the archive must remain on this computer. Keep generated files, review documents, metadata and workflow settings out of source control.
