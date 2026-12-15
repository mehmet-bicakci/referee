# Privacy and double-blind reviews

Referee helps you separate audiences and inspect what you share. It cannot certify anonymity, identify every indirect clue, enforce a journal’s rules or recover a lost password. The reviewer makes the scientific judgments and submits the report.

## Before opening confidential material

Use an access-controlled, encrypted computer and a private archive outside the source checkout. Check whether backups, cloud sync, device management and browser extensions are appropriate for the assignment. Keep the software and its dependencies in a trusted location. Do not run programs supplied with review material.

## Referee 3.0.1 for Mac

Every review opens in strict mode with AI off. When a journal explicitly permits writing assistance, you can configure a separate ChatGPT sign-in or HTTPS provider. The app asks for the policy, date and allowed task, then shows the outbound instructions and text for approval. Selected assessments, questions or report text may identify the reviewer or manuscript. Provider sign-in and approved requests require network access. The provider may retain the data. Linked PDFs are not attached by the writing tools.

Generated reports credit Referee without a link to a developer account. Check your own disclosures, copied text, document properties and any previously exported reports for identifying information before submission. Referee cannot guarantee anonymity.

**Native draft protection is optional and off by default.** A passphrase protects one round’s draft and saved versions. Protect the archive, browser data, exported reports, backups and retained files separately. The inbox can move files after verifying a stored copy. Retained files live under `~/Library/Application Support/Referee 3` in a directory determined by the archive path. The app does not install a background watcher. Read the [Mac guide](macos/README.md) before choosing a storage location.

## Referee 1.x

The following settings and storage details apply to the earlier tools in `Index Tools`. The 3.x app does not include the local model option.

## Choose a processing mode

Each Mac review starts in **strict confidential** mode, including after a draft restore. A connected account does not authorize requests. Built-in checklists, local PDF reading, drafting and exports work without an AI service.

| Mode | Allowed requests | What to check |
| --- | --- | --- |
| Strict confidential | No AI requests from the review | External links and non-PDF system previews start blocked. Enabling them is a separate session decision. |
| Local AI | An installed Ollama text model on the Mac loopback interface | Verify the local service and disable cloud forwarding. Model installation can require a network request. Referee checks reported model capabilities and remote flags, but cannot independently attest to the server. |
| Approved cloud AI | ChatGPT, a configured provider or a custom HTTPS endpoint | Verify journal permission, institutional approval, provider terms, account settings, retention and jurisdiction before each use. |

In Settings, record the journal instruction or policy source and date checked. Select each permitted task separately. Changing modes clears task permissions. A journal may prohibit even local processing or require an editor's approval. Leave uncertain uses off. Account setup, model downloads, external apps and operating system services have separate network behavior.

Question generation sends a packaged study design label. Polishing or translating a report sends the selected report. Translating one assessment sends that assessment, its question, evidence location and route. This can include a private note if you choose it. Drafting uses the active assessments, questions, locations and routes for one audience. Requests include task instructions and any target language. Report text can itself contain confidential information. Never include a manuscript excerpt or identifying details in a request without specific authorization. Review the destination, exact text and instructions before sending. A provider may retain data or charge for a request. Referee stores a local assistance record. Generated disclosures describe the task and omit custom model labels. Verify the disclosure for each audience, including any tool name required by the journal. Use the editor's designated field where applicable.

## Protect the review

| Material | Protection and limits |
| --- | --- |
| Mac drafts and up to eight checkpoints | Authenticated encryption with a non-synchronizing login Keychain secret. Protect all earlier copies and snapshots separately. Filenames retain opaque review identifiers. |
| Mac encrypted JSON backup | A separate passphrase protects the current draft. It includes both reports, review key, private notes and activity. It excludes attachment paths from the attachment list, document files and prior checkpoints. Import into the same assignment. |
| Browser workbook | Browser autosave is unencrypted. Select tab-only editing before typing or importing to pause further storage writes. This leaves earlier stored drafts intact. The choice resets on reload. Back up before closing. |
| Browser backups | Encrypted .referee files require Web Crypto and the same workbook key. Plain JSON is necessary for transfer into the Mac app. JSON and Markdown can contain private notes. Keep transfer files private. |
| Source documents, index, workflow, calendar handoffs, caches, logs and submission files | Outside draft encryption. These can reveal review activity, paths, deadlines and identities. Protect the entire archive and its backups. Never submit the workbook or a backup. |

Keep a strong, unique backup passphrase separately. There is no reset. Test recovery using a fictional record first. If Keychain access fails, preserve the original archive. Restore the Keychain or import the portable backup into a clean copy of the same assignment with the same review key. Do not replace an inaccessible encrypted draft.

## Review marks and bookmarks

Progress and flags stay in drafts and backups. On Mac, page bookmarks retain a filename, a physical page number and a SHA-256 digest of the PDF. These details may identify a manuscript. The bookmark holds no PDF text or file path. Referee looks only at linked documents when reopening a bookmark. It excludes bookmark metadata from AI requests and exported reports. Anything you type into an evidence location or assessment can still be included.

Before a confirmed import, plan reset or report replacement, Referee requests a Mac draft checkpoint. The eight-version limit still applies. Keep separate recovery backups. A browser workbook upgrade backs up the HTML file only. It does not back up browser storage.

## Before sending a report

1. Confirm the audience. Review the full final text after every assembly, restore, AI edit or routing change. Search for signatures, institutional details, user names, self-citations, identifying evidence locations and confidential editor comments. On Mac, the warning also checks for copied wording from the previous plan and the opposite report. Automated checks can miss clues, short fragments and paraphrases in any language.
2. Prefer neutral filenames. Inspect document properties and tracked changes after editing in Word. Disable browser print headers and footers and inspect the saved PDF. The native exporter may include software names and timestamps.
3. Paste only into the intended field. The Mac report copy action requests a local-only clipboard and clears it after one minute if unchanged and the app stays open. Other copy actions, clipboard managers and browser sync can retain content.
4. Treat links, registrations and shared files as potentially identifying. A unique URL, access time, network address, cookies or signed-in account may identify you to the authors. Ask the editor for an anonymous copy where appropriate.
