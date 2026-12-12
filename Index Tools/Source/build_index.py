#!/usr/bin/env python3
"""build the local index for referee from the archive and the New Reviews folder."""

import argparse
from collections import defaultdict
from contextlib import contextmanager
from datetime import datetime
from email import policy
from email.parser import BytesParser
import fcntl
from html.parser import HTMLParser
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unicodedata
from xml.etree import ElementTree
from zipfile import BadZipFile, ZipFile
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError


INBOX = "New Reviews"
TOOLS = "Index Tools"
YEAR = re.compile(r"20[0-9]{2}")
FORMATS = {".pdf", ".doc", ".docx", ".rtf", ".txt", ".md", ".eml", ".html"}
DATALESS = 0x40000000  # macOS File Provider placeholder
CACHE_VERSION = 5
SOURCE = Path(__file__).resolve().parent
if str(SOURCE) not in sys.path:
    sys.path.insert(0, str(SOURCE))
from review_workflow import (DEFAULTS, apply_workflow, calendar_payload,
                             snapshot_document, workflow_summary)
HEADER_LIMIT = 12500
STATUS = (
    "Materials only", "Assigned", "Review recorded",
    "Submitted (reported)", "Service certified", "Submitted (verified)",
)
AERA = re.compile(r"\bAERA[ -]?(\d{2}|20\d{2})[\s_-]*(?:proceeding[ _-]*)?(\d{6,})\b", re.I)
EDITORIAL = re.compile(r"(?<!\w)[A-Z]{2,10}(?:-[A-Z]{1,4})?-(?:\d{2,4}-){1,2}[A-Z]?\d{1,9}(?!\d)", re.I)
VENUES = {
    "AERJ": "African Educational Research Journal",
    "AIA": "Advances in Autism",
    "CBER": "British Educational Research Journal",
    "JEG": "Journal for the Education of the Gifted",
    "PONE": "PLOS ONE",
    "SO": "SAGE Open",
    "STEME": "STEM Education",
    "UGTI": "Gifted & Talented International",
}


def clean(value):
    return " ".join(str(value or "").replace("\x07", " ").split()).strip()


def canonical_id(value, allow_freeform=False):
    aera = AERA.search(value)
    if aera:
        return f"AERA {2000 + int(aera[1]) if len(aera[1]) == 2 else aera[1]} · {aera[2]}"
    aera_index = re.fullmatch(r"AERA (20\d{2}) · (\d{6,})", clean(value), re.I)
    if aera_index:
        return f"AERA {aera_index[1]} · {aera_index[2]}"
    editorial = EDITORIAL.search(value)
    if editorial:
        return editorial[0].upper()
    steme = re.search(r"\bsteme-(\d+)\b", value, re.I)
    if steme:
        return f"STEME-{steme[1]}"
    dergipark = re.search(r"\b(\d{6,})-AUTHOR\b", value, re.I)
    if dergipark:
        return dergipark[1]
    if allow_freeform and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9./_-]{1,55}", clean(value)):
        return re.sub(r"[._-]?R\d+$", "", clean(value), flags=re.I).upper()
    return ""


def field(lines, label):
    for i, line in enumerate(lines):
        match = re.fullmatch(rf"(?:{label})\s*:\s*(.*)", line, re.I)
        if match and match[1]:
            return match[1]
        if match and i + 1 < len(lines):
            following = lines[i + 1]
            if not re.match(r"^[^:]{2,28}:\s*", following):
                return following
    return ""


def valid_title(value):
    text = clean(value)
    if not 5 <= len(text) <= 275 or not any(c.isalpha() for c in text):
        return ""
    if re.search(r"^(?:abstract|microsoft word|untitled|for peer review|personal\s+—|type of the paper)\b", text, re.I):
        return ""
    return text


def date_value(text):
    value = clean(text)
    for fmt in ("%Y-%m-%d", "%d-%b-%Y", "%d-%B-%Y", "%d %B %Y", "%d %b %Y", "%B %d, %Y", "%b %d, %Y", "%d.%m.%Y"):
        try:
            result = datetime.strptime(value, fmt).date()
        except ValueError:
            continue
        if 2000 <= result.year <= 2099:
            return result.isoformat()
    return ""


def recommendation(text):
    value = clean(text).casefold().strip(".")
    return {
        "accept": "Accept", "accept as is": "Accept", "reject": "Reject",
        "major revision": "Major revision", "requires major revision": "Major revision",
        "minor revision": "Minor revision", "requires minor revision": "Minor revision",
        "revise and resubmit": "Revise and resubmit", "accept with revisions": "Accept with revisions",
    }.get(value, "")


