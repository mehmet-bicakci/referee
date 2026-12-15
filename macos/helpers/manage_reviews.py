#!/usr/bin/env python3
"""Manage human decisions in a private archive; preview unless --apply is supplied."""

import argparse
from datetime import date, datetime
import fcntl
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
from zoneinfo import ZoneInfo

SOURCE = Path(__file__).resolve().parent
if str(SOURCE) not in sys.path:
    sys.path.insert(0, str(SOURCE))
from review_workflow import (DEFAULTS, apply_workflow, confirm_all_except, iso_date,
                             new_native_round, opaque_key, reminder_plan, snapshot_token, validate_workflow)
from build_index import write_atomic, open_archive_lock, public_archive


def index_rows(root, expected_revision=None):
    path = root / "peer-review-index.html"
    if path.is_symlink() or not path.is_file():
        raise ValueError("expected a local file for peer-review-index.html")
    text = path.read_text(encoding="utf-8")
    found = re.search(r'<script\b[^>]*\bid=["\']index-data["\'][^>]*>([\s\S]*?)</script>', text)
    if not found:
        raise ValueError("index data not found; rebuild before editing workflow")
    data = json.loads(found[1])
    if expected_revision is not None and data["revision"] != expected_revision:
        raise ValueError("the index changed; reload and preview again")
    return data["rows"]


def resolve(rows, selector):
    matches = [row for row in rows if selector in {row["key"], row.get("id"), opaque_key(row["key"])}]
    if len(matches) != 1:
        raise ValueError("record selector must identify exactly one existing record")
    return matches[0]


def edit_version(row, current, args):
    """Bind the preview to the selected record, workflow and requested operation."""
    proposal = {name: getattr(args, name) for name in
                ("state", "deadline", "deadline_time", "timezone", "completed_on", "confirmed_at",
                 "expected_state", "expected_revision")}
    payload = json.dumps([row, current, proposal], sort_keys=True, ensure_ascii=False)
    version = hashlib.sha256(payload.encode()).hexdigest()
    if args.expected_version is not None and args.expected_version != version:
        raise ValueError("review or proposed change differs from the preview; preview again")
    if args.expected_state or args.expected_revision is not None:
        if args.apply and not args.expected_version:
            raise ValueError("guarded changes require --expected-version from the preview")
        fresh, _ = apply_workflow([row], current)
        if fresh[0] != row or (args.expected_state and row["workflow"]["state"] != args.expected_state):
            raise ValueError("review state changed; reload and preview again")
        if row["workflow"]["state"] == "completed" and args.state == "open" and not args.deadline:
            raise ValueError("a new round requires a confirmed deadline")
        if args.completed_on is not None:
            actual = date.fromisoformat(iso_date(args.completed_on, "completed_on"))
            if actual > datetime.now(ZoneInfo(current["timezone"])).date():
                raise ValueError("submission date cannot be in the future")
        if args.deadline is not None:
            reminder_plan(args.deadline, current["timezone"], current["reminder_days"],
                          current["reminder_time"], deadline_time=args.deadline_time)
    return version


