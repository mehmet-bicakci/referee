"""Private human-confirmed lifecycle and minimal calendar handoff.

No remote calls, manuscript ingestion, AI service, or calendar credentials.
Source-derived evidence status is never promoted by a workflow confirmation.
"""

from copy import deepcopy
from datetime import date, datetime, time, timedelta
import hashlib
import json
import re
import secrets
from zoneinfo import ZoneInfo


DEFAULTS = {"version": 1, "timezone": "UTC",
            "reminder_days": [], "reminder_time": None, "records": {}}
STATES = {"open", "completed", "needs_confirmation"}


def opaque_key(key):
    return "pr-" + hashlib.sha256(key.encode("utf-8")).hexdigest()[:24]


def snapshot_token(rows):
    return hashlib.sha256(json.dumps(sorted(row["key"] for row in rows), ensure_ascii=False).encode()).hexdigest()


def iso_date(value, field):
    if not isinstance(value, str) or date.fromisoformat(value).isoformat() != value:
        raise ValueError(f"invalid {field}; use YYYY-MM-DD")
    return value


def timestamp(value, field):
    if not isinstance(value, str):
        raise ValueError(f"invalid {field}")
    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        raise ValueError(f"{field} requires an explicit timezone")
    return value


def new_native_round(record, confirmed_at):
    """Only explicit completed-to-open transitions call this; never infer from a filename."""
    timestamp(confirmed_at, "native round opened_at")
    prior = list(record.get("native_rounds", []))
    record["native_rounds"] = prior + [{"id": secrets.token_hex(12), "opened_at": confirmed_at}]


def setup_workflow(timezone="UTC", reminder_days=None, reminder_time=None):
    """Build fresh settings only. Never infer a schedule from the host or another archive."""
    if (reminder_days is None) != (reminder_time is None):
        raise ValueError("use --reminder-days and --reminder-time together")
    days = []
    if reminder_days is not None:
        parts = [part.strip() for part in reminder_days.split(",")]
        if not all(re.fullmatch(r"[0-9]{1,3}", part) for part in parts):
            raise ValueError("use comma-separated day offsets from 1 to 365")
        days = [int(part) for part in parts]
    return validate_workflow({"version": 1, "timezone": timezone,
                              "reminder_days": days, "reminder_time": reminder_time})


def validate_workflow(value):
    if not isinstance(value, dict) or value.get("version") != 1:
        raise ValueError("review workflow must have version 1")
    result = deepcopy(DEFAULTS) | deepcopy(value)
    ZoneInfo(result["timezone"])
    days = result["reminder_days"]
    if (not isinstance(days, list) or len(days) > 8 or
            any(type(day) is not int or not 1 <= day <= 365 for day in days)):
        raise ValueError("reminder_days must contain at most eight integer offsets from 1 to 365")
    result["reminder_days"] = sorted(set(days), reverse=True)
    reminder_time = result["reminder_time"]
    if days or reminder_time is not None:
        if not isinstance(reminder_time, str) or not re.fullmatch(r"(?:[01][0-9]|2[0-3]):[0-5][0-9]", reminder_time):
            raise ValueError("reminder_time must use 24-hour HH:MM")
    if not isinstance(result["records"], dict):
        raise ValueError("review workflow records must be an object")
    for key, record in result["records"].items():
        if not isinstance(key, str) or not key or not isinstance(record, dict):
            raise ValueError("invalid review workflow record")
        if record.get("state") not in STATES:
            raise ValueError("invalid workflow state")
        if record.get("due_date") is not None:
            iso_date(record["due_date"], "due_date")
        ZoneInfo(record.get("timezone", result["timezone"]))
        cutoff = record.get("deadline_time")
        if cutoff is not None:
            if not isinstance(cutoff, str) or len(cutoff) != 5:
                raise ValueError("deadline_time must be HH:MM or null")
            time.fromisoformat(cutoff)
        confirmation = record.get("confirmation")
        if confirmation is not None:
            if not isinstance(confirmation, dict) or confirmation.get("basis") != "user_confirmed":
                raise ValueError("workflow confirmation must remain explicitly user_confirmed")
            timestamp(confirmation.get("confirmed_at"), "confirmed_at")
            if confirmation.get("completed_on") is not None:
                iso_date(confirmation["completed_on"], "completed_on")
        if record["state"] == "completed" and confirmation is None:
            raise ValueError("manual completion requires a dated human confirmation")
        if record.get("updated_at") is not None:
            timestamp(record["updated_at"], "updated_at")
        if record.get("deadline_recorded_at") is not None:
            timestamp(record["deadline_recorded_at"], "deadline_recorded_at")
        native_rounds = record.get("native_rounds", [])
        if not isinstance(native_rounds, list):
            raise ValueError("native review rounds must be a list")
        round_ids = set()
        for item in native_rounds:
            if (not isinstance(item, dict) or set(item) != {"id", "opened_at"} or
                    not isinstance(item["id"], str) or re.fullmatch(r"[a-f0-9]{24}", item["id"]) is None or
                    item["id"] in round_ids):
                raise ValueError("invalid or duplicate native review round")
            timestamp(item["opened_at"], "native round opened_at")
            round_ids.add(item["id"])
        binding = record.get("calendar_binding")
        if binding is not None:
            allowed = {"provider", "calendar_id", "event_uid", "notion_task_url", "owned"}
            if (not isinstance(binding, dict) or set(binding) - allowed or
                    binding.get("provider") != "icloud" or binding.get("owned") is not True or
                    not all(isinstance(binding.get(name), str) and binding[name] for name in ("calendar_id", "event_uid"))):
                raise ValueError("calendar binding requires an explicitly adopted owned icloud event")
    return result