def title_from_header(lines, embedded, paper_id, venue):
    explicit = field(lines[:30], r"full title|manuscript title|submission title|paper title|proposal title|title|makale başlığı")
    if valid_title(explicit):
        return valid_title(explicit)
    if paper_id.startswith("AERA "):
        # Conference files sometimes begin directly with the abstract, so require a heading boundary.
        start = [line for line in lines[:10] if not re.fullmatch(r"\d+|AERA Proposal", line, re.I)]
        for stop, line in enumerate(start[:6]):
            if re.match(r"^(?:Abstract|Objectives?|Purposes?|Background|Research Objectives|1[. ]+Purposes?)(?:$|\s*:|\s*$)", line, re.I):
                if 0 < stop <= 3:
                    return valid_title(" ".join(start[:stop]))
                break
        return ""
    if lines and venue and lines[0].casefold() == venue.casefold():
        cover = []
        for line in lines[1:9]:
            if line.casefold() == venue.casefold() or re.match(r"^(?:Abstract:|Journal:|Manuscript (?:ID|Type)|For Peer Review)", line, re.I):
                compact = re.search(r"Keywords:\s*(.+)", line, re.I)
                if not cover and compact:
                    cover.append(compact[1])
                    continue
                break
            cover.append(line)
        return valid_title(" ".join(cover))
    if lines and len(lines) > 1 and re.match(r"^(abstract|öz)\b", lines[1], re.I):
        return valid_title(lines[0])
    if embedded.casefold() not in {"reviewer certificate", "proof and print reviewer comments", "editorial manager®"}:
        return valid_title(embedded)
    return ""


def inspect(path, text_lines, embedded):
    lines = [line for line in (clean(line) for line in text_lines) if line]
    header = "\n".join(lines[:28])
    name = path.stem
    declaration = path.suffix.lower() in {".txt", ".md"} and bool(
        re.search(r"^Peer Review Entry\s*$", header, re.I | re.M)
        or (field(lines, r"venue|journal|conference") and field(lines, r"status"))
    )
    reported_id = field(lines[:38], r"manuscript (?:id|number)|submission (?:id|number)|proposal id|paper id|review id")
    from_header = canonical_id(reported_id, allow_freeform=True)
    detected_id = from_header or canonical_id(name)
    if not detected_id and lines:
        compact_id = re.search(r"\bManuscript (?:ID|Number)\s+([A-Za-z0-9./_-]+)", header, re.I)
        if compact_id:
            detected_id = canonical_id(compact_id[1], allow_freeform=True)
    if not detected_id and re.search(r"Manuscript ID", header, re.I):
        detected_id = next((value for line in lines[:18] if (value := canonical_id(line))), "")
    prefix = detected_id.partition("-")[0]
    conference = re.match(r"AERA (20\d{2}) ·", detected_id)
    venue = VENUES.get(prefix, "")
    explicit_venue = field(lines[:24], r"venue|journal|conference")
    if explicit_venue and not re.match(r"^Manuscript ID|^[^:]{0,14}:\s*$", explicit_venue, re.I):
        venue = explicit_venue[:160]
    if conference:
        venue = f"AERA Annual Meeting {conference[1]}"
    kind = {"journal": "Journal", "conference": "Conference", "other": "Other"}.get(
        field(lines[:24], "type|review type").casefold(),
        "Conference" if conference or field(lines[:24], "conference") else ("Journal" if venue else "")
    )
    title = title_from_header(lines, clean(embedded), detected_id, venue)
    output = {"id": detected_id, "title": title, "venue": venue, "kind": kind}

    if declaration:
        if not (detected_id or title or venue):
            return output | {"blank_template": True}
        state = field(lines[:35], r"status").casefold()
        output["status"] = {
            "submitted": "Submitted (reported)", "reviewed": "Review recorded",
            "assigned": "Assigned", "in progress": "Assigned", "pending": "Assigned",
            "materials only": "Materials only",
        }.get(state, "Materials only")
        output["date"] = date_value(field(lines[:35], r"review date|submitted on"))
        output["recommendation"] = recommendation(field(lines[:35], "recommendation"))
        output["title_rank"] = 4
        output["declared"] = True
        return output

    returned = date_value(field(lines[:60], r"date review returned|review returned on|review submitted on|date review submitted"))
    portal_export = "scholarone manuscripts" in (clean(embedded) + " " + name).casefold()
    suffix = path.suffix.lower()
    receipt_context = suffix == ".eml" or (
        suffix in {".pdf", ".html"} and re.search(
            r"\b(?:review receipt|review confirmation|review acknowledgement|review acknowledgment|"
            r"review submission confirmation|peer review submitted)\b",
            " ".join((clean(embedded), name.replace("_", " ").replace("-", " "), *lines[:8])), re.I
        )
    )
    confirmation = receipt_context and re.search(
        r"^(?:thank you for (?:submitting|completing|returning) your (?:peer )?review\b|"
        r"your (?:peer )?review (?:has been |was )?(?:successfully )?(?:submitted|received)\b|"
        r"review submission (?:has been )?confirmed\b)", header, re.I | re.M
    )
    if (portal_export and returned and detected_id and suffix in {".pdf", ".html"}) or confirmation:
        output["status"] = "Submitted (verified)"
        output["date"] = returned or date_value(field(lines[:38], r"date submitted|submitted on|review date"))
        if not title and portal_export:
            marker = next((i for i, line in enumerate(lines[:8]) if line == "Reviewer Affiliation"), 0)
            if marker:
                output["title"] = valid_title(" ".join(lines[:marker]))
    elif re.search(r"\breviewer recommendation and comments\b|\bproof and print reviewer comments\b",
                   header + " " + name, re.I):
        output["status"] = "Review recorded"
    elif suffix == ".eml":
        accepted = re.search(
            r"^(?:thank you for (?:agreeing to review|accepting (?:our |the )?invitation to review)|"
            r"you have (?:agreed to review|accepted (?:our |the )?invitation to review|accepted to review))\b",
            header, re.I | re.M,
        )
        if accepted:
            output.update(status="Assigned", assignment_confirmed=True)
        elif re.search(r"\breview invitation\b|\binvitation to review\b|\binvite you to review\b", header, re.I):
            output["invited"] = True
    result = recommendation(field(lines[:45], r"recommendation|overall recommendation|reviewer recommendation"))
    if not result and portal_export:
        for i, line in enumerate(lines[:65]):
            if re.fullmatch(r"(?:Recommendation)+", line, re.I) and i + 1 < len(lines):
                result = recommendation(lines[i+1])
                if result:
                    break
    if not result and detected_id.startswith("AERA "):
        result = recommendation(re.split(r"\s*:\s*", name, maxsplit=1)[0])
    if result and (output.get("status") or detected_id.startswith("AERA ")):
        output["recommendation"] = result
        output.setdefault("status", "Review recorded")
    return output


