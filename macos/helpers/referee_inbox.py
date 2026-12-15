#!/usr/bin/env python3
"""Local-only Referee inbox. Never infer confirmation, a new round, or a deadline."""
import argparse
from datetime import datetime
import errno, fcntl, hashlib, json, os, re, stat, tempfile, time, unicodedata, uuid
from pathlib import Path
from zoneinfo import ZoneInfo
import sys

SOURCE = Path(__file__).resolve().parent
if str(SOURCE) not in sys.path:
    sys.path.insert(0, str(SOURCE))
from build_index import (canonical_id, clean, DATALESS, FORMATS, INBOX, inspect, open_archive_lock,
                         pdf_batch, pdf_reader, public_archive, read_text, valid_title, YEAR)
from manage_reviews import index_rows
from review_workflow import opaque_key

MAX = 128 * 1024 * 1024
EXTRA = {".csv", ".xlsx", ".xls", ".tsv", ".zip", ".png", ".jpeg", ".jpg", ".svg", ".pptx", ".odt", ".json", ".sav", ".r", ".R"}
ALLOWED = FORMATS | EXTRA
ZONE = ZoneInfo("UTC")
TRACK = "inbox-observed.json"
PLACEHOLDERS = {"download", "untitled", "manuscript", "document", "paper", "file", "supplement"}
def utc_token():
    return datetime.now(ZONE).isoformat(timespec="microseconds")
def digest(b):
    return hashlib.sha256(b).hexdigest()
def local_dir(path, create=False):
    if create:
        try: path.mkdir(mode=0o700)
        except FileExistsError: pass
    s=path.lstat()
    if not stat.S_ISDIR(s.st_mode) or s.st_uid!=os.geteuid() or s.st_mode & 0o077:
        raise ValueError("referee application storage must be owner-only")
    return path
def app_support(root, support=None, create=False):
    support=support or Path.home()/"Library/Application Support"
    base=local_dir(support/"Referee 3",create)
    return local_dir(base/digest(str(root.resolve()).encode()),create)
def inbox_files(root):
    base=root/INBOX
    if not base.is_dir() or base.is_symlink():return
    for where, dirs, names in os.walk(base,followlinks=False):
        depth=len(Path(where).relative_to(base).parts)
        dirs[:]=sorted(x for x in dirs if not x.startswith(".") and depth<3 and not (Path(where)/x).is_symlink())
        for name in sorted(names):
            p=Path(where)/name
            if name.startswith((".", "~$")):continue
            try: s=p.lstat()
            except FileNotFoundError:continue
            if stat.S_ISREG(s.st_mode) and not (getattr(s,"st_flags",0)&DATALESS):
                yield p,s
def relative(path,root):
    return path.relative_to(root/INBOX).as_posix()
def token(path, root, s):
    ident=[relative(path,root),s.st_dev,s.st_ino,s.st_size,s.st_mtime_ns,s.st_ctime_ns]
    return digest(json.dumps(ident,ensure_ascii=False).encode())
def safe_read(path, anticipated=None, private=False):
    fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
    with os.fdopen(fd,"rb") as f:
        s=os.fstat(f.fileno())
        if not stat.S_ISREG(s.st_mode) or getattr(s,"st_flags",0)&DATALESS or s.st_size>MAX or s.st_size<1:
            raise ValueError("file is not a readable, supported-size local document")
        if private and (s.st_uid!=os.geteuid() or s.st_mode&0o077 or s.st_nlink!=1):
            raise ValueError("private storage file failed ownership/permission check")
        if anticipated and (s.st_dev,s.st_ino,s.st_mtime_ns,s.st_size)!=(anticipated.st_dev,anticipated.st_ino,anticipated.st_mtime_ns,anticipated.st_size):
            raise ValueError("inbox file changed before reading")
        data=f.read(MAX+1)
        after=os.fstat(f.fileno())
        if len(data)!=s.st_size or (after.st_mtime_ns,after.st_size)!=(s.st_mtime_ns,s.st_size):
            raise ValueError("inbox file changed while reading")
        return data
