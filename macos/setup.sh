#!/bin/zsh -f
# Set up a fresh, separate Referee 3 workspace. No upgrades or login hooks.
set -eu
umask 077
src="${0:A:h}"
usage='Usage: zsh macos/setup.sh "/path/to/a/new folder" [--demo] [--timezone AREA/CITY] [--reminder-days N,N --reminder-time HH:MM]'
if (( $# < 1 )); then
    print -u2 -r -- "$usage"
    exit 2
fi
if [[ "$1" == --help || "$1" == -h ]]; then
    print -r -- "$usage"
    exit 0
fi
python=""
for executable in /usr/local/bin/python3 /opt/homebrew/bin/python3 /usr/bin/python3; do
    if [[ -x "$executable" ]] && "$executable" -I -B -c 'import sys; sys.exit(sys.version_info < (3, 9))'; then
        python="$executable"
        break
    fi
done
if [[ -z "$python" ]]; then
    print -u2 'Referee requires Python 3.9 or later in /usr/local/bin, /opt/homebrew/bin or /usr/bin.'
    exit 1
fi

# Validate all setup options before creating a folder. The prebuilt package
# uses the same workflow validator as the app, after verifying the bundle.
if [[ -d "$src/app" ]]; then
    helpers="$src/helpers"
else
    /usr/bin/codesign --verify --strict --all-architectures "$src/referee.app"
    helpers="$src/referee.app/Contents/Resources/helpers"
fi
root="$("$python" -I -B - "$src" "$helpers" "$@" <<'PY'
import argparse
import json
from pathlib import Path
import sys
import uuid
from zoneinfo import ZoneInfoNotFoundError
src = Path(sys.argv[1])
repo = src.parent
sys.path.insert(0, sys.argv[2])
from review_workflow import setup_workflow

parser = argparse.ArgumentParser(prog="zsh macos/setup.sh", allow_abbrev=False, add_help=False)
parser.add_argument("folder", type=Path)
parser.add_argument("--demo", action="store_true")
parser.add_argument("--timezone", default="UTC")
parser.add_argument("--reminder-days")
parser.add_argument("--reminder-time")
args = parser.parse_args(sys.argv[3:])
try:
    workflow = setup_workflow(args.timezone, args.reminder_days, args.reminder_time)
except ZoneInfoNotFoundError:
    parser.error("unknown --timezone. Choose a valid IANA time zone.")
except ValueError as error:
    parser.error(str(error))

target = args.folder.expanduser()
if not target.name or target.is_symlink() or target.exists():
    sys.exit("Choose a new folder. Existing folders and links are never overwritten.")
root = target.parent.resolve(strict=True) / target.name
for parent in root.parents:
    if parent == repo or (parent / ".git").exists() or (parent / "index tools").exists() or (parent / "Index Tools").exists():
        sys.exit("Choose a location outside source repositories, downloads and other review archives.")
if "\n" in str(root):
    sys.exit("Choose a folder name without line breaks.")
root.mkdir(mode=0o700)
tools = root / "index tools"
source = tools / "source"
source.mkdir(parents=True)
public = repo / "Index Tools"
# The browser workbook is the existing offline companion. Its links must
# match the native archive's lowercase names even on case-sensitive disks.
for name in ("index.html", "reviewer_helper.html"):
    html = (public / "Source" / name).read_text(encoding="utf-8")
    for link in ("Index%20Tools/", "Source/reviewer_helper.html", "New%20Reviews/",
                 "Reviewer-Methodological-Guide.md", "Review-Entry-Template.txt",
                 "Peer-Review-Index.html", "README.md"):
        html = html.replace(link, link.lower())
    if name == "reviewer_helper.html":
        prefix = "peer-review-workbook:v1:"
        if html.count(prefix) != 1:
            sys.exit("Unexpected workbook version. Check the source files.")
        html = html.replace(prefix, f"referee-3:{uuid.uuid4().hex}:")
    (source / name).write_text(html, encoding="utf-8")
for doc in ("Reviewer-Methodological-Guide.md", "Review-Entry-Template.txt"):
    (tools / doc.lower()).write_bytes((public / doc).read_bytes())
(tools / "readme.md").write_bytes((src / "README.md").read_bytes())
with (tools / "review workflow.json").open("x", encoding="utf-8") as file:
    file.write(json.dumps(workflow, indent=2) + "\n")
if args.demo:
    demo = root / "2025" / "Example"
    demo.mkdir(parents=True)
    (demo / "review.txt").write_bytes((repo / "examples/review.txt").read_bytes())
print(root)
PY
)"
app="$root/referee.app"
if [[ -d "$src/app" ]]; then
    /bin/zsh -f "$src/app/build-app.sh" "$root"
else
    /usr/bin/ditto "$src/referee.app" "$app"
fi
/usr/bin/codesign --verify --strict --all-architectures "$app"
print -r -- 'referee-public-3' > "$root/index tools/referee-3.txt"
"$python" -I -B "$app/Contents/Resources/helpers/build_index.py" --root "$root" --init
"$app/Contents/MacOS/peer-review" --check-archive "$root" > /dev/null
print -r -- "Ready. Open $app in Finder."