def apply_workflow(rows, value):
    config = validate_workflow(value)
    answer = []
    for source in rows:
        row = deepcopy(source)
        control = config["records"].get(row["key"])
        if control:
            state = control["state"]
            basis = "user_confirmed" if control.get("confirmation") else "recorded_workflow"
        elif row["status"] in {"Submitted (verified)", "Service certified"}:
            state, basis = "completed", "documented_service"
        elif row["status"] == "Submitted (reported)":
            state, basis = "completed", "source_reported"
        elif row["status"] == "Assigned":
            state, basis = "open", "source_assignment"
        else:
            state, basis = "needs_confirmation", "source_evidence_only"
        control = control or {}
        row["workflow"] = {
            "state": state, "basis": basis, "review_key": opaque_key(row["key"]),
            "due_date": control.get("due_date"),
            "deadline_time": control.get("deadline_time"),
            "timezone": control.get("timezone", config["timezone"]),
            "confirmation": control.get("confirmation"),
            "calendar_binding": control.get("calendar_binding"),
            "updated_at": control.get("updated_at"),
            "deadline_recorded_at": control.get("deadline_recorded_at"),
        }
        answer.append(row)
    return answer, config


def workflow_summary(rows):
    return {
        "completed": sum(row["workflow"]["state"] == "completed" for row in rows),
        "open": sum(row["workflow"]["state"] == "open" for row in rows),
        "needs_confirmation": sum(row["workflow"]["state"] == "needs_confirmation" for row in rows),
        "user_confirmed_completed": sum(row["workflow"]["state"] == "completed" and
                                        row["workflow"]["basis"] == "user_confirmed" for row in rows),
    }


def reminder_plan(due_date, timezone, offsets, reminder_time, now=None, deadline_time=None):
    """All-day events begin at midnight; reminder instants are explicit local times.

    now filters elapsed alerts for consumers creating/updating a native calendar
    event. Dates preserve the chosen local clock time in the named zone.
    """
    due = date.fromisoformat(iso_date(due_date, "due_date"))
    zone = ZoneInfo(timezone)
    start = datetime.combine(due, time.fromisoformat(deadline_time) if deadline_time else time.min, zone)
    if now is not None and now.tzinfo is None:
        raise ValueError("now must be timezone-aware")
    if not offsets:
        return []
    hour = time.fromisoformat(reminder_time)
    result = []
    for days in sorted(set(offsets), reverse=True):
        at = datetime.combine(due - timedelta(days=days), hour, zone)
        if now is not None and at.timestamp() <= now.timestamp():
            continue
        # Native calendar duration alarms are elapsed minutes, including DST.
        minutes = int((start.timestamp() - at.timestamp()) / 60)
        result.append({"days_before": days, "at": at.isoformat(timespec="seconds"),
                       "minutes_before": minutes})
    return result


def select_native_alerts(alerts, now, limit=2):
    """Keep the next warning and final warning; daily sync rolls intermediate alerts in."""
    if now.tzinfo is None or type(limit) is not int or limit < 1:
        raise ValueError("native alert selection needs an aware time and positive integer limit")
    future = sorted((item for item in alerts if datetime.fromisoformat(item["at"]).timestamp() > now.timestamp()),
                    key=lambda item: item["at"])
    if len(future) <= limit:
        return future
    if limit == 1:
        return future[:1]
    return future[:limit - 1] + future[-1:]