def write_file(path,data):
    with tempfile.NamedTemporaryFile(dir=path.parent,prefix=".referee-",delete=False) as t:
        temp=Path(t.name)
        try:
            t.write(data);t.flush();os.fsync(t.fileno())
        except BaseException:
            temp.unlink(missing_ok=True)
            raise
    try: temp.replace(path)
    finally: temp.unlink(missing_ok=True)
def write_json(path,doc):
    write_file(path,(json.dumps(doc,ensure_ascii=False,sort_keys=True,indent=2)+"\n").encode())
def read_private(path,fallback):
    try:return json.loads(safe_read(path,private=True))
    except FileNotFoundError:return fallback
def redact_filename(value):
    return clean(value).strip()[:255]
def normalized(value):
    ascii=unicodedata.normalize("NFKD",value).encode("ascii","ignore").decode()
    return re.sub(r"[^a-z0-9]+","-",ascii.lower()).strip("-")[:55] or "review"
def editorial(value):
    return canonical_id(clean(value)) or canonical_id(clean(value),allow_freeform=True)
def venue_equivalent(a,b):
    if not a or not b:return True
    sa=set(normalized(a).split("-"));sb=set(normalized(b).split("-"))
    return sa.issubset(sb) or sb.issubset(sa)
def metadata(path, helper):
    ext=path.suffix.lower()
    if ext==".pdf":
        doc=pdf_batch(helper,[path]).get(str(path),{})
        return inspect(path,"\n".join(doc.get("pages") or []).splitlines(),doc.get("title",""))
    if ext in FORMATS:
        try:return inspect(path,read_text(path).splitlines(),"")
        except Exception:return inspect(path,[],"")
    return inspect(path,[],"")
def role_for(path,meta,identity=None):
    text=re.sub(r"[_-]+"," ",path.stem).casefold()
    if re.search(r"response to (reviewers?|referees?)|author response|rebuttal|point.by.point",text):return "author response"
    if re.search(r"\b(supp(?:lement(?:ary|al)?)?|appendix|appendices|supporting (?:information|materials?))\b",text):return "supplement"
    if re.search(r"\b(receipt|invitation|confirmation|certificate|editorial decision|cover letter)\b",text) or meta.get("status") in {"Submitted (verified)","Assigned"} or path.suffix.lower()==".eml":
        return "correspondence"
    if re.search(r"\b(review report|reviewer comments?|referee report|recommendation)\b",text) or meta.get("status")=="Review recorded":
        return "report"
    if path.suffix.lower() in {".pdf",".doc",".docx",".rtf",".odt"} and (
          re.search(r"\b(manuscript|revised manuscript|main text)\b",text) or
          (identity and meta.get("id") and valid_title(meta.get("title","")))):
        return "manuscript"
    return "document"
def version_for(path):
    m=re.search(r"(?:[_. -]|^)(?:r|rev|v)(\d{1,2})(?=$|[_. -])",path.stem,re.I)
    return int(m[1]) if m else None
def public_name(row,role,version,ext,hash):
    prefix=normalized(row.get("id") or row.get("title") or "review")
    return f"{prefix} · {role}"+(f" r{version}" if version is not None else "")+f" · {hash[:8]}{ext}"
def year_for(row,now):
    year=row.get("year")
    return year if type(year) is int and 2000<=year<=2099 else now.year
def scan_match(rows, path, meta, root):
    nameID=canonical_id(path.stem);headerID=meta.get("id","")
    if nameID and headerID and nameID!=headerID:return None,"different ids in the name and document",None
    identity=headerID or nameID
    if not identity and path.parent!=root/INBOX:
        identity=canonical_id(path.parent.name)
    matching=[r for r in rows if identity and (editorial(r.get("id"))==identity or r.get("id")==identity)]
    viable=[r for r in matching if venue_equivalent(meta.get("venue"),r.get("venue"))]
    if len(viable)==1:return viable[0],"",identity
    if len(viable)>1 or matching:return None,"more than one possible review or conflicting venue",None
    return None,"no exact review match",identity