def archive_paths(root):
    def report_error(error):
        raise error

    for folder in sorted(root.iterdir()):
        if folder.is_symlink() or not folder.is_dir() or not (YEAR.fullmatch(folder.name) or folder.name == INBOX):
            continue
        for directory, subdirs, names in os.walk(folder, onerror=report_error):
            subdirs[:] = sorted(x for x in subdirs if not x.startswith(".") and not x.casefold().endswith("-figures")
                                and not (Path(directory) / x).is_symlink())
            for name in sorted(names):
                path = Path(directory) / name
                if (not name.startswith((".", "~$")) and path.suffix.lower() in FORMATS
                        and not path.is_symlink() and path.is_file()):
                    yield path


class DocumentHTML(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.parts = []
        self.ignored = 0

    def handle_starttag(self, tag, attrs):
        if tag in {"script", "style", "template", "blockquote"}:
            self.ignored += 1
        if tag in {"br", "p", "div", "tr", "h1", "h2", "h3", "li"} and not self.ignored:
            self.parts.append("\n")

    def handle_endtag(self, tag):
        if tag in {"script", "style", "template", "blockquote"} and self.ignored:
            self.ignored -= 1
        elif tag in {"p", "div", "td", "li"} and not self.ignored:
            self.parts.append("\n")

    def handle_data(self, data):
        if not self.ignored:
            self.parts.append(data)


def html_text(source):
    parser = DocumentHTML()
    parser.feed(source[:HEADER_LIMIT * 6])
    return "".join(parser.parts)[:HEADER_LIMIT]


def docx_text(path):
    with ZipFile(path) as archive:
        member = archive.getinfo("word/document.xml")
        if member.file_size > 8 * 1024 * 1024:
            raise ValueError("Word document XML exceeds the reading limit")
        data = archive.read(member)
    if b"<!DOCTYPE" in data or b"<!ENTITY" in data:
        raise ValueError("Word document contains a DTD")
    root = ElementTree.fromstring(data)
    paragraphs = ("".join(t.text or "" for t in paragraph.findall(".//{*}t"))
                  for paragraph in root.findall(".//{*}p"))
    return "\n".join(paragraphs)[:HEADER_LIMIT]


def read_text(path):
    ext = path.suffix.lower()
    if ext in {".doc", ".docx", ".rtf"} and Path("/usr/bin/textutil").is_file():
        output = subprocess.run(["/usr/bin/textutil", "-convert", "txt", "-stdout", "-noload", str(path)],
                                check=True, capture_output=True, timeout=12)
        return output.stdout.decode("utf-8", errors="replace")[:HEADER_LIMIT]
    if ext == ".docx":
        return docx_text(path)
    if ext in {".doc", ".rtf"}:
        raise ValueError("reading this format requires macOS textutil")
    if ext == ".eml":
        with path.open("rb") as stream:
            message_bytes = stream.read(16 * 1024 * 1024 + 1)
        if len(message_bytes) > 16 * 1024 * 1024:
            raise ValueError("email exceeds the reading limit")
        message = BytesParser(policy=policy.default).parsebytes(message_bytes)
        part = message.get_body(preferencelist=("plain", "html"))
        body = part.get_content() if part else ""
        if part and part.get_content_subtype() == "html":
            body = html_text(body)
        lines = ["Subject: " + str(message.get("Subject", ""))]
        for line in body[:HEADER_LIMIT].splitlines():
            if re.match(r"^(?:-{2,}\s*(?:original message|forwarded message)|on .+ wrote:)\s*-*$", line.strip(), re.I):
                break
            if not line.lstrip().startswith(">"):
                lines.append(line)
        return "\n".join(lines)
    with path.open(encoding="utf-8-sig", errors="replace") as stream:
        value = stream.read(HEADER_LIMIT * 6 if ext == ".html" else HEADER_LIMIT)
    return html_text(value) if ext == ".html" else value


def pdf_batch(helper, paths, timeout=25):
    if not helper:
        return {}
    if Path(helper).name == "pdftotext":
        result = {}
        for path in paths:
            try:
                run = subprocess.run([helper, "-f", "1", "-l", "3", "-enc", "UTF-8", str(path), "-"],
                                     text=True, errors="replace", check=True, capture_output=True, timeout=12)
                result[str(path)] = {"readable": True, "pages": [run.stdout[:HEADER_LIMIT]]}
            except (OSError, subprocess.SubprocessError):
                continue
        return result
    try:
        result = subprocess.run([helper], input=json.dumps([str(p) for p in paths]),
                                text=True, check=True, capture_output=True, timeout=timeout)
        headers = json.loads(result.stdout)
        if not isinstance(headers, dict):
            raise ValueError("invalid PDF reader output")
        return {
            path: header for path, header in headers.items()
            if isinstance(header, dict) and isinstance(header.get("title", ""), str)
            and isinstance(header.get("pages", []), list)
            and all(isinstance(page, str) for page in header.get("pages", []))
        }
    except (OSError, subprocess.SubprocessError, ValueError):
        if len(paths) == 1:
            return {}
        midpoint = len(paths) // 2
        return pdf_batch(helper, paths[:midpoint], 9) | pdf_batch(helper, paths[midpoint:], 9)


def read_json(path, fallback):
    if path.is_symlink():
        raise ValueError(f"expected a local file for {path.name}")
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return fallback


def fingerprint(stat):
    return [stat.st_ino, stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns, getattr(stat, "st_flags", 0)]


def same_contents(left, right):
    # iCloud offloading changes flags and ctime while preserving the content identity.
    return left[:3] == right[:3]


def ambiguous_email_assignment(path, entry):
    metadata = entry["metadata"]
    return (path.suffix.lower() == ".eml" and metadata.get("status") == "Assigned"
            and not metadata.get("assignment_confirmed"))


def read_entries(root, helper, cache_file):
    cached = read_json_safe(cache_file)
    version = cached.get("version")
    cached_files = cached.get("files")
    preserved = {}
    if version in (3, 4, CACHE_VERSION) and isinstance(cached_files, dict):
        preserved = {
            name: entry for name, entry in cached_files.items()
            if isinstance(entry, dict) and isinstance(entry.get("metadata"), dict)
            and isinstance(entry.get("fingerprint"), list) and len(entry["fingerprint"]) >= 3
        }
    previous = preserved if version == CACHE_VERSION else {}
    documents = {}
    next_cache = {}
    pending_pdfs = []
    def unavailable(path, rel, version, problem):
        saved = preserved.get(rel)
        if saved and same_contents(saved["fingerprint"], version):
            next_cache[rel] = saved
            metadata = saved["metadata"]
            if ambiguous_email_assignment(path, saved):
                metadata = metadata | {"status": "Materials only", "assignment_unconfirmed": True}
            return metadata | {"problem": problem, "retained": True, "fingerprint": version}
        return inspect(path, [], "") | {"problem": problem, "fingerprint": version}

    for path in archive_paths(root):
        rel = path.relative_to(root).as_posix()
        try:
            version = fingerprint(path.stat())
        except FileNotFoundError:
            continue
        if version[4] & DATALESS:
            documents[rel] = unavailable(path, rel, version, "file is in iCloud")
        elif (rel in previous and previous[rel]["fingerprint"] == version
              and not ambiguous_email_assignment(path, previous[rel])):
            documents[rel] = previous[rel]["metadata"]
            next_cache[rel] = previous[rel]
        elif path.suffix.lower() == ".pdf":
            pending_pdfs.append((path, rel, version))
        else:
            try:
                meta = inspect(path, read_text(path).splitlines(), "")
                documents[rel] = meta
                next_cache[rel] = {"fingerprint": version, "metadata": meta}
            except (OSError, ValueError, LookupError, TypeError, BadZipFile, ElementTree.ParseError, subprocess.SubprocessError):
                documents[rel] = unavailable(path, rel, version, "text could not be read")
    for offset in range(0, len(pending_pdfs), 12):
        batch = pending_pdfs[offset:offset+12]
        pdfs = pdf_batch(helper, [row[0] for row in batch])
        for path, rel, version in batch:
            header = pdfs.get(str(path), {})
            pages = header.get("pages") or []
            meta = inspect(path, "\n".join(pages).splitlines(), header.get("title", ""))
            if not header.get("readable") or not any(page.strip() for page in pages):
                meta = unavailable(path, rel, version, "no readable PDF text" if helper else "PDF reader unavailable")
            else:
                next_cache[rel] = {"fingerprint": version, "metadata": meta}
            documents[rel] = meta
    return documents, {"version": CACHE_VERSION, "files": next_cache}


def group_key(rel):
    parts = Path(rel).parts
    if len(parts) > 2:
        return "/".join(parts[:2])
    if parts[0] == INBOX:
        # An adjacent one-file entry sheet can use the same basename with a .txt suffix.
        name = re.sub(r"[-_ ](?:confirmation|receipt|review)$", "", Path(rel).stem, flags=re.I)
        return f"{INBOX}/{name.casefold()}"
    return rel


def link_data(path, meta):
    return {key: value for key, value in {"path": path, "status": meta.get("status"),
            "date": meta.get("date"), "recommendation": meta.get("recommendation"),
            "note": meta.get("note"), "problem": meta.get("problem"),
            "retained": meta.get("retained")}.items() if value}


def assemble(documents, overrides):
    folder_rules = {unicodedata.normalize("NFC", k): v for k, v in overrides.get("folders", {}).items()}
    file_rules = {unicodedata.normalize("NFC", k): v for k, v in overrides.get("files", {}).items()}
    by_folder = defaultdict(list)
    shared = []
    for rel, extracted in documents.items():
        if extracted.get("blank_template"):
            continue
        group = group_key(rel)
        rules = folder_rules.get(unicodedata.normalize("NFC", group), {})
        specific = file_rules.get(unicodedata.normalize("NFC", rel), {})
        # Legacy watchers also understand the saved metadata fields. The current
        # builder verifies their source fingerprint before using them as a fallback.
        recovery = specific.get("recovered")
        if recovery:
            explicit = {k: v for k, v in specific.items()
                        if k not in recovery["fields"] or k in recovery["explicit"]}
            if extracted.get("problem") and same_contents(extracted.get("fingerprint", []), recovery["fingerprint"]):
                specific = specific | {"retained": True}
            else:
                specific = explicit
        meta = extracted | specific
        if "date" in meta:
            meta["date"] = date_value(meta["date"])
        for key in ("venue", "kind"):
            if not meta.get(key) and rules.get(key):
                meta[key] = rules[key]
        if "title" in specific:
            meta["title_rank"] = 5
        if rules.get("id"):
            meta["id"] = rules["id"]
        if meta.get("role") == "shared":
            shared.append(link_data(rel, meta))
        else:
            by_folder[group].append((rel, meta))

    by_paper = defaultdict(list)
    for group, files in by_folder.items():
        known = {meta["id"] for path, meta in files if meta.get("id")}
        for rel, meta in files:
            paper_id = meta.get("id")
            if not paper_id and len(known) == 1:
                paper_id = next(iter(known))
            if not paper_id and len(known) > 1:
                shared.append(link_data(rel, meta))
                continue
            by_paper[paper_id or ("folder", group)].append((rel, meta, group))

    resolved = {}
    for identity, records in by_paper.items():
        known_venues = {clean(meta.get("venue")).casefold() for _, meta, _ in records if meta.get("venue")}
        known_prefix = isinstance(identity, str) and (
            identity.partition("-")[0] in VENUES or identity.startswith("AERA ")
        )
        scoped = isinstance(identity, str) and not known_prefix and len(known_venues) > 1
        if not scoped:
            resolved[identity] = records
            continue
        by_group = defaultdict(set)
        for _, meta, group in records:
            if meta.get("venue"):
                by_group[group].add(clean(meta["venue"]).casefold())
        for path, meta, group in records:
            venue = clean(meta.get("venue")).casefold()
            if not venue and len(by_group[group]) == 1:
                venue = next(iter(by_group[group]))
            key = ("venue", identity, venue or group)
            resolved.setdefault(key, []).append((path, meta, group))

    rows = []
    for key, records in resolved.items():
        sources = [link_data(path, meta) for path, meta, _ in sorted(records)]
        groups = {group for _, _, group in records}
        rules = [folder_rules.get(unicodedata.normalize("NFC", group), {}) for group in sorted(groups)]
        states = [meta["status"] for _, meta, _ in records if meta.get("status") in STATUS]
        date_list = sorted({meta["date"] for _, meta, _ in records if meta.get("date")}, reverse=True)
        recs = list(dict.fromkeys(meta["recommendation"] for _, meta, _ in records if meta.get("recommendation")))
        years = [int(path.split("/")[0]) for path, _, _ in records if YEAR.fullmatch(path.split("/")[0])]
        titles = [(meta.get("title_rank", 2 if path.lower().endswith(".pdf") else 1), meta["title"])
                  for path, meta, _ in records if meta.get("title")]
        title = max(titles, key=lambda t: t[0])[1] if titles else ""
        explicit_title = next((rule["title"] for rule in rules if rule.get("title")), "")
        declared_titles = {meta["title"] for _, meta, _ in records if meta.get("declared") and meta.get("title")}
        declared_title = next(iter(declared_titles)) if len(declared_titles) == 1 else ""
        notes = [rule["note"] for rule in rules if rule.get("note")]
        if len(declared_titles) > 1:
            notes.append("entry sheets disagree on the title. check the evidence files.")
        venue = next((meta["venue"] for _, meta, _ in records if meta.get("declared") and meta.get("venue")), "")
        venue = venue or next((rule["venue"] for rule in rules if rule.get("venue")), "")
        venue = venue or next((meta["venue"] for _, meta, _ in records if meta.get("venue")), "")
        kind = next((rule["kind"] for rule in rules if rule.get("kind")), "")
        kind = kind or next((meta["kind"] for _, meta, _ in records if meta.get("kind")), "Unclassified")
        rows.append({
            "key": key if isinstance(key, str) else "\x1f".join(key),
            "id": key if isinstance(key, str) else (key[1] if key[0] == "venue" else ""),
            "title": declared_title or explicit_title or title,
            "venue": venue, "kind": kind,
            "year": min(years) if years else None,
            "status": max(states, key=STATUS.index) if states else STATUS[0],
            "invited": any(meta.get("invited") for _, meta, _ in records),
            "assignment_unconfirmed": any(meta.get("assignment_unconfirmed") for _, meta, _ in records),
            "dates": date_list, "recommendations": recs,
            "sources": sources, "inbox": any(path.startswith(INBOX + "/") for path, _, _ in records),
            "notes": notes,
        })
    rows.sort(key=lambda row: (row["year"] is not None, -(row["year"] or 0), row["venue"].casefold(),
                               (row["title"] or row["id"] or row["key"]).casefold()))
    return rows, sorted(shared, key=lambda item: item["path"])


def write_atomic(path, content):
    with tempfile.NamedTemporaryFile("w", dir=path.parent, prefix=".index-", encoding="utf-8", delete=False) as stream:
        temporary = Path(stream.name)
        try:
            stream.write(content)
            stream.close()
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)


