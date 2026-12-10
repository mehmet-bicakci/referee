#!/usr/bin/env python3
"""Manage human decisions in a private archive; preview unless --apply is supplied."""

import argparse
from datetime import datetime
import fcntl
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
from zoneinfo import ZoneInfo

from review_workflow import DEFAULTS, confirm_all_except, opaque_key, snapshot_token, validate_workflow
from build_index import write_atomic, open_archive_lock


SOURCE = Path(__file__).resolve().parent


def index_snapshot(root):
    text = (root / "Peer-Review-Index.html").read_text(encoding="utf-8")
    found = re.search(r'<script\b[^>]*\bid=["\']index-data["\'][^>]*>([\s\S]*?)</script>', text)
    if not found:
        raise ValueError("index data not found; rebuild before editing workflow")
    return json.loads(found[1])


def decision_version(index, row, old_bytes, args):
    """Bind the preview to the input snapshot and requested edit, excluding generated timestamps."""
    decision = {
        "revision": index["revision"], "record": row["key"],
        "workflow": hashlib.sha256(old_bytes).hexdigest() if old_bytes is not None else None,
        "state": args.state, "deadline": args.deadline, "deadline_time": args.deadline_time,
        "timezone": args.timezone, "completed_on": args.completed_on, "confirmed_at": args.confirmed_at,
    }
    return hashlib.sha256(json.dumps(decision, sort_keys=True).encode()).hexdigest()


def resolve(rows, selector):
    matches = [row for row in rows if selector in {row["key"], row.get("id"), opaque_key(row["key"])}]
    if len(matches) != 1:
        raise ValueError("record selector must identify exactly one existing record")
    return matches[0]


def update(root, args):
    support = root / "Index Tools"
    with open_archive_lock(support / ".index.lock") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        workflow_path = support / "Review Workflow.json"
        if workflow_path.is_symlink():
            raise ValueError("expected a local file for Review Workflow.json")
        old_bytes = workflow_path.read_bytes() if workflow_path.exists() else None
        current = validate_workflow(json.loads(old_bytes) if old_bytes else DEFAULTS)
        index = index_snapshot(root)
        rows = index["rows"]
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
                if args.expected_revision is not None and args.expected_revision != index["revision"]:
                    raise ValueError("the index revision changed; refresh and preview again")
                if args.expected_state is not None and args.expected_state != control["state"]:
                    raise ValueError("the review state changed; refresh and preview again")
                version = decision_version(index, row, old_bytes, args)
                if args.expected_version is not None and args.expected_version != version:
                    raise ValueError("the workflow or requested change differs from the preview; preview again")
                if args.apply and (args.expected_revision or args.expected_state) and not args.expected_version:
                    raise ValueError("guarded saves require --expected-version from the preview")
                if args.deadline_time and not args.deadline:
                    raise ValueError("--deadline-time also requires --deadline")
                if args.completed_on and args.state != "completed":
                    raise ValueError("--completed-on also requires --state completed")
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
        backup = support / "Workflow Backups"
        if backup.is_symlink():
            raise ValueError("expected a local workflow backup directory")
        backup.mkdir(mode=0o700, exist_ok=True)
        receipt = {"index_sha256": hashlib.sha256((root / "Peer-Review-Index.html").read_bytes()).hexdigest(),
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
    subprocess.run([sys.executable, str(SOURCE / "build_index.py"), "--root", str(root),
                    "--timezone", changed["timezone"]], check=True, stdout=subprocess.DEVNULL)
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
    edit.add_argument("--expected-state", choices=["open", "completed", "needs_confirmation"])
    edit.add_argument("--expected-revision", help="Reject an index newer than the one the reviewer saw.")
    edit.add_argument("--expected-version", help="Use the preview version to guard --apply against stale edits.")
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
        root = args.root.resolve()
        subprocess.run([sys.executable, str(SOURCE / "build_index.py"), "--root", str(root)], check=True, stdout=subprocess.DEVNULL)
        update(root, args)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        parser.exit(1, f"review workflow: {error}\n")


if __name__ == "__main__":
    main()