def make_record(identity,title,venue,year):
    slug=normalized(identity or title)
    leaf="referee-"+slug+"-"+digest((identity or title).casefold().encode())[:10]
    group=f"{year}/{leaf}"
    raw=identity if identity else "folder\x1f"+group
    return {"key":raw,"id":identity or "","title":title,"venue":venue,"year":year,
            "kind":"Journal" if venue else "Unclassified","status":"Materials only","sources":[],
            "workflow":{"review_key":opaque_key(raw),"state":"needs_confirmation"},"prepared_folder":group}
def registered(root,row,year):
    key=row["key"]
    seen=[root/s["path"] for s in row.get("sources",[]) if s.get("path") and
          Path(s["path"]).parts and YEAR.fullmatch(Path(s["path"]).parts[0]) and
          not Path(s["path"]).is_absolute() and ".." not in Path(s["path"]).parts]
    if any(p.is_file() and not p.is_symlink() for p in seen):
        return None
    identity=row.get("id") or ""
    if not row.get("prepared_folder") and (not identity or editorial(identity)!=key):
        raise ValueError("this review needs a stable record before its inbox source can be moved")
    group=row.get("prepared_folder") or make_record(identity,row.get("title") or identity,row.get("venue") or "",year)["prepared_folder"]
    for part in Path(group).parts:
        if part in {".",".."}:raise ValueError("unsafe review folder name")
    outer=root/str(year)
    if outer.is_symlink():raise ValueError("the review year must be a local folder")
    outer.mkdir(mode=0o700,exist_ok=True)
    folder=root/group
    if folder.parent!=outer or folder.is_symlink():raise ValueError("the review folder could not be verified")
    folder.mkdir(mode=0o700,exist_ok=True)
    stub=folder/"review.txt"
    kind=(row.get("kind") or "Journal").lower()
    status={"Assigned":"assigned","Submitted (reported)":"submitted","Review recorded":"reviewed"}.get(row.get("status"),"materials only")
    if row.get("status") in {"Submitted (verified)","Service certified"}:
        # Keep original evidence when a workflow state is not explicit; do not downgrade a closed record.
        raise ValueError("a verified historical review needs its existing registration kept in place")
    fields=["peer review entry",f"title: {clean(row.get('title')) or identity}",f"venue: {clean(row.get('venue'))}",
            f"type: {kind if kind in {'journal','conference','other'} else 'other'}",
            f"status: {status}"]
    if identity:fields.append("manuscript id: "+identity)
    data=("\n".join(fields)+"\n").encode()
    if stub.is_symlink():raise ValueError("review registration is not a local file")
    if stub.exists():
        if stub.read_bytes()!=data:raise ValueError("another registration already uses this folder")
        return None
    return stub,data
