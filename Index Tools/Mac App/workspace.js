"use strict";
const byId = id => document.getElementById(id);
const send = (type, payload = {}) => window.webkit.messageHandlers.review.postMessage({type, ...payload});
const tabs = ["review", "evidence", "report", "settings"];
const audiences = {author:"comments to authors", editor:"confidential editor comments"};
const routes = {private:"private note", strength:"strength", major:"major point", minor:"minor point", editor:"editor only"};
let page = "review", audience = "author", moduleID = "core", provider = "off", busy = false;
let hits = [], scanStatus = "", versions = [], draft, context, pending, sequence = 0;
const main = byId("main");
window.addEventListener("error",event=>{
  byId("notice").textContent="workspace error at line "+event.lineno+" · "+event.message;
});
const notify = text => byId("notice").textContent = text;
function node(parent, tag, text, cls) {
  const el = document.createElement(tag);
  if (text !== undefined) el.textContent = text;
  if (cls) el.className = cls;
  parent.append(el);
  return el;
}
const line = (parent, cls="") => node(parent,"div","","line "+cls);
const hint = (parent,text) => node(parent,"p",text,"hint");
function card(title) {
  const box = node(main,"section");
  if (title) node(box,"h2",title);
  return box;
}
function button(parent, text, click, cls = "") {
  const b = node(parent,"button",text,cls);
  b.onclick = click;
  return b;
}
function select(parent, options, value, label, change) {
  const s = node(parent,"select");
  s.setAttribute("aria-label",label);
  for (const [id,name] of Object.entries(options)) s.add(new Option(name,id));
  s.value = value;
  s.onchange = () => change(s.value);
  return s;
}
function field(parent,title,obj,key,rows=3,placeholder="",onEdit) {
  const label = node(parent,"label",title);
  const el = node(label,rows ? "textarea" : "input");
  el.value = obj[key] || "";
  if (rows) el.rows = rows;
  el.placeholder = placeholder;
  el.oninput = () => {obj[key] = el.value; onEdit?.(); save()};
  return el;
}
function check(parent,title,obj,key,change) {
  const label = node(parent,"label");
  const input = node(label,"input");
  input.type = "checkbox";
  input.checked = !!obj[key];
  label.append(" "+title);
  input.onchange = () => {obj[key] = input.checked; change?.(); save()};
  return input;
}
function save() {
  byId("save").textContent = "saving…";
  send("save",{draft,sequence:++sequence});
}
function saved(data) {
  if (data.sequence && data.sequence < sequence) return;
  byId("save").textContent = data.error || "saved locally";
  byId("save").className = data.error ? "error" : "";
  versions = data.history || versions;
}
function openPage(tab) {
  page = tab;
  notify("");
  draw();
  window.scrollTo(0,0);
}
function start(data) {
  context = data;
  draft = data.draft;
  moduleID="core";
  page="review";
  audience="author";
  notify("");
  window.scrollTo(0,0);
  draft.notes ||= {};
  draft.reports ||= {author:{},editor:{}};
  for (const item of Object.values(draft.reports)) neutralizeDisclosure(item);
  draft.custom ||= {};
  draft.designs ||= {};
  // A reopened, restored or imported draft can never grant permission.
  draft.privacy = "strict";
  draft.policy = "off";
  draft.permissions = {};
  draft.external = false;
  busy = false;
  pending = null;
  draft.language ||= "English";
  draft.use ||= [];
  versions = data.history;
  provider = data.provider;
  byId("title").textContent = data.title;
  byId("title").title = data.title;
  byId("meta").textContent = data.meta;
  byId("save").textContent = data.exists ? "saved locally" : "new local draft";
  byId("nav").replaceChildren();
  for (const tab of tabs) button(byId("nav"),tab,()=>openPage(tab));
  draw();
}
function draw() {
  [...byId("nav").children].forEach(b=>b.setAttribute("aria-current",String(b.textContent===page)));
  main.replaceChildren();
  ({review,evidence,report,settings})[page]();
}
function openLink(parent,label,url) {
  const b = button(parent,label,()=>send("link",{url}),"link");
  b.title = url;
}
function review() {
  const box = card();
  const head = line(box,"between");
  node(head,"h2","review plan");
  const progress = node(head,"small");
  const chosen = window.methods.filter(m => m.id === "core" || draft.designs[m.id]);
  if (!chosen.some(m=>m.id===moduleID)) moduleID = "core";
  const details = node(box,"details");
  node(details,"summary",chosen.length===1 ? "choose study designs" : "change study designs");
  hint(details,"combine methods as needed. switching designs keeps your notes.");
  for (const m of window.methods.slice(1)) {
    check(details,m.label,draft.designs,m.id,()=>{
      moduleID = draft.designs[m.id] ? m.id : "core";
      details.open=false;
      renderQuestions();
    });
  }
  const modules = line(box,"flow");
  const body = node(main,"div");
  function renderQuestions() {
    const current = window.methods.find(design=>design.id===moduleID) || window.methods[0];
    modules.replaceChildren();
    body.replaceChildren();
    const active = window.methods.filter(m=>m.id==="core" || draft.designs[m.id]);
    for (const m of active) {
      button(modules,m.label,()=>{moduleID=m.id;renderQuestions()},moduleID===m.id?"primary":"");
    }
    const m = current;
    const extraQuestions = draft.custom[current.id];
    const questions = current.questions.concat(Array.isArray(extraQuestions) ? extraQuestions : []);
    const update = ()=>progress.textContent = questions.filter(q=>draft.notes[m.id+"|"+q.ask]?.text?.trim()).length+" of "+questions.length+" answered";
    update();
    const refs = node(body,"section");
    node(refs,"h3","method guidance");
    const links = line(refs);
    for (const source of m.sources) openLink(links,source.label,source.url);
    hint(refs,"use these prompts to guide your judgment. search the selected pdf or check the evidence tab for page references.");
    button(refs,busy?"working…":"suggest more questions with ai",()=>ask("guide",m.label),"link").disabled=busy;
    for (const q of questions) {
      const row = node(body,"section");
      const key = m.id+"|"+q.ask;
      const note = draft.notes[key] || {route:"private"};
      node(row,"h3",q.ask,"note");
      if (q.where) hint(row,q.where);
      if (q.find) button(row,"find “"+q.find+"”",()=>send("find",{term:q.find}),"chip");
      const changed = () => { draft.notes[key]=note; update() };
      field(row,"evidence location",note,"location",0,"page, table, supplement or registry entry",changed);
      field(row,"your assessment",note,"text",3,"what did you find? what matters, and why?",changed);
      const route = select(line(row,"flow"),routes,note.route,"use assessment as",v=>{note.route=v;draft.notes[key]=note;save()});
      route.title = "choose where this assessment belongs";

    }
    const extra = node(body,"section");
    const custom = node(extra,"input");
    custom.placeholder = "add a review question";
    custom.setAttribute("aria-label","your own question");
    button(line(extra,"flow"),"add question",()=>{
      const ask=custom.value.trim();
      if (!ask || questions.some(q=>q.ask===ask)) return;
      (draft.custom[m.id] ||= []).push({ask});
      save();renderQuestions();
    });
  }
  renderQuestions();
}
function evidenceUpdate(data) {
  hits = data.hits;
  scanStatus = data.status;
  if (page==="evidence") fillHits();
}
function fillHits() {
  const box = byId("hits");
  box.replaceChildren();
  hint(box,scanStatus);
  for (const type of new Set(hits.map(h=>h.label))) {
    const group = node(box,"details");
    const entries = hits.filter(h=>h.label===type);
    node(group,"summary",type+" · "+entries.length);
    for (const h of entries) {
      button(group,"page "+h.page,()=>send("page",{number:h.page}),"chip");
      node(group,"p",h.snippet);
      if(h.url) openLink(group,h.url,h.url);
      node(group,"div","","rule");
    }
  }
}
function evidence() {
  const box = card("evidence in this document");
  hint(box,"possible matches from local pdf text. verify the context and links. scanned pages and other files may require manual checks.");
  const search = line(box);
  for(const term of ["preregist","registration","availability","osf.io","supplement","ethics","code"]) {
    button(search,term,()=>send("find",{term}),"chip");
  }
  node(box,"div").id = "hits";
  fillHits();
  const refs = card("linked materials");
  hint(refs,"add local supplements in the reader. record external sources here. links open only after confirmation.");
  for (const [key,label] of Object.entries({registry:"preregistration or protocol",dataURL:"data repository",codeURL:"code and materials",suppURL:"supplements"})) {
    field(refs,label,draft,key,0,"https://…");
    button(refs,"open link",()=>send("link",{url:draft[key]||""}),"link");
  }
  field(refs,"private verification notes",draft,"checks",5,"dates, deviations, access restrictions and unresolved questions");
}
function compose(target=audience) {
  const groups = {strength:"Strengths",major:"Major comments",minor:"Minor comments",editor:"Confidential comments to the editor"};
  const result = [];
  for (const [key,label] of Object.entries(groups)) {
    if ((key==="editor") !== (target==="editor")) continue;
    const notes = Object.values(draft.notes).filter(n=>n.route===key && n.text?.trim());
    if (notes.length) result.push(label+"\n"+notes.map((n,i)=>(i+1)+". "+(n.location?.trim()?n.location.trim()+" — ":"")+n.text.trim()).join("\n\n"));
  }
  return result.join("\n\n");
}
// Model names may contain usernames or private organization identifiers.
function disclosureText(item) {
  const uses = [];
  if (draft.guidance) uses.push("methodological guidance");
  if (item.assistance) uses.push(/^translation/i.test(item.assistance) ? "translation and language editing" : "language editing");
  if (!uses.length) return "";
  return "Reviewed by a human mind with the help of AI for "+uses.join(" and ")+". All assessments and final decisions about this report are my own.";
}
function neutralizeDisclosure(item) {
  const text = disclosureText(item);
  if (!text) return;
  // Preserve custom statements and whether the reviewer chose to append one.
  if (item.generated && item.disclosure===item.generated) item.disclosure=text;
  item.generated=text;
}
function identityWarnings(text, target) {
  const patterns = [
    ["email or account handle", /@[\p{L}\p{N}_.-]+/u],
    ["local path", /(?:file:|\b[a-z]:[\\/]|\\\\|~\/|\/(?:users|home|private|var|volumes|tmp)\/)/i],
    ["link or researcher identifier", /(?:https?:\/\/|www\.|\b[\w-]+\.(?:com|org|edu|net|io|ac)\b|\borcid\b|\b\d{4}-\d{4}-\d{4}-\d{3}[\dX]\b)/i],
    ["signature or personal reference", /(?:\b(?:signed|regards|sincerely|yours|dr|prof|professor|ph\.?d|my name is|i am|my own work|our (?:lab|group|previous|earlier|study|paper))\b|^\s*(?:reviewer|name|signature)\s*[:–-])/im],
    ["possible name", /(?:^|\s)\p{Lu}[\p{L}’'-]+[ \t]+\p{Lu}[\p{L}’'-]+(?:[.,]|\s|$)/u],
    ["affiliation", /\b(?:university|department|institute|faculty|laboratory|college|hospital|affiliation|universität|université|üniversitesi)/i]
  ];
  const flags=patterns.filter(([,pattern])=>pattern.test(text)).map(([label])=>label);
  const notes=Object.values(draft.notes);
  if (notes.some(n=>n.location?.trim() && text.includes(n.location.trim()))) flags.push("evidence location");
  if (notes.some(n=>(n.route==="private" || (n.route==="editor")!==(target==="editor")) &&
      n.text?.trim() && text.includes(n.text.trim()))) flags.push("possible private or other-audience wording");
  if (draft.reports[target].basedOn===undefined) flags.push("report without a verified outline");
  return flags;
}
function stale(item) {
  return item.basedOn!==undefined && item.basedOn!==compose();
}
// Bind approval to one action and the exact text. Never store a waiver.
function checkReport(action, text, proceed) {
  const target=audience, item=draft.reports[target], outline=compose();
  if (stale(item)) return notify("review the changed notes before continuing.");
  const flags=identityWarnings(text,target);
  const dialog=node(document.body,"dialog");
  dialog.style.cssText="max-width:min(620px,85vw);background:var(--paper);color:var(--ink);border:1px solid var(--line);border-radius:14px;padding:20px";
  node(dialog,"h2","check anonymity · "+audiences[target]);
  node(dialog,"strong",action);
  if (flags.length) node(dialog,"p","check these possible matches · "+flags.join(", "));
  hint(dialog,"check names, signatures, affiliations, self-citations, links, evidence locations and confidential comments. this check can miss identifying details in any language. return to edit, or continue if the text is appropriate for this destination.");
  node(dialog,"div",text,"result");
  const controls=line(dialog,"flow");
  let closed=false;
  const close=()=>{closed=true;dialog.close();dialog.remove()};
  dialog.oncancel=e=>{e.preventDefault();close()};
  button(controls,"return to edit",close,"primary");
  button(controls,"checked · continue",()=>{
    if (closed) return;
    close();
    if (audience!==target || draft.reports[target]!==item || compose()!==outline || stale(item))
      return notify("the report or its audience changed. check again.");
    proceed();
  });
  dialog.showModal();
}
function report() {
  const head = card();
  select(head,audiences,audience,"report audience",v=>{audience=v;draw()}).className="wide";
  hint(head,"only assessments assigned to this audience enter the outline. check notes from any designs you deselected.");
  const item = draft.reports[audience];
  const outline = compose();
  const outdated = stale(item) && !!item.text;
  if (outdated) {
    node(head,"strong","notes have changed since assembly. check the report for text you moved or removed.");
    hint(head,"assemble again, or revise the report below and confirm your revision. export and ai editing are blocked while the report is outdated.");
  }
  const summary = node(head,"details");
  node(summary,"summary","review the outline");
  node(summary,"div",outline||"assign assessments to this audience in review.","result");
  const box = card("your report");
  const newReport=!item.text;
  const text = field(box,audiences[audience],item,"text",11,"write here or assemble your selected assessments",()=>{
    if (newReport) item.basedOn=outline;
  });
  const actions = line(box);
  if (outdated) {
    const before=item.text;
    const revised=button(actions,"confirm revised report",()=>{
      if (!item.text?.trim() || item.text===before || compose()!==outline) return;
      item.basedOn=outline;
      delete item.originalBasedOn;
      save();draw();
    });
    revised.disabled=true;
    text.addEventListener("input",()=>{revised.disabled=!text.value.trim() || text.value===before});
  }
  function assemble(){
    if (compose()!==outline) return draw();
    item.text=outline;
    item.basedOn=outline;
    delete item.originalBasedOn;
    save();draw();
  }
  button(actions,"assemble from notes",()=>{
    if(!outline) return notify("select an audience for your notes in review first.");
    if(text.value.trim() && text.value!==outline) {
      node(actions,"small","replace current report?");
      button(actions,"replace",assemble);
      button(actions,"cancel",draw);
    } else assemble();
  });
  const ai = card("language and editing");
  node(ai,"small",provider==="off" ? "ai is off · choose a provider in settings" : "using "+provider);
  if (provider.startsWith("chatgpt plan")) openLink(line(ai),"manage usage","https://chatgpt.com/settings/usage");
  field(ai,"translation target",draft,"language",0,"English");
  const edit = line(ai);
  button(edit,"polish in original language",()=>ask("polish",text.value)).disabled=busy;
  button(edit,"translate and polish",()=>ask("translate",text.value)).disabled=busy;
  hint(ai,"only this report goes to the selected provider after you confirm. review every suggested change against your original.");
  if (item.original !== undefined) {
    const original = node(ai,"details");
    node(original,"summary","view pre-edit report");
    node(original,"div",item.original,"result");
    // Older backups have no snapshot binding. Keep them readable, never silently restore.
    if (item.originalBasedOn===outline && item.basedOn===outline) {
      button(original,"restore pre-edit report",()=>{
        if (stale(item) || item.originalBasedOn!==compose()) return notify("the original no longer matches these notes.");
        item.text=item.original;save();draw();
      });
    } else hint(original,"read only · this version may include text now assigned elsewhere.");
  }
  const out = card("final copy");
  const disclosure = field(out,"disclosure for this audience",item,"disclosure",3,"record any assistance accurately, following the journal’s instructions");
  check(out,"append disclosure to the report",item,"append",()=>setTimeout(preview));
  const result = node(out,"div","","result flow");
  const finalText = ()=>text.value.trim()+(item.append && disclosure.value.trim() ? "\n\n"+disclosure.value.trim():"");
  function preview(){result.textContent=finalText()}
  preview();
  text.addEventListener("input",preview);
  disclosure.addEventListener("input",preview);
  const buttons = line(out,"flow");
  for (const format of ["docx","pdf","txt","copy"]) {
    button(buttons,format,()=>{
      if (stale(item)) return notify("check the changed notes at the top of report before export.");
      if (!text.value.trim()) return notify("write a report before exporting.");
      const copy=finalText();
      checkReport(format==="copy" ? "copy to clipboard" : "export "+format,copy,()=>{
        if (copy!==finalText()) return notify("the final copy changed. check again.");
        send("export",{format,audience,text:copy});
      });
    },format==="docx"?"primary":"");
  }
}

