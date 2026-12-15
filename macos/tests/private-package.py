#!/usr/bin/env python3
"""Verify a clean, local Referee build. Pass --output NAME.zip to retain it.

Build only from a trusted source tree. No installation, archive copy, credentials,
publication or notarization. The app requires an existing trusted local archive.
"""
import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import tempfile
import zipfile


SOURCE = Path(__file__).resolve().parents[1] / "app"
HELPERS = ("build_index.py", "manage_reviews.py", "review_workflow.py", "referee_inbox.py")
MODULES = ("workspace", "reader", "kept", "drafts", "evidence", "report-import", "assistant", "report", "plan", "loopback", "identity",
           "inference")
ASSETS = ("methods.js", "review-tools.js", "workspace.js", "sessions.js",
          "annotations.js", "revisions.js", "consistency.js", "report-edits.js",
          "journal-forms.js", "workspace.html", "peer-review.icns")
INPUTS = ("build-app.sh", "peer-review.m", "reader-tools.inc", "review-layout.h", *ASSETS,
          *(module + ext for module in MODULES for ext in (".h", ".m")))
OUTPUTS = ("Info.plist", "MacOS/peer-review", "_CodeSignature/CodeResources",
           *("Resources/" + asset for asset in ASSETS),
           *("Resources/helpers/" + name for name in HELPERS))


def regular(path):
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
        raise ValueError(f"refused linked or non-regular file {path.name}")
    return path.read_bytes()


def stage(source, destination):
    helpers = source.parent / "helpers"
    if not stat.S_ISDIR(source.lstat().st_mode) or not stat.S_ISDIR(helpers.lstat().st_mode):
        raise ValueError("the source directory must not be a link")
    destination.mkdir(parents=True)
    target = destination.parent / "helpers"
    target.mkdir()
    for name in HELPERS:
        (target / name).write_bytes(regular(helpers / name))
    # Copy bytes only. Do not copy Finder metadata, ACLs or neighboring files.
    for name in INPUTS:
        (destination / name).write_bytes(regular(source / name))


def inventory(app, source):
    contents = app / "Contents"
    expected_dirs = {".", "Contents", "Contents/MacOS", "Contents/Resources",
                     "Contents/Resources/helpers", "Contents/_CodeSignature"}
    for folder in expected_dirs:
        if not stat.S_ISDIR((app / folder).lstat().st_mode):
            raise ValueError("unexpected link in bundle")
    expected = expected_dirs | {"Contents/" + name for name in OUTPUTS}
    if {str(path.relative_to(app)) for path in app.rglob("*")} != expected - {"."}:
        raise ValueError("unexpected or missing files in bundle")
    payload = {name: regular(contents / name) for name in OUTPUTS}
    for asset in ASSETS:
        if payload["Resources/" + asset] != regular(source / asset):
            raise ValueError("resource differs from its source")
    for name in HELPERS:
        if payload["Resources/helpers/" + name] != regular(source.parent / "helpers" / name):
            raise ValueError("bundled helper differs from its source")
    info = plistlib.loads(payload["Info.plist"])
    if (info.get("CFBundleShortVersionString") != "3.0.1"
            or info.get("CFBundleIdentifier") != "org.referee.review.mac3"
            or info.get("CFBundleExecutable") != "peer-review"
            or info.get("CFBundleVersion") != "40"):
        raise ValueError("unexpected bundle identity or version")
    if not os.access(contents / "MacOS/peer-review", os.X_OK):
        raise ValueError("missing executable permission")
    if any(b"/Users/" in value or b"Desktop/" in value for value in payload.values()):
        raise ValueError("possible personal path in package")
    return payload


def export(payload, destination):
    if destination.suffix.lower() != ".zip":
        raise ValueError("choose a new local .zip file")
    # Exclusive creation also rejects an existing symlink.
    with destination.open("xb+") as stream:
        try:
            with zipfile.ZipFile(stream, "w") as archive:
                for name in OUTPUTS:
                    entry = zipfile.ZipInfo("referee.app/Contents/" + name)
                    entry.create_system = 3
                    mode = 0o700 if name == "MacOS/peer-review" else 0o600
                    entry.external_attr = (stat.S_IFREG | mode) << 16
                    archive.writestr(entry, payload[name], compress_type=zipfile.ZIP_DEFLATED)
            stream.flush()
            with zipfile.ZipFile(stream) as archive:
                if archive.namelist() != ["referee.app/Contents/" + name for name in OUTPUTS]:
                    raise ValueError("zip verification failed")
                for name in OUTPUTS:
                    if archive.read("referee.app/Contents/" + name) != payload[name]:
                        raise ValueError("zip verification failed")
            stream.seek(0)
            return hashlib.sha256(stream.read()).hexdigest()
        except BaseException:
            destination.unlink()
            raise