def read_json_safe(path):
    try:
        value = read_json(path, {})
        return value if isinstance(value, dict) else {}
    except ValueError:
        return {}


class InputsChanged(ValueError):
    """an archive input changed during extraction."""


def open_archive_lock(path):
    return os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND | os.O_NOFOLLOW, 0o600), "a")


def build_index(root, helper, timezone=None):
    tools = root / TOOLS
    ensure_helper_assets(root)
    with open_archive_lock(tools / ".index.lock") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        before = archive_signature(root)
        cache_file = tools / ".metadata-cache-v4.json"
        overrides = read_json(tools / "Archive Metadata.json", {})
        if not isinstance(overrides, dict) or any(
            not isinstance(rules, dict) or any(not isinstance(rule, dict) for rule in rules.values())
            for rules in (overrides.get("folders", {}), overrides.get("files", {}))
        ):
            raise ValueError("archive metadata must contain file and folder mappings")
        documents, cache = read_entries(root, helper, cache_file)
        rows, shared = assemble(documents, overrides)
        rows, workflow = apply_workflow(rows, read_json(tools / "Review Workflow.json", DEFAULTS))
        updated = datetime.now(timezone).astimezone(timezone).isoformat(timespec="seconds")
        template = template_path(root).read_text(encoding="utf-8")
        if before != archive_signature(root):
            raise InputsChanged("archive files changed during extraction.")
        data = {"rows": rows, "shared": shared, "workflow_summary": workflow_summary(rows)}
        content = json.dumps(data, ensure_ascii=False, sort_keys=True)
        calendar_settings = {field: workflow[field] for field in ("timezone", "reminder_days", "reminder_time")}
        signature = hashlib.sha256((template + content + json.dumps(calendar_settings, sort_keys=True)).encode()).hexdigest()
        output = root / "Peer-Review-Index.html"
        if output.is_symlink():
            raise ValueError(f"expected a local file for {output.name}")
        have = output.read_text(encoding="utf-8") if output.exists() else ""
        if f'"revision": "{signature}"' not in have:
            safe_json = json.dumps(data | {"updated": updated, "revision": signature},
                                   ensure_ascii=False).replace("<", "\\u003c")
            write_atomic(output, template.replace("{{INDEX_DATA}}", safe_json, 1))

        if read_json_safe(cache_file) != cache:
            write_atomic(cache_file, json.dumps(cache, ensure_ascii=False))
        snapshot = {
            "records": len(rows),
            "by_type": {kind: sum(row["kind"] == kind for row in rows)
                        for kind in ("Journal", "Conference", "Other", "Unclassified")},
            "by_status": {status: sum(row["status"] == status for row in rows) for status in STATUS},
            "missing_titles": sum(not row["title"] for row in rows),
        }
        handoff = tools / "Peer-Review-Status.json"
        previous = read_json_safe(handoff)
        lifecycle = workflow_summary(rows)
        aggregate = {"version": 2,
                     "source_revision": signature,
                     "changed_at": updated if previous.get("summary") != snapshot else previous.get("changed_at", updated),
                     "summary": snapshot, "workflow": lifecycle,
                     "workflow_changed_at": updated if previous.get("workflow") != lifecycle else previous.get("workflow_changed_at", updated)}
        if previous != aggregate:
            write_atomic(handoff, json.dumps(aggregate, indent=2) + "\n")
        calendar_file = tools / "Peer-Review-Calendar.json"
        calendar_before = read_json_safe(calendar_file)
        calendar = snapshot_document(calendar_payload(rows, workflow, signature), calendar_before, updated)
        if calendar != calendar_before:
            write_atomic(calendar_file, json.dumps(calendar, indent=2) + "\n")
    print(f"{len(rows)} entries from {len(documents)} source files", flush=True)