def calendar_payload(rows, config, source_revision):
    """Only opaque keys, workflow state, dates, and human-confirmation provenance."""
    opened, closed, undated = [], [], []
    for row in sorted(rows, key=lambda item: item["workflow"]["review_key"]):
        work = row["workflow"]
        common = {"review_key": work["review_key"], "state": work["state"],
                  "workflow_updated_at": work.get("updated_at")}
        if work.get("calendar_binding"):
            common["calendar_binding"] = work["calendar_binding"]
        if work["state"] == "completed":
            confirmation = work.get("confirmation")
            # Free-text provenance, local keys, titles, and source paths are excluded.
            safe = ({"basis": "user_confirmed", "confirmed_at": confirmation["confirmed_at"],
                     "completed_on": confirmation.get("completed_on")} if confirmation else
                    {"basis": work["basis"], "confirmed_at": None, "completed_on": None})
            closed.append(common | {"confirmation": safe})
        elif work["state"] == "open":
            if not work["due_date"]:
                undated.append(common)
                continue
            opened.append(common | {
                "label": "peer review deadline", "due_date": work["due_date"],
                "deadline_time": work["deadline_time"],
                "deadline_time_confirmed": work["deadline_time"] is not None,
                "deadline_recorded_at": work.get("deadline_recorded_at"),
                "timezone": work["timezone"],
                "deadline_uid": work["review_key"] + "@peer-review-index.local",
                "completion": None,
                "alerts": reminder_plan(work["due_date"], work["timezone"],
                                        config["reminder_days"], config["reminder_time"],
                                        deadline_time=work["deadline_time"]),
            })
    return {"version": 1, "source_revision": source_revision,
            "timezone": config["timezone"], "reminder_days": config["reminder_days"],
            "reminder_time": config["reminder_time"],
            "open_reviews": opened, "closed_reviews": closed, "undated_open_reviews": undated,
            "sync_policy": {"one_event_per_review": True, "skip_elapsed_alerts": True,
                            "max_native_alerts": 2, "native_alert_selection": "next_and_final",
                            "preserve_user_event_history": True, "no_messages_to_others": True}}


def snapshot_document(payload, previous, generated_at):
    """Stable revision; heartbeat refreshes generation time once each local day."""
    revision = hashlib.sha256(json.dumps(payload, sort_keys=True, ensure_ascii=False).encode()).hexdigest()
    if previous.get("revision") == revision and previous.get("generated_at", "")[:10] == generated_at[:10]:
        return previous
    return payload | {"revision": revision, "generated_at": generated_at}


def confirm_all_except(rows, config, open_id, due_date, confirmed_at, expected_records):
    """A frozen set of existing records: never auto-confirms future intake."""
    if len(rows) != expected_records or len({row["key"] for row in rows}) != len(rows):
        raise ValueError("archive count or unique keys differ from the approved snapshot")
    active = [row for row in rows if row.get("id") == open_id]
    if len(active) != 1:
        raise ValueError("the remaining open review must match exactly one current record")
    timestamp(confirmed_at, "confirmed_at")
    iso_date(due_date, "due_date")
    updated = validate_workflow(config)
    for row in rows:
        prior = updated["records"].get(row["key"], {})
        history = list(prior.get("confirmation_history", []))
        previous_confirmation = prior.get("confirmation")
        next_confirmation = (None if row["key"] == active[0]["key"] else {
            "basis": "user_confirmed", "confirmed_at": confirmed_at,
            "completed_on": (previous_confirmation or {}).get("completed_on"),
            "scope": "reviewed/submitted or completion confirmed by the reviewer"})
        if previous_confirmation and previous_confirmation != next_confirmation and (not history or history[-1] != previous_confirmation):
            history.append(deepcopy(previous_confirmation))
        if row["key"] == active[0]["key"]:
            old_state = row.get("workflow", {}).get("state") or prior.get("state")
            if old_state == "completed":
                new_native_round(prior, confirmed_at)
            updated["records"][row["key"]] = prior | {
                "state": "open", "due_date": due_date, "deadline_time": None,
                "deadline_recorded_at": confirmed_at,
                "timezone": updated["timezone"], "confirmation": None,
                "confirmation_history": history, "updated_at": confirmed_at}
        else:
            updated["records"][row["key"]] = prior | {
                "state": "completed", "confirmation": next_confirmation,
                "confirmation_history": history, "updated_at": confirmed_at}
    return validate_workflow(updated)