def self_test(base):
    def refuses(fn):
        try:
            fn()
        except (ValueError, FileExistsError, FileNotFoundError):
            return
        raise RuntimeError("expected rejection")
    original, clean = base / "source/app", base / "clean/app"
    original.mkdir(parents=True)
    helpers = original.parent / "helpers"
    helpers.mkdir()
    for name in HELPERS:
        (helpers / name).write_bytes(b"synthetic")
    (helpers / "unsolicited.py").write_bytes(b"untrusted")
    for name in INPUTS:
        (original / name).write_bytes(b"synthetic")
    (original / "unlisted.pdf").write_bytes(b"synthetic private data")
    stage(original, clean)
    if {p.name for p in (clean.parent / "helpers").iterdir()} != set(HELPERS):
        raise RuntimeError("unexpected staged helper")
    if {p.name for p in clean.iterdir()} != set(INPUTS):
        raise RuntimeError("unexpected staged inputs")
    (original / "workspace.js").unlink()
    (original / "workspace.js").symlink_to("unlisted.pdf")
    refuses(lambda: stage(original, base / "linked/app"))
    (helpers / "manage_reviews.py").unlink()
    (helpers / "manage_reviews.py").symlink_to("unsolicited.py")
    refuses(lambda: stage(original, base / "linked-helper/app"))
    app = base / "fixture.app"
    for name in OUTPUTS:
        path = app / "Contents" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"synthetic")
    plist = app / "Contents/Info.plist"
    plist.write_bytes(plistlib.dumps({"CFBundleShortVersionString": "3.0.1",
                                     "CFBundleIdentifier": "org.referee.review.mac3",
                                     "CFBundleExecutable": "peer-review", "CFBundleVersion": "40"}))
    binary = app / "Contents/MacOS/peer-review"
    binary.chmod(0o700)
    output = base / "fixture.zip"
    good_info = plist.read_bytes()
    for key, wrong in (("CFBundleIdentifier", "invalid.fixture"), ("CFBundleVersion", "0")):
        plist.write_bytes(plistlib.dumps({**plistlib.loads(good_info), key: wrong}))
        refuses(lambda: inventory(app, clean))
    plist.write_bytes(good_info)
    payload = inventory(app, clean)
    if export(payload, output) != hashlib.sha256(output.read_bytes()).hexdigest():
        raise RuntimeError("digest differs from package")
    refuses(lambda: export(payload, output))
    refuses(lambda: export(payload, base / "not-a-zip"))
    with zipfile.ZipFile(output) as archive:
        if not (archive.getinfo("referee.app/Contents/MacOS/peer-review").external_attr >> 16) & stat.S_IXUSR:
            raise RuntimeError("lost executable bit")
    helper = app / "Contents/Resources/helpers/referee_inbox.py"
    helper.write_bytes(b"tampered script")
    refuses(lambda: inventory(app, clean))
    helper.write_bytes(b"synthetic")
    binary.write_bytes(b"/Users/synthetic")
    refuses(lambda: inventory(app, clean))
    binary.write_bytes(b"synthetic")
    (app / "unexpected.json").write_bytes(b"synthetic")
    refuses(lambda: inventory(app, clean))
    print("synthetic packaging checks passed")


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    options = parser.add_mutually_exclusive_group()
    options.add_argument("--self-test", action="store_true", help="use synthetic files only")
    options.add_argument("--output", type=Path, help="retain the app in a new local .zip file")
    args = parser.parse_args()
    if args.output and (args.output.suffix.lower() != ".zip" or os.path.lexists(args.output)):
        parser.error("choose a new, unused local .zip filename")
    print("Checking a local ad hoc build. This command does not publish, install, or provide "
          "Developer ID signing or notarization.", flush=True)
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="referee-package.", dir="/tmp") as directory:
        root = Path(directory)
        if args.self_test:
            self_test(root)
            return
        staged = root / "macos/app"
        stage(SOURCE, staged)
        env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": str(root),
               "HOME": str(root), "LANG": "en_US.UTF-8"}
        subprocess.run(["/bin/zsh", "-f", "build-app.sh"], cwd=staged, env=env,
                       stdout=subprocess.DEVNULL, check=True)
        app = root / "referee.app"
        payload = inventory(app, SOURCE)
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(app)],
                       cwd=root, env=env, check=True)
        print(f"verified Referee 3.0.1 build 40, {len(payload)} files. "
              "an existing trusted archive is required.")
        if args.output:
            print("sha256", export(payload, args.output))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"package verification failed. {error}") from None