def template_path(root):
    local = root / TOOLS / "Source" / "index.html"
    if local.parent.is_symlink() or local.is_symlink():
        raise ValueError("expected a local directory and file for the index template")
    return local if local.is_file() else SOURCE / "index.html"


def archive_signature(root):
    files = {}
    tools = root / TOOLS
    inputs = (tools / "Archive Metadata.json", tools / "Review Workflow.json", template_path(root))
    for path in [*archive_paths(root), *inputs]:
        try:
            files[path] = fingerprint(path.stat())
        except FileNotFoundError:
            continue
    return files


def watch(root, helper, timezone=None):
    tools = root / TOOLS
    with open_archive_lock(tools / ".watcher.lock") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise ValueError("an updater is already running for this archive") from error
        watch_changes(root, helper, timezone)


def watch_changes(root, helper, timezone=None):
    output = root / "Peer-Review-Index.html"
    handoff = root / TOOLS / "Peer-Review-Status.json"
    calendar = root / TOOLS / "Peer-Review-Calendar.json"
    previous = None
    last_day = None
    last_error = None
    print("referee is watching the review archive and New Reviews", flush=True)
    while True:
        try:
            current = archive_signature(root)
            today = datetime.now(timezone).astimezone(timezone).date()
            if current != previous or today != last_day or not output.exists() or not handoff.exists() or not calendar.exists():
                time.sleep(1.0)
                if current == archive_signature(root):
                    build_index(root, helper, timezone)
                    previous = current
                    last_day = today
                    last_error = None
        except (OSError, ValueError) as error:
            if str(error) != last_error:
                print(f"index refresh failed: {error}", file=sys.stderr, flush=True)
                last_error = str(error)
        time.sleep(2.0)


