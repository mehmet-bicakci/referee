# Referee 3.0.1

A Mac workspace for academic peer review. Read the manuscript beside your review plan and choose which side it appears on. Follow a comment back to the passage that prompted it, then prepare separate reports for authors and editors.

[Download Referee 3.0.1](https://github.com/mehmet-bicakci/referee/releases/tag/v3.0.1) · [Mac guide](macos/README.md) · [Privacy](PRIVACY.md) · [Security](SECURITY.md)

## Try it with a fictional review

Use macOS 14 or later and Python 3.9 or later. The source build also requires Xcode Command Line Tools. The prebuilt app supports Apple silicon and Intel. It is ad hoc signed and has no Apple notarization. If macOS blocks it, build from the source download.

Extract one download and open Terminal in the extracted folder. Run both commands to create and open a separate demo.

```sh
zsh macos/setup.sh "$HOME/Referee Demo" --demo
open "$HOME/Referee Demo/referee.app"
```

Select the fictional record and choose **Continue reviewing**. To start with an empty archive, run `zsh macos/setup.sh "$HOME/Referee 3"` and open the app inside that new folder. Setup requires a new location and leaves existing installations and login agents alone.

## Choose your workflow

Start with a blank archive, deadlines in UTC and reminders off. [Set your time zone and optional reminder schedule](macos/README.md#choose-deadline-and-reminder-settings) during setup. In each review, choose the manuscript position in **Settings**. Translation requires a language you select. Reports credit Referee and describe recorded AI assistance without linking to a developer account.

## From manuscript to report

- **Intake.** Use the inbox to add an assignment, check uncertain matches and track deadlines.
- **Reading.** Link PDFs, save passages, annotate evidence and work through questions for the study design.
- **Revision.** Review earlier rounds and check consistency before carrying comments forward.
- **Reporting.** Choose what authors and editors should see, adapt responses to journal forms and inspect the final export.

Every review opens with AI off. Optional writing tools can translate or polish selected text and draft from your assessments. Check journal policy before connecting any service. **Draft encryption is optional.** Manuscripts, the index, browser storage and exported files require separate protection.

## Existing installations

Already using the public 3.0 app? Follow the [update instructions](macos/README.md#update-a-public-30-installation) to keep your archive and settings.

Referee 3.x uses a separate archive from 1.x. There is no automatic conversion from 1.x. Keep your existing folder, backups and app to access previous work. The [1.x guide](LEGACY.md) covers the earlier Mac and browser tools, the optional updater and local model support. The 3.x writing tools use a separate ChatGPT sign-in or a supported HTTPS API. No account is required for offline reviewing.

[Methodological guide](Index%20Tools/Reviewer-Methodological-Guide.md) · [MIT license](LICENSE)
