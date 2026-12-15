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
function cleanup(parent,el,title) {
  let previous;
  const control=button(parent,"clean up",()=>{
    if (previous===undefined) {
      if (!el.value) return;
      previous=el.value;
      el.value="";
    } else {
      if (el.value) return;
      el.value=previous;
      previous=undefined;
    }
    el.dispatchEvent(new Event("input",{bubbles:true}));
  },"link");
  const refresh=()=>{
    if (el.value) previous=undefined;
    control.textContent=previous===undefined ? "clean up" : "undo clean up";
    control.setAttribute("aria-label",control.textContent+" · "+title);
    control.disabled=previous===undefined && !el.value;
  };
  el.addEventListener("input",refresh);
  refresh();
  return control;
}
function fieldControls(parent,label,el,title) {
  const controls=line(parent);
  const clear=cleanup(controls,el,title);
  const toggle=button(controls,"hide text box",()=>{
    label.hidden=!label.hidden;
    clear.hidden=label.hidden;
    toggle.textContent=label.hidden ? "restore text box" : "hide text box";
    toggle.setAttribute("aria-label",toggle.textContent+" · "+title);
    notice.hidden=!label.hidden;
  },"link");
  toggle.setAttribute("aria-label","hide text box · "+title);
  const notice=node(controls,"small",title+" hidden · content is kept and still used."+(title==="your assessment" || title==="evidence location" ? " remove the question to exclude its assessment from reports." : ""));
  notice.hidden=true;
}
function field(parent,title,obj,key,rows=3,placeholder="",onEdit) {
  const label = node(parent,"label",title);
  const el = node(label,rows ? "textarea" : "input");
  el.value = obj[key] || "";
  if (rows) el.rows = rows;
  el.placeholder = placeholder;
  el.oninput = () => {const removing=!!obj[key]&&!el.value;obj[key] = el.value; onEdit?.(); save(removing)};
  fieldControls(parent,label,el,title);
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
function save(checkpoint=false) {
  byId("save").textContent = "saving…";
  send("save",{draft,sequence:++sequence,checkpoint:checkpoint===true});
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
  reviewPlan.reset();
  context = data;
  draft = data.draft;
  moduleID="core";
  page="review";
  audience="author";
  notify("");
  window.scrollTo(0,0);
  draft.notes ||= {};
  draft.reports ||= {author:{},editor:{}};
  draft.custom ||= {};
  draft.designs ||= {};
  draft.hidden ||= {};
  for (const item of Object.values(draft.reports)) neutralizeDisclosure(item);
  // A reopened, restored or imported draft can never grant permission.
  draft.privacy = "strict";
  draft.policy = "off";
  draft.permissions = {};
  draft.external = false;
  busy = false;
  pending = null;
  draft.language ??= "";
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
  reviewPlan.redraw();
  [...byId("nav").children].forEach(b=>b.setAttribute("aria-current",String(b.textContent===page)));
  main.replaceChildren();
  ({review,evidence,report,settings})[page]();
}
function openLink(parent,label,url) {
  const b = button(parent,label,()=>send("link",{url}),"link");
  b.title = url;
}
function questionsFor(m) {
  return m.questions.concat(draft.custom[m.id] || []);
}
function activeDesign(m) {return m.id==="core" || draft.designs[m.id]===true}
function changePlan(restore) {
  if (busy) return notify("finish the current request first.");
  const current={designs:draft.designs,custom:draft.custom,notes:draft.notes,hidden:draft.hidden,cursor:draft.cursor||""};
  const next=restore ? draft.previousPlan : {designs:{},custom:{},notes:{},hidden:{}};
  if (!next) return;
  for (const target of Object.keys(audiences)) {
    const item=draft.reports[target];
    if (item.text && item.basedOn===undefined) item.basedOn=snapshot(target);
  }
  draft.previousPlan=current;
  for (const key of Object.keys(current)) draft[key]=next[key];
  moduleID="core";
  reviewPlan.reset();save(true);draw();
}
function review() {
  const box = card();
  const head = line(box,"between");
  node(head,"h2","review plan");
  const progress = node(head,"small");
  reviewPlan.redraw();
  const update=reviewPlan.controls(box,progress);
  const expanded=reviewPlan.focused()?node(box,"details","","flow"):box;
  if(expanded!==box)node(expanded,"summary","plan settings and study designs");
  const options=node(expanded,"details");
  node(options,"summary","reset or recover plan");
  hint(options,"reset starts with the default questions and blank assessments. reports, evidence links and settings stay in place. the last plan can be restored. resetting again replaces that recovery copy.");
  button(options,"reset review plan",()=>{
    const confirm=line(options);
    button(confirm,"confirm reset",()=>changePlan(false));
    button(confirm,"cancel",draw);
  }).disabled=busy;
  if (draft.previousPlan) button(options,"swap with previous plan",()=>changePlan(true)).disabled=busy;
  const chosen = window.methods.filter(activeDesign);
  if (!chosen.some(m=>m.id===moduleID)) moduleID = "core";
  const details = node(expanded,"details");
  node(details,"summary",chosen.length===1 ? "choose study designs" : "change study designs");
  hint(details,"combine methods as needed. switching designs keeps your notes.");
  for (const m of window.methods.slice(1)) {
    check(details,m.label,draft.designs,m.id,()=>{
      moduleID = draft.designs[m.id] ? m.id : "core";
      reviewPlan.reset();draw();
    });
  }
  if(draft.privacy!=="strict")field(expanded,"translation target",draft,"language",0,"choose a target language");
  const modules = line(expanded,"flow");
  const body = node(main,"div");
  function renderQuestions() {
    const current = window.methods.find(design=>design.id===moduleID) || window.methods[0];
    modules.replaceChildren();
    body.replaceChildren();
    const active = window.methods.filter(activeDesign);
    for (const m of active) {
      button(modules,m.label,()=>{moduleID=m.id;reviewPlan.reset();draw()},moduleID===m.id?"primary":"");
    }
    const m = current;
    const all = questionsFor(m);
    const questions = all.filter(q=>!draft.hidden[m.id+"|"+q.ask]);
    update();
    const refs = node(body,"details","","guidance");
    node(refs,"summary","method guidance · "+m.label);
    const links = line(refs);
    for (const source of m.sources) openLink(links,source.label,source.url);
    hint(refs,"use these prompts to guide your judgment. search the selected pdf or check the evidence tab for page references.");
    button(refs,busy?"working…":"suggest more questions with ai",()=>ask("guide",m.label),"link").disabled=busy;
    if (questions.length!==all.length) {
      const removed=node(body,"details");
      node(removed,"summary","removed questions · "+(all.length-questions.length));
      for (const q of all.filter(q=>draft.hidden[m.id+"|"+q.ask])) {
        node(removed,"p",q.ask);
        button(removed,"restore question",()=>{delete draft.hidden[m.id+"|"+q.ask];save();draw()});
      }
    }
    for (const q of questions) {
      const key = m.id+"|"+q.ask;
      if(reviewPlan.focused()&&reviewPlan.focused()!==key)continue;
      const row = node(body,"section","","review-card");
      node(row,"small",m.label+" · "+(questions.indexOf(q)+1)+" / "+questions.length);
      const note = draft.notes[key] || {route:"private"};
      node(row,"h3",q.ask,"note");
      if (q.where) hint(row,q.where);
      if (q.find) button(row,"find “"+q.find+"”",()=>send("find",{term:q.find}),"chip");
      const changed = () => { draft.notes[key]=note; draft.cursor=key; update() };
      reviewPlan.bookmarks(row,note,key,changed);
      field(row,"evidence location",note,"location",0,"page, table, supplement or registry entry",changed);
      field(row,"your assessment",note,"text",3,"what did you find? what matters, and why?",changed);
      const route = select(line(row,"flow"),routes,note.route,"use assessment as",v=>{note.route=v;changed();save();if (note.original!==undefined) draw()});
      route.title = "choose where this assessment belongs";
      reviewPlan.stateControls(row,note,route,changed);
      const actions=line(row,"flow");
      for (const [mode,label] of [["translate-only","translate only"],["translate","translate and polish"]]) {
        button(actions,label,()=>ask(mode,note.text||"",key)).disabled=busy;
      }
      if (note.original!==undefined) {
        const original=node(row,"details");
        node(original,"summary","pre-edit assessment");
        node(original,"div",note.original,"result");
        if (note.originalRoute===note.route) button(original,"restore assessment",()=>{
          if (note.originalRoute!==note.route) return notify("the audience changed. check the original privately.");
          note.text=note.original;note.operations=note.originalOperations||[];
          delete note.original;delete note.originalOperations;delete note.originalRoute;save(true);draw();
        });
        else hint(original,"read only · the audience has changed.");
      }
      button(actions,"remove question",()=>{
        draft.hidden[key]=true;
        save();draw();notify("question removed. recover it with its notes under removed questions.");
      },"link");
    }
    const extra = node(body,"section");
    const custom = node(extra,"input");
    custom.placeholder = "add a review question";
    custom.setAttribute("aria-label","your own question");
    fieldControls(extra,custom,custom,"your own question");
    button(line(extra,"flow"),"add question",()=>{
      const ask=custom.value.trim();
      if (!ask || all.some(q=>q.ask===ask)) return notify("enter a new question or restore it from removed questions.");
      (draft.custom[m.id] ||= []).push({ask});
      if(reviewPlan.focused())reviewPlan.go(m.id+"|"+ask);else{save();draw();}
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
// A note is eligible only when its question still belongs to the active plan.
function entries(target) {
  const result=[];
  const seen=new Set();
  for (const design of window.methods.filter(activeDesign)) {
    for (const q of questionsFor(design)) {
      const key=design.id+"|"+q.ask;
      const note=draft.notes[key];
      if (!note?.text?.trim() || note.reviewState==="na" || draft.hidden[key] || seen.has(key)) continue;
      const route=note.route;
      if (!Object.hasOwn(routes,route)) continue;
      const to=route==="editor" ? "editor" : route==="private" ? "private" : "author";
      if (target!==to) continue;
      seen.add(key);
      result.push({key,question:q.ask,location:note.location||"",text:note.text,route});
    }
  }
  return result;
}
function snapshot(target=audience) {
  return JSON.stringify(entries(target).map(n=>[n,draft.notes[n.key].operations||[]]));
}
function compose(target=audience) {
  const groups = {strength:"Strengths",major:"Major comments",minor:"Minor comments",editor:"Confidential comments to the editor"};
  const result = [];
  const selected=entries(target);
  for (const [key,label] of Object.entries(groups)) {
    const notes=selected.filter(n=>n.route===key);
    if (notes.length) result.push(label+"\n"+notes.map((n,i)=>(i+1)+". "+(n.location.trim()?n.location.trim()+" — ":"")+n.text.trim()).join("\n\n"));
  }
  return result.join("\n\n");
}
const provenance="Prepared by a human reviewer using Referee.";
const actionsUsed={"translate-only":"translation",translate:"translation and language editing",polish:"language editing",
  synthesize:"drafting from reviewer assessments in the selected language",guide:"methodological guidance"};
function operations(item) {
  if (Array.isArray(item.operations)) return item.operations;
  if (item.assistance) return [/^translation/i.test(item.assistance) ? "translate" : "polish"];
  return [];
}
function noteOperations(target) {
  return [...new Set(entries(target).flatMap(n=>operations(draft.notes[n.key])))];
}
function disclosureText(item) {
  const used=new Set(operations(item));
  if (draft.guidance) used.add("guide");
  const labels=[...used].filter(k=>Object.hasOwn(actionsUsed,k)).map(k=>actionsUsed[k]);
  return provenance+(labels.length ? " AI assistance was used for "+labels.join(", ")+".": "");
}
function neutralizeDisclosure(item) {
  // Retain user-written additions, keeping provenance separate from editable text.
  const generated=disclosureText(item);
  if (item.disclosure===undefined || item.disclosure===item.generated) item.disclosure="";
  else if (typeof item.disclosure==="string") {
    // Older drafts may lack the generated field. Remove only a known credit
    // at the beginning, keeping any separate journal-specific text intact.
    const extra=item.disclosure.replace(/^\s*Prepared by a human reviewer using Referee \(https:\/\/github\.com\/[a-z\d-]+\/referee\)\.(?=\s|$)/i,provenance);
    if (extra!==item.disclosure) {
      const prefix=extra.startsWith(generated) && /^\s|^$/.test(extra.slice(generated.length)) ? generated : provenance;
      item.disclosure=extra.slice(prefix.length).trimStart();
    }
  }
  item.generated=generated;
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
  const flags=patterns.filter(([,pattern])=>pattern.test(text.replace(provenance,""))).map(([label])=>label);
  const notes=Object.values(draft.notes);
  if (notes.some(n=>n.location?.trim() && text.includes(n.location.trim()))) flags.push("evidence location");
  if (audienceWarning(text,target)) flags.push("possible private or other-audience wording");
  if (draft.reports[target] && draft.reports[target].basedOn===undefined) flags.push("report without a verified outline");
  return flags;
}
function stale(item) {
  return !!item.text && item.basedOn!==undefined && item.basedOn!==snapshot();
}
// Bind approval to one action and the exact text. Never store a waiver.
function checkReport(action, text, proceed, target=audience, single=false) {
  const item=draft.reports[target], outline=snapshot(target);
  if (!single && stale(item)) return notify("review the changed notes before continuing.");
  const flags=identityWarnings(text,target);
  const dialog=node(document.body,"dialog");
  dialog.style.cssText="max-width:min(620px,85vw);background:var(--paper);color:var(--ink);border:1px solid var(--line);border-radius:14px;padding:20px";
  node(dialog,"h2","check anonymity · "+(audiences[target]||"private assessment"));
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
    if (snapshot(target)!==outline || (!single && (audience!==target || draft.reports[target]!==item || stale(item))))
      return notify("the report or its audience changed. check again.");
    proceed();
  });
  dialog.showModal();
}
function report() {
  const head = card();
  select(head,audiences,audience,"report audience",v=>{audience=v;draw()}).className="wide";
  hint(head,"only visible assessments assigned to this audience enter the outline. removed questions and deselected designs are excluded.");
  const item = draft.reports[audience];
  const outline = compose(), stamp=snapshot();
  const outdated = stale(item) && !!item.text;
  if (outdated) {
    outlineChanges(head,item,entries(audience));
    node(head,"strong","notes have changed since assembly. check the report for text you moved or removed.");
    hint(head,"assemble again, or revise the report below and confirm your revision. export and ai editing are blocked while the report is outdated.");
  }
  const summary = node(head,"details");
  node(summary,"summary","review the outline");
  node(summary,"div",outline||"assign assessments to this audience in review.","result");
  reviewPlan.reportLinks(head,entries(audience));
  const box = card("your report");
  const newReport=!item.text;
  const text = field(box,audiences[audience],item,"text",11,"write here or assemble your selected assessments",()=>{
    if (newReport) item.basedOn=stamp;
  });
  const actions = line(box);
  if (outdated) {
    const before=item.text;
    const revised=button(actions,"confirm revised report",()=>{
      if (!item.text?.trim() || item.text===before || snapshot()!==stamp) return;
      item.basedOn=stamp;
      delete item.originalBasedOn;
      save();draw();
    });
    revised.disabled=true;
    text.addEventListener("input",()=>{revised.disabled=!text.value.trim() || text.value===before});
  }
  function assemble(){
    if (snapshot()!==stamp) return draw();
    item.text=outline;
    item.operations=noteOperations(audience);
    item.basedOn=stamp;
    delete item.originalBasedOn;
    save(true);draw();
  }
  button(actions,"assemble from notes",()=>{
    if(!outline) return notify("select an audience for your notes in review first.");
    if(text.value.trim() && text.value!==outline) {
      node(actions,"small","replace current report?");
      button(actions,"replace",assemble);
      button(actions,"cancel",draw);
    } else assemble();
  });
  const ai = card("drafting and language");
  button(ai,"draft report from assessments",()=>ask("synthesize",text.value)).disabled=busy;
  hint(ai,"draft connected paragraphs in the target language using only the selected questions, evidence locations and your assessments. verify every claim before replacing your report.");
  node(ai,"small",provider==="off" ? "ai is off · choose a provider in settings" : "using "+provider);
  if (provider.startsWith("chatgpt plan")) openLink(line(ai),"manage usage","https://chatgpt.com/settings/usage");
  field(ai,"translation target",draft,"language",0,"choose a target language");
  const edit = line(ai);
  button(edit,"polish in original language",()=>ask("polish",text.value)).disabled=busy;
  button(edit,"translate only",()=>ask("translate-only",text.value)).disabled=busy;
  button(edit,"translate and polish",()=>ask("translate",text.value)).disabled=busy;
  hint(ai,"editing sends this report after confirmation. review every suggested change against your original.");
  if (item.original !== undefined && !audienceWarning(item.original,audience)) {
    const original = node(ai,"details");
    node(original,"summary","view pre-edit report");
    node(original,"div",item.original,"result");
    // Older backups have no snapshot binding. Keep them readable, never silently restore.
    if (item.originalBasedOn===stamp && item.basedOn===stamp) {
      button(original,"restore pre-edit report",()=>{
        if (stale(item) || item.originalBasedOn!==snapshot()) return notify("the original no longer matches these notes.");
        item.text=item.original;item.operations=item.originalOperations||operations(item);save(true);draw();
      });
    } else hint(original,"read only · this version may include text now assigned elsewhere.");
  }
  const out = card("final copy");
  neutralizeDisclosure(item);
  const automatic=disclosureText(item);
  item.append ??= true;
  const disclosure=field(out,"additional disclosure for this audience",item,"disclosure",3,"add journal-specific details as needed");
  check(out,"include additional disclosure",item,"append",preview);
  const result = node(out,"div","","result flow");
  const finalText = ()=>[text.value.trim(),automatic,item.append ? disclosure.value.trim() : ""].filter(Boolean).join("\n\n");
  const size=node(out,"small");
  function preview(){
    const value=finalText();
    result.textContent=value;
    const words=typeof Intl.Segmenter==="function"
      ?[...new Intl.Segmenter(undefined,{granularity:"word"}).segment(value)].filter(part=>part.isWordLike).length
      :value.trim().split(/\s+/).filter(Boolean).length;
    size.textContent=words+" words · "+Array.from(value).length+" characters including disclosure";
  }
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
    Object.hasOwn(actionsUsed,mode) && draft.permissions?.[mode] === true;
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
    check(box,"translate only · assessment or report",draft.permissions,"translate-only");
    check(box,"translate and polish · assessment or report",draft.permissions,"translate");
    check(box,"draft from routed assessments and questions",draft.permissions,"synthesize");
    hint(box,draft.privacy==="local" ? "verify the local service is trusted and cloud forwarding is disabled. model installation may require a download." :
      "only use an approved service. report text can contain confidential material. never send manuscript excerpts.");
  }
  const connection = card("ai connection");
  node(connection,"p",provider);
  hint(connection,"guidance sends the design label. editing sends a selected report or one assessment with its question and location, including a private note only if explicitly selected. drafting sends the routed assessments, questions and locations for one audience.");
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
let requestNumber=0;
function stillCurrent(req) {
  if (req.session!==draft || req.provider!==provider || req.language!==draft.language ||
      req.privacy!==draft.privacy || req.source!==draft.policySource || req.checked!==draft.checked ||
      !policyReady(req.mode))return false;
  if (req.scope==="guide") return window.methods.some(m=>m.id===req.moduleID && activeDesign(m));
  if (snapshot(req.audience)!==req.outline) return false;
  if (req.scope==="assessment") return draft.notes[req.key]===req.item && req.item.text===req.text;
  return draft.reports[req.audience]===req.item && (req.item.text||"")===req.text;
}
function ask(mode,text,key) {
  if (busy) return;
  const guide=mode==="guide", synthesis=mode==="synthesize";
  const scope=guide ? "guide" : key ? "assessment" : "report";
  if (!policyReady(mode)) {
    openPage("settings");notify("check the mode, provider, policy source, date and permission for this action in settings.");return;
  }
  const item=key ? draft.notes[key] : draft.reports[audience];
  const target=!key ? audience : item?.route==="private" ? "private" : item?.route==="editor" ? "editor" : "author";
  const fields={};
  if (key) {
    const entry=entries(target).find(n=>n.key===key);
    if (!entry || entry.text!==text || !["translate-only","translate"].includes(mode))
      return notify("write an assessment before requesting translation.");
    Object.assign(fields,entry);
  } else if (!guide) {
    if ((stale(item) && item.text) || text!==(item.text||""))
      return notify("check the changed notes before requesting an edit.");
    if (synthesis) {
      fields.assessments=entries(target);
      if (!fields.assessments.length) return notify("route at least one current assessment to this audience.");
    }
  }
  if (!synthesis && !text.trim()) return notify("write your report before requesting an edit.");
  if (["translate-only","translate","synthesize"].includes(mode) && !draft.language.trim()) return notify("choose a target language.");
  const payload={mode,scope,text,audience:target,language:draft.language,policy:mode,privacy:draft.privacy,provider,
    requestID:String(++requestNumber),...fields};
  const req={...payload,session:draft,item,moduleID,source:draft.policySource,checked:draft.checked,outline:guide ? null : snapshot(target)};
  function request(){
    if (busy || !stillCurrent(req)) return notify("the text, permission or provider changed. check again.");
    pending=req;
    busy=true;
    notify("waiting for ai response…");
    send("request",payload);
  }
  if (guide) return request();
  const preview=key ? [fields] : fields.assessments;
  const content=preview ? preview.map(n=>[n.question,n.location,n.text].filter(Boolean).join("\n")).join("\n\n") : text;
  checkReport(actionsUsed[mode]+" · "+scope,content,request,target,!!key);
}
function answer(data) {
  const req=pending;
  if (!req || req.requestID!==data.requestID) return;
  busy=false;
  pending=null;
  if (data.error || !data.output?.trim() || (data.provider && data.provider!==req.provider)){
    draw();notify(data.error||"the result was empty or the provider changed.");return;
  }
  if(!stillCurrent(req)){
    draw();notify("the source, permissions or provider changed. the previous suggestion was discarded.");return;
  }
  const guidance = req.scope==="guide";
  const assessment = req.scope==="assessment";
  draft.use.push(new Date().toLocaleString()+" · "+req.provider+" · "+actionsUsed[req.mode]+" · "+(guidance?req.text:req.scope+" · "+req.audience));
  save();
  const dialog=node(document.body,"dialog");
  dialog.style.cssText="max-width:90%;width:620px;background:var(--paper);color:var(--ink);border:1px solid var(--line);border-radius:14px;padding:20px";
  node(dialog,"h2",guidance?"suggested questions":assessment?"check the proposed assessment":"check the proposed "+audiences[req.audience]);
  if(!guidance) {
    const details=node(dialog,"details");
    details.open=true;
    const source=req.mode==="synthesize"?req.assessments.map(n=>n.text).join("\n\n"):req.text;
    node(details,"summary",assessment?"original assessment":req.mode==="synthesize"?"routed assessments":"original report");
    node(details,"div",source,"result");
    if(req.mode==="synthesize"&&req.text?.trim())hint(dialog,"accepting will replace your existing report. a checkpoint will be saved.");
    node(dialog,"h3","suggested wording");
    hint(dialog,"check qualifications, negation, quotations and numerical claims before accepting.");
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
  const numbers=guidance?null:numberCheck(dialog,req,data.output);
  const actions=line(dialog,"flow");
  let closed=false;
  const close=()=>{closed=true;dialog.close();dialog.remove();draw();notify("")};
  button(actions,"dismiss",close);
  dialog.oncancel=e=>{e.preventDefault();close()};
  if (guidance && !questions.length) {
    hint(dialog,"the response format could not be imported. copy individual questions into review.");
  } else {
    const accept=button(actions,guidance?"add selected questions":"accept edited copy",()=>{
      if (closed || (numbers&&!numbers.checked))return;
      if (!stillCurrent(req)) {
        hint(dialog,"the assessment, report, plan or permission changed. dismiss this suggestion and check the current text.");return;
      }
      if (guidance) {
        const list=draft.custom[req.moduleID] ||= [];
        const design=window.methods.find(m=>m.id===req.moduleID);
        for (const q of questions.filter((_,i)=>choices[i].checked))
          if(!questionsFor(design).some(old=>old.ask===q.ask)) list.push({ask:q.ask,where:q.where,find:q.find});
        draft.guidance=true;
        moduleID=req.moduleID;
        reviewPlan.reset();page="review";
      } else {
        const item=req.item;
        item.original=req.text;
        item.originalOperations=operations(item);
        item.text=data.output;
        const used=req.mode==="synthesize" ? noteOperations(req.audience) : operations(item);
        item.operations=[...new Set([...used,req.mode])];
        if (assessment) {
          item.originalRoute=item.route;
          if(reviewPlan.focused()!==req.key)reviewPlan.reset();
          page="review";moduleID=req.moduleID;
        } else {
          item.originalBasedOn=item.basedOn=req.outline;
          audience=req.audience;page="report";
        }
      }
      for(const report of Object.values(draft.reports)) neutralizeDisclosure(report);
      save(true);close();if (!assessment) window.scrollTo(0,0);
    },"primary");
    if(numbers){
      accept.disabled=true;
      numbers.onchange=()=>{accept.disabled=!numbers.checked};
    }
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
  const validOps=arr=>arr===undefined || (Array.isArray(arr) && arr.every(k=>typeof k==="string" && Object.hasOwn(actionsUsed,k)));
  const validEdits=item=>record(item) && optionalText(item.text) && optionalText(item.original) &&
    validOps(item.operations) && validOps(item.originalOperations);
  const validPlan=plan=>record(plan) && optionalText(plan.cursor) && record(plan.notes) && record(plan.custom) && record(plan.designs) &&
    (plan.hidden===undefined || (record(plan.hidden) && Object.values(plan.hidden).every(v=>typeof v==="boolean"))) &&
    Object.values(plan.notes).every(n=>validEdits(n) && Object.hasOwn(routes,n.route) && optionalText(n.location) && reviewPlan.valid(n)) &&
    Object.values(plan.custom).every(list=>Array.isArray(list) && list.every(q=>
      record(q) && typeof q.ask==="string" && optionalText(q.find) && optionalText(q.where)));
  const valid = validPlan(next) && record(next.reports) && Array.isArray(next.use) &&
    (next.previousPlan===undefined || (validPlan(next.previousPlan) && record(next.previousPlan.hidden))) &&
    next.use.every(v=>typeof v==="string") && optionalText(next.language) &&
    ["author","editor"].every(id=>{
      const item=next.reports[id];
      return validEdits(item) && ["basedOn","originalBasedOn","disclosure","generated","assistance"].every(k=>optionalText(item[k]));
    });
  if (!valid) return notify("this backup has an invalid draft format.");
  send("validated",{draft:next});
}

send("ready");