def initialize(root, timezone=None):
    root.mkdir(parents=True, exist_ok=True, mode=0o700)
    for name in (INBOX, TOOLS):
        location = root / name
        if location.is_symlink():
            raise ValueError(f"use a real directory for {name}")
        location.mkdir(exist_ok=True, mode=0o700)
    for name in ("Review-Entry-Template.txt", "README.md"):
        source = SOURCE.parent / name
        destination = root / TOOLS / name
        if source.is_file() and not destination.exists():
            write_atomic(destination, source.read_text(encoding="utf-8"))
    ensure_helper_assets(root)
    config = root / TOOLS / "Review Workflow.json"
    with open_archive_lock(root / TOOLS / ".index.lock") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if config.is_symlink():
            raise ValueError("expected a local file for Review Workflow.json")
        if not config.exists() and not (root / "Peer-Review-Index.html").exists():
            initial = DEFAULTS | {"timezone": timezone.key if timezone else "UTC"}
            write_atomic(config, json.dumps(initial, indent=2) + "\n")


# Only replace published, unmodified workbooks on an explicit upgrade.
# A routine rebuild must leave custom templates and earlier copies alone.
WORKBOOK_RELEASES = {
    "cf9db7681fc88a69b5ea0e4d28f483c65ec338dce35ed33603b1fd12f596fe84": "1.0",
    "5101385a5232d906304c859b3cd0caa28a0bcb3cb333f97ed886328fa1b5f7e3": "1.1",
}