def file_in(root,store,path,s,row,role,version,now,match_origin):
    ext=path.suffix.lower()
    if ext not in ALLOWED or len(ext)>6:raise ValueError("file type needs manual handling")
    data=safe_read(path,s)
    if ext==".pdf" and b"%PDF-" not in data[:1024]:
        raise ValueError("this file is not a PDF")
    hash=digest(data); key=row["workflow"]["review_key"]
    if key!=opaque_key(row["key"]):raise ValueError("review identity could not be verified")
    case=local_dir(store/key,True); manifest=case/"collection.json"
    year=year_for(row,now)
    reg=registered(root,row,year)
    with os.fdopen(os.open(case/".collection.lock",os.O_RDWR|os.O_CREAT|os.O_NOFOLLOW,0o600),"rb+") as lock:
        fs=os.fstat(lock.fileno())
        if not stat.S_ISREG(fs.st_mode) or fs.st_uid!=os.geteuid() or fs.st_mode&0o077:raise ValueError("invalid private collection lock")
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        base={"format":1,"key":key,"archiveKey":row["key"],"title":clean(row.get("title"))[:500],
              "id":clean(row.get("id"))[:220],"venue":clean(row.get("venue"))[:300],"year":year,"items":[]}
        prior=read_private(manifest,None)
        page=prior or base
        if not isinstance(page,dict) or page.get("format")!=1 or page.get("archiveKey")!=row["key"] or page.get("key")!=key or not isinstance(page.get("items"),list):
            raise ValueError("private collection could not be verified")
        items=[dict(i) for i in page["items"]]
        matching=[i for i in items if i.get("hash")==hash]
        if len(matching)>1:raise ValueError("duplicate private identity")
        target=case/(hash+(matching[0].get("extension",".pdf") if matching else ext))
        if target.parent!=case or not re.fullmatch(r"[a-f\d]{64}\.[a-z0-9]{1,5}",target.name):
            raise ValueError("private storage file name is invalid")
        try:
            if safe_read(target,private=True)!=data:raise ValueError("managed bytes differ; original left alone")
        except FileNotFoundError:
            write_file(target,data)
        if safe_read(target,private=True)!=data:raise ValueError("copy byte check failed")
        receipt={"name":redact_filename(path.name),"filedAt":utc_token(),"match":match_origin}
        if matching:
            item=matching[0]
            if not item.get("role"):item.update(role=role,label=public_name(row,role,version,target.suffix,hash),version=version)
            previous=list(item.get("intakeReceipts",[]))
            if not any(r.get("name")==receipt["name"] and r.get("match")==receipt["match"] for r in previous):
                item["intakeReceipts"]=(previous+[receipt])[-30:]
        else:
            if len(items)>=500:raise ValueError("review file limit reached")
            item={"hash":hash,"label":public_name(row,role,version,ext,hash),"extension":ext,"role":role,
                  "version":version,"keptAt":utc_token(),"intakeReceipts":[receipt]}
            items.append(item)
        write_json(manifest,page|{"year":year,"items":items})
        saved=read_private(manifest,None)
        if saved is None or sum(1 for i in saved["items"] if i.get("hash")==hash)!=1 or safe_read(target,private=True)!=data:
            raise ValueError("managed copy did not verify; original left alone")
        if reg:
            write_file(*reg)
        # Atomically take the inbox name, then verify the object that was actually taken.
        # If something arrived at the same name during copying, do not discard it.
        moving=local_dir(root/INBOX/".referee filing",True)
        incoming=moving/(uuid.uuid4().hex+ext)
        os.rename(path,incoming)
        try:
            if safe_read(incoming,s)!=data:raise ValueError("source changed after filing; a recovery copy was kept")
        except Exception:
            recovery=path if not path.exists() and not path.is_symlink() else root/INBOX/(path.stem+" - recover-"+uuid.uuid4().hex[:8]+ext)
            try:os.link(incoming,recovery,follow_symlinks=False);incoming.unlink()
            except FileExistsError:os.rename(incoming,root/INBOX/("recovered-"+uuid.uuid4().hex+ext))
            raise
        incoming.unlink()
    return key