function policyReady(mode) {
  const local = provider.startsWith("ollama · local endpoint · ");
  if (provider === "off" || draft.privacy !== (local ? "local" : "cloud")) return false;
  const date = draft.checked;
  if (typeof date !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(date)) return false;
  const day = new Date(date+"T00:00:00Z");
  const now = new Date();
  const today = Date.UTC(now.getFullYear(),now.getMonth(),now.getDate());
  return day.getTime() <= today && day.toISOString().slice(0,10) === date &&
    typeof draft.policySource === "string" && !!draft.policySource.trim() &&
    ["guide","polish","translate"].includes(mode) && draft.permissions?.[mode] === true;
}
function settings() {
  const box = card("confidentiality for this review");
  node(box,"p",context.meta || "current assignment");
  select(box,{strict:"strict confidential · no ai",local:"local ai · ollama on this mac",cloud:"approved cloud ai · external provider"},
    draft.privacy,"processing mode",v=>{
      draft.privacy=v;
      draft.permissions={};
      save();draw();
    }).className="wide";
  hint(box,"every review opens in strict mode. changing modes clears ai permissions. finish any pending request before changing modes.");
  box.querySelector("select").disabled=busy;
  button(box,draft.external ? "block external links and system previews" : "allow external links and system previews…",
    ()=>send("external",{allow:!draft.external}));
  hint(box,"links and non-pdf system previews are blocked by default. opening a file in another app is outside this protection.");
  field(box,"journal policy link or editor instruction",draft,"policySource",0);
  field(box,"date checked",draft,"checked",0,"yyyy-mm-dd").type="date";
  if(draft.privacy!=="strict"){
    hint(box,"check the journal’s rules for this review, including local ai. enter the source and date above. select only permitted uses. each request still requires confirmation.");
    check(box,"generic design questions",draft.permissions,"guide");
    check(box,"polish a report",draft.permissions,"polish");
    check(box,"translate and polish a report",draft.permissions,"translate");
    hint(box,draft.privacy==="local" ? "verify the local service is trusted and cloud forwarding is disabled. model installation may require a download." :
      "only use an approved service. report text can contain confidential material. never send manuscript excerpts.");
  }
  const links = line(box);
  openLink(links,"taylor & francis","https://editorresources.taylorandfrancis.com/reviewer-guidelines/");
  openLink(links,"mdpi","https://www.mdpi.com/reviewers");
  const connection = card("ai connection");
  node(connection,"p",provider);
  hint(connection,"guidance sends the design label. editing sends your selected report. the manuscript, attachments and private fields stay local.");
  const choices = line(connection);
  function connect(action) {
    notify(action==="plan" ? "complete sign-in in your browser or choose a saved account…" : "checking connection…");
    send("configure",{action});
  }
  if(draft.privacy==="cloud"){
    button(choices,"Continue with ChatGPT",()=>connect("plan"),"primary");
    button(choices,"api settings",()=>connect("api"));
  } else if(draft.privacy==="local") button(choices,"choose local model",()=>connect("local"));
  else hint(connection,"strict mode blocks ai requests even when a provider is connected.");
  hint(connection,"chatgpt uses your eligible plan or credits. sign-in is saved in macos keychain. local models run through ollama on this mac. the app asks before sending any text.");
  const controls=line(connection);
  if(provider!=="off") button(controls,"turn off ai",()=>connect("off"),"link");
  button(controls,"sign out of chatgpt",()=>connect("signout"),"link");
  openLink(controls,"manage usage","https://chatgpt.com/settings/usage");
  const storage = card("local drafts");
  hint(storage,"this draft and up to eight earlier versions use a mac keychain key. keep a password-protected backup for recovery on another mac or after losing keychain access. browser drafts use separate storage.");
  const buttons = line(storage);
  button(buttons,"save encrypted backup",()=>send("backup",{draft}));
  button(buttons,"import backup",()=>send("import")).disabled=busy;
  if (versions.length) {
    node(storage,"div","","rule");
    const list = select(storage,Object.fromEntries(versions.map(v=>[v.id,v.label])),versions[0].id,"saved versions",()=>{});
    button(storage,"restore…",()=>send("restore",{id:list.value})).disabled=busy;
  }
  if (draft.legacy) {
    const legacy = node(storage,"details");
    node(legacy,"summary","imported browser workbook · private");
    node(legacy,"div",JSON.stringify(draft.legacy,null,2),"result");
  }
  if (draft.use.length) {
    const log = card("assistance record");
    for (const entry of draft.use) node(log,"p",entry);
  }
}
function externalChanged(value) {
  draft.external=value===true;
  if (page==="settings") draw();
}
function configured(label) {if (provider===label) return; provider=label;if(page==="settings")draw()}
function ask(mode,text) {
  if (busy) return;
  const item=draft.reports[audience];
  if(mode!=="guide" && (stale(item) || text!==item.text))
    return notify("check the changed notes before requesting an edit.");
  if (!policyReady(mode)) {
    openPage("settings");notify("check the mode, provider, policy source, date and permission for this action in settings.");return;
  }
  if (!text.trim()) return notify("write your report before requesting an edit.");
  if (mode==="translate" && !draft.language.trim()) return notify("choose a target language.");
  const selected=provider, language=draft.language;
  function request(){
    if (busy || !policyReady(mode) || selected!==provider || language!==draft.language || (mode!=="guide" && item.text!==text))
      return notify("the report, permission or provider changed. check again.");
    pending = {mode,text,audience,moduleID,provider,language,outline:mode==="guide" ? null : compose()};
    busy=true;
    notify("waiting for ai response…");
    send("request",{mode,text,audience,language,policy:mode,privacy:draft.privacy,provider:selected});
  }
  if (mode==="guide") request();
  else checkReport(mode==="translate" ? "translate and polish with ai" : "polish with ai",text,request);
}
function answer(data) {
  busy=false;
  const req=pending;
  pending=null;
  if (!req) return;
  if (data.provider) req.provider = data.provider;
  if (data.error) {draw();notify(data.error);return}
  const guidance = req.mode==="guide";
  const operation = guidance ? "methodological guidance" : req.mode==="translate" ? "translation into "+req.language+" and language editing" : "language editing";
  draft.use.push(new Date().toLocaleString()+" · "+req.provider+" · "+operation+" · "+(guidance?req.text:req.audience));
  save();
  const dialog=node(document.body,"dialog");
  dialog.style.cssText="max-width:90%;width:620px;background:var(--paper);color:var(--ink);border:1px solid var(--line);border-radius:14px;padding:20px";
  node(dialog,"h2",guidance?"suggested questions":"check the proposed "+audiences[req.audience]);
  if(!guidance) {
    const details=node(dialog,"details");
    node(details,"summary","original report");
    node(details,"div",req.text,"result");
  }
  let questions=[];
  if(guidance) {
    try {
      const parsed=JSON.parse(data.output.replace(/^```(?:json)?\s*|\s*```$/gi,""));
      if(Array.isArray(parsed)) questions=parsed.filter(q=>q && ["ask","where","find"].every(k=>typeof q[k]==="string" && q[k].trim())).slice(0,6);
    } catch {}
  }
  const choices=[];
  if(questions.length) {
    hint(dialog,"select only questions that fit this paper. check each suggested location and search term.");
    const list=node(dialog,"div","","result");
    for (const q of questions) {
      const label=node(list,"label");
      const box=node(label,"input");
      box.type="checkbox";
      label.append(" "+q.ask);
      hint(label,q.where+" · "+q.find);
      choices.push(box);
    }
  } else node(dialog,"div",data.output,"result");
  const actions=line(dialog,"flow");
  const close=()=>{dialog.close();dialog.remove();draw();notify("")};
  button(actions,"dismiss",close);
  dialog.oncancel=e=>{e.preventDefault();close()};
  if (guidance && !questions.length) {
    hint(dialog,"the response format could not be imported. copy individual questions into review.");
  } else {
    const accept=button(actions,guidance?"add selected questions":"accept edited copy",()=>{
      if (guidance) {
        const list=draft.custom[req.moduleID] ||= [];
        for (const q of questions.filter((_,i)=>choices[i].checked)) if(!list.some(old=>old.ask===q.ask)) list.push({ask:q.ask,where:q.where,find:q.find});
        draft.guidance=true;
        moduleID=req.moduleID;
        page="review";
      } else {
        const item=draft.reports[req.audience];
        if (item.text!==req.text || compose(req.audience)!==req.outline) {
          hint(dialog,"report or notes changed. dismiss this suggestion and review the current report.");return;
        }
        item.original=req.text;
        item.originalBasedOn=item.basedOn=req.outline;
        item.text=data.output;
        item.assistance=req.mode==="translate" ? "translation and language editing" : "language editing";
        audience=req.audience;
        page="report";
      }
      for(const report of Object.values(draft.reports)){
        const statement=disclosureText(report);
        if (!statement) continue;
        if (!report.disclosure || report.disclosure===report.generated) {
          report.disclosure=statement;
          report.append=true;
        }
        report.generated=statement;
      }
      save();close();window.scrollTo(0,0);
    },"primary");
    if(guidance) {
      accept.disabled=true;
      for(const box of choices) box.onchange=()=>{accept.disabled=!choices.some(item=>item.checked)};
    }
  }
  dialog.showModal();
}


// Treat imported files as data. Reject invalid shapes before replacing a draft.
function validateImport(next) {
  const record = value => value && typeof value==="object" && !Array.isArray(value);
  const optionalText = value => value===undefined || typeof value==="string";
  const valid = record(next) && record(next.reports) && record(next.notes) &&
    record(next.custom) && record(next.designs) && Array.isArray(next.use) &&
    next.use.every(v=>typeof v==="string") && optionalText(next.language) &&
    ["author","editor"].every(id=>{
      const item=next.reports[id];
      return record(item) && ["text","basedOn","original","originalBasedOn","disclosure","generated","assistance"].every(k=>optionalText(item[k]));
    }) && Object.values(next.notes).every(n=>record(n) && Object.hasOwn(routes,n.route) &&
      optionalText(n.text) && optionalText(n.location)) &&
    Object.values(next.custom).every(list=>Array.isArray(list) && list.every(q=>
      record(q) && typeof q.ask==="string" && optionalText(q.find) && optionalText(q.where)));
  if (!valid) return notify("this backup has an invalid draft format.");
  send("validated",{draft:next});
}

send("ready");