def update_workbook(root):
    tools = root / TOOLS
    target = tools / "Source/reviewer_helper.html"
    source = SOURCE / target.name
    if (tools.is_symlink() or target.parent.is_symlink() or target.is_symlink()
            or not target.is_file() or source.is_symlink() or target.samefile(source)):
        raise ValueError("use an existing archive with its own local workbook")
    with open_archive_lock(tools / ".index.lock") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if target.stat().st_size > 2_000_000:
            raise ValueError("unrecognized workbook, no changes made")
        old = target.read_bytes()
        new = source.read_bytes()
        if old == new:
            print("workbook already up to date")
            return
        version = WORKBOOK_RELEASES.get(hashlib.sha256(old).hexdigest())
        if version is None:
            raise ValueError("custom or unknown workbook preserved. compare with the new source manually")
        backup = target.with_name(f"reviewer_helper.v{version}.bak")
        if not new or b"prompt-tracker" not in new:
            raise ValueError("the updated workbook source is incomplete")
        replacement = new.decode("utf-8")
        if backup.is_symlink() or (backup.exists() and
                (not backup.is_file() or backup.stat().st_size != len(old) or backup.read_bytes() != old)):
            raise ValueError("workbook backup already exists with different contents")
        if not backup.exists():
            with os.fdopen(os.open(backup, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "wb") as stream:
                stream.write(old)
                stream.flush()
                os.fsync(stream.fileno())
        if target.is_symlink() or target.read_bytes() != old or backup.read_bytes() != old:
            raise ValueError("workbook changed during the upgrade. check the original and backup")
        write_atomic(target, replacement)
        print(f"updated workbook in place. previous version saved as {backup.name}")


def ensure_helper_assets(root):
    for relative in ("Source/reviewer_helper.html", "Reviewer-Methodological-Guide.md"):
        source = SOURCE.parent / relative
        destination = root / TOOLS / relative
        if destination.is_symlink() or destination.parent.is_symlink():
            raise ValueError("expected local reviewer helper files and directory")
        if source.is_file() and source.resolve() != destination.resolve() and not destination.exists():
            destination.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
            write_atomic(destination, source.read_text(encoding="utf-8"))


@contextmanager
def pdf_reader(root, explicit=None):
    """Select trusted code once per run. Never discover binaries in a review archive."""
    root = root.resolve()
    if os.environ.get("PEER_REVIEW_BUNDLED") == "1":
        helper = SOURCE / "peer-review-pdf"
        if helper.is_symlink() or not helper.is_file() or not os.access(helper, os.X_OK):
            raise ValueError("the bundled PDF helper is missing or damaged")
        yield str(helper)
        return
    if explicit:
        path = Path(explicit)
        if (not path.is_absolute() or path.is_relative_to(root) or path.resolve().is_relative_to(root)
                or not path.is_file() or not os.access(path, os.X_OK)):
            raise ValueError("--pdf-helper requires an absolute executable path outside the archive")
        yield str(path)
        return
    system = shutil.which("pdftotext", path="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin")
    if system and not Path(system).resolve().is_relative_to(root):
        yield system
        return

    # Compile only from the separate software checkout and keep the result private.
    source = SOURCE / "PDFHeaders.m"
    if (sys.platform != "darwin" or not source.is_file() or source.is_symlink()
            or source.resolve().is_relative_to(root) or Path("/tmp").resolve().is_relative_to(root)):
        yield None
        return
    with tempfile.TemporaryDirectory(prefix="referee-pdf-", dir="/tmp") as scratch:
        result = Path(scratch) / "peer-review-pdf"
        try:
            subprocess.run(["/usr/bin/xcode-select", "-p"], capture_output=True, check=True, timeout=5)
            subprocess.run(["/usr/bin/clang", "-fobjc-arc", "-O2", str(source),
                            "-framework", "Foundation", "-framework", "PDFKit", "-o", str(result)],
                           cwd=scratch, check=True, capture_output=True, timeout=30)
        except (OSError, subprocess.SubprocessError):
            result = None
        yield str(result) if result else None


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--root", type=Path, default=SOURCE.parents[1])
    cli.add_argument("--pdf-helper")
    cli.add_argument("--timezone", help="IANA time zone for receipts. also sets a new archive's reminder zone on --init.")
    mode = cli.add_mutually_exclusive_group()
    mode.add_argument("--init", action="store_true", help="create archive folders and build the first index.")
    mode.add_argument("--watch", action="store_true", help="refresh when archive files change.")
    mode.add_argument("--update-workbook", action="store_true",
                      help="replace a stock v1.0 or v1.1 workbook in place and keep a backup.")
    args = cli.parse_args()
    root = args.root.resolve()
    try:
        timezone = ZoneInfo(args.timezone) if args.timezone else None
        if args.init:
            initialize(root, timezone)
        tools = root / TOOLS
        if tools.is_symlink():
            raise ValueError(f"use a real directory for {TOOLS}")
        if not tools.is_dir():
            raise ValueError("run with --init to create the archive folders first")
        if args.update_workbook:
            update_workbook(root)
            return
        template_path(root)
        with pdf_reader(root, args.pdf_helper) as helper:
            if args.watch:
                watch(root, helper, timezone)
            else:
                for attempt in range(3):
                    try:
                        build_index(root, helper, timezone)
                        break
                    except InputsChanged:
                        if attempt == 2:
                            raise
                        time.sleep(0.4)
    except (OSError, ValueError, ZoneInfoNotFoundError) as error:
        cli.exit(1, f"index updater: {error}\n")


if __name__ == "__main__":
    main()