def run(root, mode, choice=None, selected=None, title="", venue="", user_role="", support=None):
    if (root/"index tools").is_symlink() or (root/INBOX).is_symlink():
        raise ValueError("expected local index tools and new reviews directories")
    filing=root/INBOX/".referee filing"
    if mode!="status" and filing.is_dir() and not filing.is_symlink():
        local_dir(filing)
        for orphan in filing.iterdir():
            if not re.fullmatch(r"[a-f0-9]{32}[.][a-z0-9]{1,5}",orphan.name):continue
            s=orphan.lstat()
            if stat.S_ISREG(s.st_mode) and time.time()-s.st_mtime>120:
                destination=root/INBOX/("recovered-"+orphan.name)
                try:os.link(orphan,destination,follow_symlinks=False);orphan.unlink()
                except FileExistsError:continue
    paths=list(inbox_files(root))[:150]
    if not paths and mode=="status":return {"filed":0,"waiting":[],"keys":[]}
    store=app_support(root,support,create=mode!="status")
    observed_file=store/TRACK
    if not paths:
        if mode in {"attach","new"}:raise ValueError("that inbox file changed or is no longer there")
        if not observed_file.exists():write_json(observed_file,{})
        return {"filed":0,"waiting":[],"keys":[]}
    if mode=="status":
        observed=read_private(observed_file,{})
        return {"filed":0,"waiting":[{"token":token(p,root,s),"name":redact_filename(p.name),"why":observed.get(token(p,root,s),{}).get("why","waiting for a review")} for p,s in paths],"keys":[]}
    now=datetime.now(ZONE)
    with open_archive_lock(root/"index tools/.index.lock") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        rows=index_rows(root)
        helper=pdf_reader(root)
        observed=read_private(observed_file,{})
        first=not observed_file.exists()
        next_observed={};waiting=[];filed=0;keys=[]
        selected_rows=[r for r in rows if r["workflow"]["review_key"]==selected]
        manual=mode in {"attach","new"}
        found=False
        for p,s in paths:
            ident=token(p,root,s)
            reason="needs a review match"
            try:
                if manual and ident!=choice:
                    seen=observed.get(ident,{})
                    if seen:next_observed[ident]=seen
                    waiting.append({"token":ident,"name":redact_filename(p.name),"why":seen.get("why",reason)})
                    continue
                found=True
                if s.st_size>MAX or s.st_size<1 or p.suffix.lower() not in ALLOWED:
                    raise ValueError("unsupported, empty, or larger than 128 MB")
                if not manual and first and mode!="process":
                    raise ValueError("already in the inbox; use file existing items or match it here")
                if not manual and mode=="auto" and ident in observed:
                    raise ValueError(observed[ident]["why"])
                if not manual and time.time()-max(s.st_mtime,s.st_ctime)<6:
                    waiting.append({"token":ident,"name":redact_filename(p.name),"why":"waiting for the copy to finish"})
                    continue
                meta=metadata(p,helper)
                row,reason,identity=scan_match(rows,p,meta,root)
                if mode=="attach":
                    if len(selected_rows)!=1:raise ValueError("select an existing review first")
                    selected_row=selected_rows[0]
                    if identity and selected_row.get("id") and editorial(selected_row.get("id"))!=identity:
                        raise ValueError("the document identifies a different review")
                    row=selected_row
                elif mode=="new":
                    if row or (identity and any(editorial(r.get("id"))==identity for r in rows)):
                        raise ValueError("this document already matches a review; attach it instead")
                    if not valid_title(title):raise ValueError("give the review a meaningful title")
                    row=make_record(identity,title,venue,now.year)
                elif not row and identity and valid_title(meta.get("title","")) and meta.get("venue"):
                    row=make_record(identity,meta["title"],meta["venue"],now.year)
                if not row:raise ValueError(reason)
                role=user_role if manual and user_role else role_for(p,meta,identity)
                key=file_in(root,store,p,s,row,role,version_for(p),now,"selected in referee" if manual else "exact identity")
                filed+=1;keys.append(key)
                if not any(r["workflow"]["review_key"]==key for r in rows):
                    rows.append(row)
            except Exception as e:
                reason=clean(str(e))[:110]
                if not isinstance(e,ValueError):
                    reason="the file could not be verified or storage is busy"
                if manual:
                    raise ValueError(reason) from None
                if reason!="the file could not be verified or storage is busy":
                    next_observed[ident]={"why":reason}
                waiting.append({"token":ident,"name":redact_filename(p.name),"why":reason})
        if manual and not found:raise ValueError("that inbox file changed or is no longer there; refresh the inbox")
        write_json(observed_file,next_observed)
        return {"filed":filed,"waiting":waiting,"keys":list(dict.fromkeys(keys))}
def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("--root",type=Path,required=True)
    parser.add_argument("mode",choices=["auto","process","status","attach","new"])
    parser.add_argument("--file")
    parser.add_argument("--review")
    parser.add_argument("--title",default="")
    parser.add_argument("--venue",default="")
    parser.add_argument("--role",choices=["manuscript","supplement","author response","correspondence","report","document"],default="")
    a=parser.parse_args()
    try:
        result=run(public_archive(a.root),a.mode,a.file,a.review,a.title,a.venue,a.role)
    except FileNotFoundError:
        result={"filed":0,"waiting":[],"keys":[],"error":"open or refresh the review index before filing"}
    except Exception as e:
        result={"filed":0,"waiting":[],"keys":[],"error":clean(str(e))[:110] if isinstance(e,ValueError) else "file storage is busy; try again"}
    print(json.dumps(result,ensure_ascii=False))
if __name__=="__main__":
    main()