def update(root, args):
    support = root / "index tools"
    if support.is_symlink():
        raise ValueError("expected a local index tools directory")
    with open_archive_lock(support / ".index.lock") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        workflow_path = support / "review workflow.json"
        if workflow_path.is_symlink():
            raise ValueError("expected a local file for review workflow.json")
        old_bytes = workflow_path.read_bytes() if workflow_path.exists() else None
        current = validate_workflow(json.loads(old_bytes) if old_bytes else DEFAULTS)
        rows = index_rows(root, getattr(args, "expected_revision", None))
        now = args.confirmed_at or datetime.now(ZoneInfo(current["timezone"])).isoformat(timespec="seconds")
        if args.action == "confirm-existing":
            if args.apply and args.expected_snapshot != snapshot_token(rows):
                raise ValueError("the current key snapshot differs from the supplied preview token; preview again")
            changed = confirm_all_except(rows, current, args.open_id, args.deadline, now, args.expected_records)
        elif args.action in {"set-review", "adopt-calendar-event"}:
            row = resolve(rows, args.record)
            changed = current
            control = changed["records"].get(row["key"], {"state": row.get("workflow", {}).get("state", "needs_confirmation")})
            if args.action == "set-review":
                version = edit_version(row, current, args)
                if args.deadline_time and not args.deadline:
                    raise ValueError("--deadline-time also requires --deadline")
                if args.completed_on and args.state != "completed":
                    raise ValueError("--completed-on also requires --state completed")
                reopening = row["workflow"]["state"] == "completed" and args.state == "open"
                if reopening:
                    if not args.deadline:
                        raise ValueError("a new round requires a confirmed deadline")
                    new_native_round(control, now)
                if args.state:
                    control["state"] = args.state
                    prior_confirmation = control.get("confirmation")
                    next_confirmation = ({"basis": "user_confirmed", "confirmed_at": now,
                                          "completed_on": args.completed_on or (prior_confirmation or {}).get("completed_on"),
                                          "scope": "reviewer explicitly confirmed completion"}
                                         if args.state == "completed" else None)
                    if prior_confirmation and prior_confirmation != next_confirmation:
                        history = list(control.get("confirmation_history", []))
                        if not history or history[-1] != prior_confirmation:
                            history.append(prior_confirmation)
                        control["confirmation_history"] = history
                    control["confirmation"] = next_confirmation
                if args.deadline:
                    control["due_date"] = args.deadline
                    if reopening or args.deadline_time is not None or not args.expected_state:
                        control["deadline_time"] = args.deadline_time
                    control["deadline_recorded_at"] = now
                if args.timezone:
                    control["timezone"] = args.timezone
            else:
                control["calendar_binding"] = {"provider": "icloud", "calendar_id": args.calendar_id,
                                                "event_uid": args.event_uid, "owned": True}
                if args.notion_task_url:
                    control["calendar_binding"]["notion_task_url"] = args.notion_task_url
            control["updated_at"] = now
            changed["records"][row["key"]] = control
            changed = validate_workflow(changed)
        else:
            raise ValueError("unsupported action")
        frozen = {row["key"] for row in rows}
        preview = {"result": "preview", "archive_records": len(rows),
                   "snapshot_token": snapshot_token(rows),
                   "completed_confirmations": sum(item.get("state") == "completed" for key, item in changed["records"].items() if key in frozen),
                   "open_records": sum(item.get("state") == "open" for key, item in changed["records"].items() if key in frozen),
                   "new_records_are_not_automatically_confirmed": True}
        if args.action == "set-review":
            preview["version"] = version
        if not args.apply:
            print(json.dumps(preview, indent=2))
            return
        encoded = (json.dumps(changed, ensure_ascii=False, indent=2) + "\n").encode()
        if old_bytes == encoded:
            print(json.dumps(preview | {"result": "already saved"}, indent=2))
            return
        backup = support / "workflow backups"
        if backup.is_symlink():
            raise ValueError("expected a local workflow backup directory")
        backup.mkdir(mode=0o700, exist_ok=True)
        receipt = {"index_sha256": hashlib.sha256((root / "peer-review-index.html").read_bytes()).hexdigest(),
                   "previous_workflow_exists": old_bytes is not None, "confirmed_at": now,
                   "record_keys": sorted(frozen)}
        token = hashlib.sha256((old_bytes or b"no prior workflow") + encoded).hexdigest()[:16]
        destination = backup / ("before-" + token + ".json")
        if not destination.exists():
            write_atomic(destination, json.dumps({"workflow": json.loads(old_bytes) if old_bytes else None,
                                                  "snapshot": receipt}, ensure_ascii=False, indent=2) + "\n")
        if (workflow_path.read_bytes() if workflow_path.exists() else None) != old_bytes:
            raise ValueError("workflow changed concurrently; nothing saved")
        write_atomic(workflow_path, encoded.decode())
        if workflow_path.read_bytes() != encoded:
            raise ValueError("workflow write verification failed")
    try:
        subprocess.run([sys.executable, "-I", "-B", str(SOURCE / "build_index.py"), "--root", str(root),
                        "--timezone", changed["timezone"]], check=True, stdout=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError) as error:
        print(f"workflow saved; refresh the index before continuing: {error}", file=sys.stderr)
        sys.exit(2)
    print(json.dumps(preview | {"result": "saved, verified and rebuilt"}, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--apply", action="store_true", help="Save the already-authorised change; default previews counts only.")
    parser.add_argument("--confirmed-at", help="Timezone-aware confirmation timestamp, not actual submission date.")
    sub = parser.add_subparsers(dest="action", required=True)
    bulk = sub.add_parser("confirm-existing", help="Freeze the current set; confirm completion except one open review.")
    bulk.add_argument("--open-id", required=True)
    bulk.add_argument("--deadline", required=True)
    bulk.add_argument("--expected-records", type=int, required=True)
    bulk.add_argument("--expected-snapshot", help="Required with --apply: exact snapshot_token from the preview.")
    edit = sub.add_parser("set-review", help="Set a human decision or known deadline on one record.")
    edit.add_argument("--record", required=True, help="Current opaque key, archive key or exact manuscript ID.")
    edit.add_argument("--state", choices=["open", "completed", "needs_confirmation"])
    edit.add_argument("--expected-state", choices=["open", "completed", "needs_confirmation"],
                      help="Check the displayed state and preserve an unspecified cutoff time.")
    edit.add_argument("--expected-revision", help="Require the displayed index revision.")
    edit.add_argument("--expected-version", help="Require this exact single-review preview token.")
    edit.add_argument("--deadline")
    edit.add_argument("--deadline-time", help="Use only an explicitly confirmed HH:MM cutoff; otherwise null.")
    edit.add_argument("--timezone")
    edit.add_argument("--completed-on", help="Actual completion date only when known, never the confirmation date by default.")
    adopt = sub.add_parser("adopt-calendar-event", help="Bind an existing authorised due-date marker to prevent duplicates.")
    adopt.add_argument("--record", required=True)
    adopt.add_argument("--calendar-id", required=True)
    adopt.add_argument("--event-uid", required=True)
    adopt.add_argument("--notion-task-url")
    args = parser.parse_args()
    try:
        # Refresh before enumerating a frozen bulk set; index reads stay local.
        root = public_archive(args.root)
        subprocess.run([sys.executable, "-I", "-B", str(SOURCE / "build_index.py"), "--root", str(root)],
                       check=True, stdout=subprocess.DEVNULL)
        update(root, args)
    except (OSError, ValueError, OverflowError, subprocess.SubprocessError) as error:
        parser.exit(1, f"review workflow: {error}\n")


if __name__ == "__main__":
    main()
