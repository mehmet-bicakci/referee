"use strict";
const byId = id => document.getElementById(id);
const send = (type, payload = {}) => window.webkit.messageHandlers.review.postMessage({type, ...payload});
const tabs = ["reading","review","report","evidence","checks","revisions","forms","assistance","settings"];
const audiences = {author:"comments to authors", editor:"confidential editor comments"};
const routes = {private:"private note", strength:"strength", major:"major point", minor:"minor point", editor:"editor only"};
let page = "review", audience = "author", moduleID = "core", provider = "off", busy = false;
let hits = [], scanStatus = "", versions = [], draft, context, pending, sequence = 0;
let earlierKey="", earlierAudience="author", earlierResult=null;
// View state only: never part of a draft, report or provider request.
const evidenceQueueViews=new Map();
let evidenceQueueReturn=null;
const reportOutputViews=new Map();
let reportOutputBusy=null,reportOutputSerial=0;
const reportFormats={copy:"journal portal · copy text",docx:"Word document (.docx)",pdf:"PDF document (.pdf)",txt:"plain text file (.txt)"};
const reportFormatHelp={copy:"Copy only this audience’s exact text for the journal form.",
  docx:"An editable file, with recognized report headings styled.",
  pdf:"A fixed-layout file for this audience, with recognized report headings styled.",
  txt:"A UTF-8 file with the exact text and no styling."};
function reportExportResult(data){
  const job=reportOutputBusy;
  if(!job||data.request!==job.request||data.audience!==job.target||
      !["saved","copied","cancelled","failed"].includes(data.status))return;
  reportOutputBusy=null;
  job.view.status={saved:"Saved "+reportFormats[job.format]+". Nothing was submitted.",
    copied:"Copied for the journal portal. Clipboard clears in one minute if Referee stays open and the clipboard is unchanged.",
    cancelled:"Export canceled. No file was saved.",
    failed:"Export could not finish. Check the message, then try again."}[data.status];
  for(const view of reportOutputViews.values())view.paint?.();
}
let nextPinRequest=0, pendingPagePin=null, nextEvidenceRequest=0;
const questionSearches=new Map();
const assistantLevels={manual:"human reviewed",writing:"ai writing tools · reviewer text only"};
const writingActions=new Set(["translate-only","translate","polish","synthesize"]);
let assistanceLevel="manual";
let reportImportBusy=false, reportImportTarget="mixed", reportImport=null;
let reportImportInline=false, reportImportRequest=null, reportImportSerial=0;
let reportFill=false, comparePair=null;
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
  el.oninput = () => {const clear=!!obj[key]&&!el.value;obj[key] = el.value; onEdit?.(); save(clear)};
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
  Clips.remember();
  byId("save").textContent = "saving…";
  savePhase="saving";
  refreshRecovery();
  send("save",{draft,sequence:++sequence,checkpoint:checkpoint===true});
}
let lastSavedAt="",checkpointView=null,checkpointSerial=0,savePhase="saved",recoveryView=null;
let checkpointSelection="",checkpointAudience="author";
function savedStatus(){return lastSavedAt?(context.protected?"encrypted · ":"saved locally · ")+lastSavedAt:"new local draft"}
function saved(data) {
  if (data.sequence && data.sequence < sequence) return;
  if(typeof data.savedAt==="string")lastSavedAt=data.savedAt;
  byId("save").textContent = data.error || (lastSavedAt?savedStatus():"saved locally");
  byId("save").className = data.error ? "error" : "";
  versions = Array.isArray(data.history)?data.history:versions;
  savePhase=data.error?"failed":"saved";
  byId("retry").hidden=!data.error;
  byId("retry").onclick=()=>save();
  refreshRecovery();
}
function openPage(tab,moveFocus=false) {
  if(tab!=="settings")checkpointView=null;
  if(tab!=="review")evidenceQueueReturn=null;
  page = tab;
  notify("");
  draw();
  window.scrollTo(0,0);
  if(moveFocus)main.focus({preventScroll:true});
}
function start(data) {
  context = data;
  resetNavigation();resetPinVerification();
  evidenceQueueViews.clear();evidenceQueueReturn=null;
  reportOutputViews.clear();reportOutputBusy=null;
  byId("save").className="";
  byId("retry").hidden=true;
  earlierKey=data.earlierRounds?.[0]?.key || "";
  earlierAudience="author";
  earlierResult=null;
  pendingPagePin=null;
  questionSearches.clear();
  assistanceLevel="manual";
  reportImportBusy=false;reportImportTarget="mixed";reportImport=null;reportFill=false;comparePair=null;
  reportImportInline=false;reportImportRequest=null;
  draft = data.draft;
  delete draft.reviewerPersonas;
  delete draft.panelPersonas;
  const candidateAnswers=draft.guidedAnswers;
  draft.guidedAnswers=(candidateAnswers && typeof candidateAnswers==="object" && !Array.isArray(candidateAnswers)) ?
    Object.fromEntries(Object.entries(candidateAnswers).filter(([key,a])=>key.includes("|")&&a&&
      typeof a.text==="string"&&typeof a.location==="string"&&Object.hasOwn(routes,a.route))) : {};
  if(draft.reviewPanel && !validReviewPanel(draft.reviewPanel))delete draft.reviewPanel;
  if(draft.reviewPanel && !draft.reviewPanel.batchID)draft.reviewPanel.batchID="prior-comparison";
  draft.panelResolutions=cleanPanelResolutions(draft.panelResolutions);
  if(draft.fullReviewDraft && (!Array.isArray(draft.fullReviewDraft?.packet?.anchors) ||
     !Array.isArray(draft.fullReviewDraft?.packet?.coverage) || !Array.isArray(draft.fullReviewDraft?.result?.findings))) delete draft.fullReviewDraft;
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
  if(typeof draft.language!=="string")draft.language="";
  draft.use ||= [];
  versions = Array.isArray(data.history)?data.history:[];
  recoveryView=null;checkpointSelection="";checkpointAudience="author";savePhase="saved";
  provider = data.provider;
  byId("title").textContent = data.title;
  byId("title").title = data.title;
  byId("meta").textContent = data.meta;
  lastSavedAt=data.savedAt||"";checkpointView=null;
  byId("save").textContent = data.exists&&!lastSavedAt?"saved locally":savedStatus();
  Sessions.start();
  draw();
}
function draw() {
  Sessions.navigate();
  main.replaceChildren();
  ({review,evidence,report,settings,assistance,reading:Clips.page,checks:consistencyPage,revisions:revisionsPage,forms:journalForms,"earlier rounds":earlierRoundsPage})[page]();
}
function earlierRoundsPage() {
  const box=card("earlier rounds · read-only");
  hint(box,"these are the last saved drafts, not proof of what was submitted. compare them with the author response in the pdf pane. nothing is carried into this round automatically.");
  const columns=line(box);
  const rounds=Object.fromEntries(context.earlierRounds.map(r=>[r.key,r.label]));
  const show=()=>{earlierResult=null;draw();};
  select(columns,rounds,earlierKey,"earlier draft",value=>{earlierKey=value;show();});
  select(columns,audiences,earlierAudience,"earlier report audience",value=>{earlierAudience=value;show();});
  if (!earlierResult) {
    hint(box,"loading the saved report locally…");
    send("earlier-round",{key:earlierKey,audience:earlierAudience});
  } else if (earlierResult.error) hint(box,earlierResult.error);
  else if (!earlierResult.text) hint(box,"no saved report for this audience in the earlier draft.");
  else node(box,"div",earlierResult.text,"result");
}
function earlierRoundReport(payload) {
  if (page!=="earlier rounds" || payload.key!==earlierKey || payload.audience!==earlierAudience) return;
  earlierResult=payload;
  draw();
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
  if (busy||reportImportBusy) return notify("finish the current request first.");
  const current={designs:draft.designs,custom:draft.custom,notes:draft.notes,hidden:draft.hidden,
    guidedAnswers:draft.guidedAnswers,lastQuestion:draft.lastQuestion||""};
  const next=restore ? draft.previousPlan : {designs:{},custom:{},notes:{},hidden:{}};
  if (!next) return;
  for (const target of Object.keys(audiences)) {
    const item=draft.reports[target];
    if (item.text && item.basedOn===undefined) item.basedOn=snapshot(target);
  }
  draft.previousPlan=current;
  for (const key of Object.keys(current)) draft[key]=next[key] ?? (key==="lastQuestion"?"":{});
  Sessions.reset();
  pendingPagePin=null;
  questionSearches.clear();resetNavigation();
  moduleID="core";
  save(true);draw();
}
function validPagePin(pin) {
  return pin && typeof pin==="object" && !Array.isArray(pin) && Object.keys(pin).length===3 &&
    typeof pin.sha256==="string" && /^[0-9a-f]{64}$/.test(pin.sha256) &&
    Number.isInteger(pin.page) && pin.page>=1 && pin.page<=100000 &&
    typeof pin.label==="string" && pin.label.length>0 && pin.label.length<=255 && !pin.label.includes("/");
}
function questionEvidence(row,q,addPin) {
  const box=node(row,"div","","question-evidence");
  const controls=q.ask ? node(box,"details") : box;
  if(q.ask)node(controls,"summary","refine search or check an answer");
  const label=node(controls,"label","question, tentative answer, or claim");
  const query=node(label,"input");
  query.placeholder=q.ask || "e.g. was allocation concealed, or only random?";
  const actions=line(box);
  function search(linked=false){
    const queryText=query.value.trim() || q.ask || "";
    if(!queryText)return notify("enter a question, tentative answer, or claim to check.");
    if(questionSearches.has(box.evidenceRequest))return notify("this search is still running.");
    if(questionSearches.size>=3)return notify("wait for a search to finish before starting another.");
    const request=String(++nextEvidenceRequest);
    box.evidenceRequest=request;
    output.replaceChildren();
    hint(output,linked?"searching linked pdfs on this mac…":"searching the current pdf on this mac…");
    output.addPin=addPin;
    questionSearches.set(request,output);
    send("question-evidence",{request,linked,question:queryText.slice(0,1500),
      hint:query.value.trim()?"":(q.where||"").slice(0,1500),
      phrase:query.value.trim()?"":(q.find||"").slice(0,300)});
  }
  button(actions,"search linked pdfs",()=>search(true),"chip").title="local text search · no ai";
  button(actions,"current pdf only",()=>search(),"link");
  query.onkeydown=e=>{if(e.key==="Enter"&&!e.isComposing){e.preventDefault();search(true);}};
  const output=node(box,"div");
  output.setAttribute("aria-live","polite");
}
function pageRanges(values){
  const valid=Array.isArray(values)?Array.from(new Set(values.filter(x=>Number.isSafeInteger(x)&&x>0))).sort((a,b)=>a-b):[];
  const output=[];
  for(let i=0;i<valid.length;i++){
    const start=valid[i];let end=start;
    while(i+1<valid.length&&valid[i+1]===end+1){end=valid[++i];}
    output.push(start===end?String(start):start+"–"+end);
  }
  return output.join(", ");
}
function coverageLedger(parent,packet,skipped=0,mode="assisted"){
  const sources=Array.isArray(packet?.coverage)?packet.coverage:[];
  const excluded=Array.isArray(packet?.exclusions)?packet.exclusions:[];
  if(!sources.length&&!excluded.length&&!skipped)return;
  const ledger=node(parent,"details");
  node(ledger,"summary","search coverage");
  hint(ledger,"Text layer only. Image-only tables, screenshots and scanned content were not read. A missing match does not mean the paper omitted it.");
  for(const s of sources){
    if(!s||typeof s.label!=="string")continue;
    const block=node(ledger,"section");
    node(block,"h3",s.label+(s.sha256?" · "+s.sha256.slice(0,8):""));
    if(!Number.isSafeInteger(s.totalPages)){
      hint(block,s.readable+" searchable pages in an earlier run; exact coverage was not recorded.");
      continue;
    }
    const tried=Number(s.pages)||0,total=s.totalPages;
    if(!tried){hint(block,s.status||"not searchable");continue;}
    node(block,"p","Checked PDF pages 1"+(tried>1?"–"+tried:"")+" of "+total+" · "+s.readable+" pages with extractable text.");
    const noText=pageRanges(s.emptyPages),partial=pageRanges(s.trimmedPages),matches=pageRanges(s.matchedPages),used=pageRanges(s.selectedPages);
    if(noText)hint(block,"No extractable text: pages "+noText+".");
    if(partial)hint(block,"Partially checked (page text limit): pages "+partial+".");
    if(tried<total)hint(block,"Not checked (page limit): pages "+(tried+1)+(tried+1===total?"":"–"+total)+".");
    hint(block,matches?"Text matched on pages "+matches+".":"No matching text found in the pages checked.");
    if(mode==="assisted")hint(block,used?"Passages selected for the model: pages "+used+".":"No passages selected for the model.");
    const firstGap=s.emptyPages?.[0]||s.trimmedPages?.[0]||(tried<total?tried+1:0);
    const pin={sha256:s.sha256,label:s.label,page:firstGap};
    if(validPagePin(pin))button(block,"open first page needing a manual check",()=>send("open-pin",{pin}),"link");
  }
  if(excluded.length){
    node(ledger,"h3","files not searched");
    const list=node(ledger,"ul");
    for(const entry of excluded)if(typeof entry?.label==="string"&&typeof entry.reason==="string")node(list,"li",entry.label+": "+entry.reason+".");
  } else if(skipped)hint(ledger,skipped+" files were out of scope or unavailable in this run.");
}
function questionEvidenceFound(result) {
  const place=questionSearches.get(result.request);
  questionSearches.delete(result.request);
  if(!place?.isConnected)return;
  place.replaceChildren();
  if(result.error){hint(place,result.error);return;}
  const linked=result.scope==="linked";
  if(linked)coverageLedger(place,result,0,"text");
  else if(result.documentPin)coverageLedger(place,{coverage:[{...result,label:result.documentPin.label,sha256:result.documentPin.sha256}]},0,"text");
  if(!result.readable){hint(place,"no searchable text. check unreadable or excluded pages manually.");return;}
  const leads=Array.isArray(result.leads)?result.leads.filter(x=>validPagePin(x.pin)&&typeof x.text==="string"):[];
  if(!leads.length){hint(place,"no strong match in the text checked. this is not evidence that the paper omitted it.");return;}
  const covered=linked?result.coverage||[]:[result];
  const gaps=covered.some(s=>!s.readable||s.emptyPages?.length||s.trimmedPages?.length||s.capped)||result.exclusions?.length;
  hint(place,leads.length+" candidate passages · "+result.readable+" searchable pages"+
    (linked?" across "+covered.length+" pdfs":"")+". check the surrounding text."+
    (gaps?" some files or pages need manual review. see search coverage.":""));
  // The first result for each source comes before further hits, so a long paper
  // cannot bury a contradicting supplement. Do not retain excerpts in the draft.
  const seen=new Set(),top=node(place,"div","","lead-grid");
  const more=node(place,"details");
  const summary=node(more,"summary");
  for(const lead of leads){
    const first=!seen.has(lead.pin.sha256);
    seen.add(lead.pin.sha256);
    const block=node(first?top:more,"div","","source-card");
    if(linked)node(block,"small",(lead.role||"pdf")+(lead.displayed?" · open at search time":""));
    openSource(block,lead.pin);
    node(block,"p",lead.text);
    if(place.addPin)button(block,"pin to assessment",()=>place.addPin(lead.pin),"link");
  }
  more.hidden=leads.length===seen.size;
  summary.textContent="more matching passages · "+(leads.length-seen.size);
  button(place,"close results",()=>place.replaceChildren(),"link");
}
function review() {
  const box = card();
  const head = line(box,"between");
  node(head,"h2","review plan");
  const progress = node(head,"small");
  Sessions.conflicts(box);
  const expanded=Sessions.plan(box);
  const update=planNavigation(expanded,progress);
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
      details.open=false;
      Sessions.reset();draw();
    });
  }
  if(draft.privacy!=="strict")field(box,"translation target",draft,"language",0,"choose a language");
  const modules = line(expanded,"flow");
  const body = node(main,"div");
  function renderQuestions() {
    const current = window.methods.find(design=>design.id===moduleID) || window.methods[0];
    questionRows.clear();
    modules.replaceChildren();
    body.replaceChildren();
    const active = window.methods.filter(activeDesign);
    for (const m of active) {
      button(modules,m.label,()=>{moduleID=m.id;Sessions.reset();draw()},moduleID===m.id?"primary":"");
    }
    const m = current;
    const all = questionsFor(m);
    const questions = all.filter(q=>!draft.hidden[m.id+"|"+q.ask]);
    update();
    const refs = node(body,"details","","guidance");
    node(refs,"summary","method guidance · "+m.label);
    const links = line(refs);
    for (const source of m.sources) openLink(links,source.label,source.url);
    hint(refs,"use these prompts to guide your judgment. search linked pdfs without ai or check the evidence tab for page references.");
    if (questions.length!==all.length) {
      const removed=node(body,"details");
      node(removed,"summary","removed questions · "+(all.length-questions.length));
      for (const q of all.filter(q=>draft.hidden[m.id+"|"+q.ask])) {
        node(removed,"p",q.ask);
        button(removed,"restore question",()=>{delete draft.hidden[m.id+"|"+q.ask];save();renderQuestions()});
      }
    }
    for (const q of Sessions.visible(questions,m)) {
      const row = node(body,"section");
      const key = m.id+"|"+q.ask;
      const note = draft.notes[key] || {route:"private"};
      row.className="review-row";questionRows.set(key,row);
      const top=line(row,"between");
      node(top,"small",m.label+" · "+(questions.indexOf(q)+1)+" / "+questions.length);
      const mark=button(top,"",()=>{
        note.flagged=!note.flagged;changed();save();showFlag();
      },"link");
      function showFlag(){
        mark.textContent=note.flagged?"flagged · clear":"flag for later";
        mark.setAttribute("aria-pressed",String(!!note.flagged));
        row.classList.toggle("flagged",!!note.flagged);
      }
      showFlag();
      node(row,"h3",q.ask,"note");
      if(evidenceQueueReturn?.key===key){
        const {target}=evidenceQueueReturn;
        button(top,"back to report evidence checks",()=>{
          audience=target;
          openPage("report");
          const queue=main.querySelector(".report-evidence-queue");
          const summary=queue?.querySelector("summary");
          if(queue&&summary){
            queue.open=true;
            summary.focus({preventScroll:true});
            const offset=document.querySelector("header").getBoundingClientRect().height+12;
            window.scrollTo(0,Math.max(0,window.scrollY+summary.getBoundingClientRect().top-offset));
          }
        },"link");
      }
      if(q.aiSuggested)node(row,"small","ai-suggested question · check that it fits this study");
      if (q.where) hint(row,q.where);
      const changed = () => {
        draft.notes[key]=note; draft.lastQuestion=key;
        sources.refresh();update();
      };
      questionEvidence(row,q,pin=>sources.add(pin));
      field(row,"evidence location",note,"location",0,"page, table, supplement or registry entry",changed);
      field(row,"your assessment",note,"text",3,"what did you find? what matters, and why?",changed);
      const route = select(line(row,"flow"),routes,note.route,"use assessment as",v=>{note.route=v;changed();save();if (note.original!==undefined) renderQuestions()});
      Sessions.status(route.parentNode,note,route,changed);
      const sources=reviewSources(row,key,note,changed);
      Clips.links(row,note,key);
      route.title = "choose where this assessment belongs";
      const actions=line(row,"flow");
      if (assistanceLevel==="writing" && draft.privacy==="cloud")
      for (const [mode,label] of [["translate-only","generate translation"],["translate","generate polished translation"]]) {
        button(actions,label,()=>ask(mode,note.text||"",key)).disabled=busy;
      }
      if (note.original!==undefined) {
        const original=node(row,"details");
        node(original,"summary","pre-edit assessment");
        node(original,"div",note.original,"result");
        if (note.originalRoute===note.route) button(original,"restore assessment",()=>{
          if (note.originalRoute!==note.route) return notify("the audience changed. check the original privately.");
          note.text=note.original;note.operations=note.originalOperations||[];
          delete note.original;delete note.originalOperations;delete note.originalRoute;save();renderQuestions();
        });
        else hint(original,"read only · the audience has changed.");
      }
      button(actions,"remove question",()=>{
        draft.hidden[key]=true;
        save();if(Sessions.focused())Sessions.afterRemoval(key);else renderQuestions();notify("question removed. recover it with its notes under removed questions.");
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
      save();if(Sessions.focused())Sessions.focus(m.id+"|"+ask);else renderQuestions();
    });
  }
  renderQuestions();
  if(focusKey){
    const key=focusKey;focusKey="";
    requestAnimationFrame(()=>scrollQuestion(key));
  }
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
  const freeQuery=card("check a question or claim");
  hint(freeQuery,"search the manuscript and linked pdfs together. local text search works without ai. expand search coverage for limitations.");
  questionEvidence(freeQuery,{ask:"",where:"",find:""});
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
      if (!note?.text?.trim() || note.status==="na" || draft.hidden[key] || seen.has(key)) continue;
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
  synthesize:"drafting from reviewer assessments in the selected language",guide:"methodological guidance","workspace-review":"local evidence retrieval and initial review drafting, checked by the reviewer",
  "import-placement":"local AI-assisted placement of existing report text, approved by the reviewer"};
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
  if (audienceOverlap(text,target) || notes.some(n=>(n.route==="private" || (n.route==="editor")!==(target==="editor")) &&
      n.text?.trim() && text.includes(n.text.trim()))) flags.push("possible private or other-audience wording");
  if (draft.reports[target] && draft.reports[target].basedOn===undefined) flags.push("report without a verified outline");
  return flags;
}
function stale(item) {
  return !!item.text && item.basedOn!==undefined && item.basedOn!==snapshot();
}
// Bind approval to one action and the exact text. Never store a waiver.
function checkReport(action, text, proceed, target=audience, single=false, fileGate=false, output=null) {
  const item=draft.reports[target], outline=snapshot(target);
  if (!single && stale(item)) return notify("review the changed notes before continuing.");
  const files=!single?reportPinState(target):null;
  if(fileGate&&files?.pending)return notify("wait for the pinned file check to finish, then try again.");
  let checkRevision=files?.revision;
  const flags=identityWarnings(text,target);
  const overlap=flags.includes("possible private or other-audience wording");
  const dialog=node(document.body,"dialog");
  dialog.style.cssText="max-width:min(620px,85vw);background:var(--paper);color:var(--ink);border:1px solid var(--line);border-radius:14px;padding:20px";
  const heading=node(dialog,"h2","check anonymity · "+(audiences[target]||"private assessment"));
  heading.id="report-review-heading";
  dialog.setAttribute("aria-labelledby",heading.id);
  node(dialog,"strong",action);
  let fileLine, fileButton, formatPicker=null;
  if(output){
    node(dialog,"p",target==="editor"?"Confidential: for the editor only.":"Only this audience will be included.",
      target==="editor"?"warning":"hint");
    const options=line(dialog);
    node(options,"strong","Output format");
    const description=hint(dialog,reportFormatHelp[output.format]);
    formatPicker=select(options,reportFormats,output.format,"export format",value=>{
      if(!Object.hasOwn(reportFormats,value))return;
      output.format=value;
      description.textContent=reportFormatHelp[value];
    });
    hint(dialog,"Nothing is copied or saved until you confirm below. Exporting does not submit a review.");
  }
  if(!single){
    node(dialog,"p",preflightSummary(target),"hint");
    if(files){
      const section=node(dialog,"div","","verification");
      fileButton=button(section,"check pinned files",()=>requestPinVerification(files,target),"link");
      fileLine=node(section,"div");
      fileLine.setAttribute("role","status");
    }
  }
  if (flags.length) node(dialog,"p","check these possible matches · "+flags.join(", "));
  hint(dialog,"check names, signatures, affiliations, self-citations, links, evidence locations and confidential comments. this check can miss identifying details in any language. return to edit, or continue if the text is appropriate for this destination.");
  node(dialog,"div",text,"result");
  const controls=line(dialog,"flow");
  let closed=false, refresh=()=>{}, fileAcknowledgment=null, paintFiles=null;
  const close=()=>{
    closed=true;
    if(files?.previewPaint===paintFiles)files.previewPaint=null;
    dialog.close();dialog.remove();
  };
  dialog.oncancel=e=>{e.preventDefault();close()};
  button(controls,"return to edit",close,"primary");
  if(proceed){
    const acknowledgments=[];
    const acknowledge=text=>{
      const warning=node(controls,"label","","attention");
      const check=node(warning,"input");check.type="checkbox";
      warning.append(" "+text);
      acknowledgments.push(check);
    };
    if(overlap)acknowledge("i checked the possible private wording and intend to use it for this destination.");
    const fileSlot=fileGate&&files?node(controls,"div"):null;
    const proceedButton=button(controls,"checked · continue",()=>{
      if(closed||files?.pending||acknowledgments.some(check=>!check.checked)||
           (fileAcknowledgment&&!fileAcknowledgment.checked))return;
      close();
      if(snapshot(target)!==outline||(!single&&(audience!==target||draft.reports[target]!==item||stale(item))))
        return notify("the report or its audience changed. check again.");
      if(fileGate&&(reportPinState(target)!==files||files?.revision!==checkRevision))
        return notify("the pinned file check changed. preview the report again.");
      proceed(formatPicker?.value);
    });
    refresh=()=>{proceedButton.disabled=!!files?.pending||acknowledgments.some(check=>!check.checked)||
      !!(fileAcknowledgment&&!fileAcknowledgment.checked)};
    if(formatPicker){
      proceedButton.classList.add("report-output-confirm","primary");
      const labelAction=()=>{
        proceedButton.textContent=formatPicker.value==="copy"?"checked · copy text":"checked · choose save location…";
      };
      formatPicker.addEventListener("change",labelAction);
      labelAction();
    }
    acknowledgments.forEach(check=>{check.onchange=refresh});
    if(fileSlot)paintFiles=()=>{
      fileSlot.replaceChildren();
      fileAcknowledgment=null;
      if(files.result?.missing.length){
        const label=node(fileSlot,"label","","attention");
        fileAcknowledgment=node(label,"input");fileAcknowledgment.type="checkbox";
        fileAcknowledgment.onchange=refresh;
        label.append(" i checked the report knowing some pinned pages were unavailable at the last check.");
      }
    };
  }
  if(fileLine){
    const paintAcknowledgment=paintFiles;
    paintFiles=()=>{
      if(closed)return;
      if(checkRevision!==files.revision||!fileLine.childNodes.length)paintAcknowledgment?.();
      checkRevision=files.revision;
      fileButton.disabled=!!files.pending;
      fileLine.replaceChildren();
      if(files.pending)hint(fileLine,"checking exact pdf versions…");
      if(files.error)node(fileLine,"p","the latest check could not finish. check again if you need current availability.","warning");
      if(files.result){
        const missing=files.result.missing.length;
        node(fileLine,"p",pinAvailabilityLabel(files),missing?"warning":"hint");
      }else if(!files.error&&!files.pending)hint(fileLine,"not checked this session.");
      hint(fileLine,"this checks whether the exact pdf pages can be opened, not whether they support a claim.");
      refresh();
    };
    files.previewPaint=paintFiles;
    paintFiles();
  }
  refresh();
  dialog.showModal();
}
function evidenceCheckKey(note){
  if(!note || typeof note.text!=="string")return "";
  const p=note.pagePin;
  // A draft save may reorder JSON object keys, but exact PDF identity is unchanged.
  const source=validPagePin(p)?[p.sha256,p.page,p.label]:null;
  const values=[note.route,note.text,note.location||"",source];
  if(note.clipIDs?.length)values.push(Clips.proof(note));
  const pins=sourcePins(note);
  if(pins.length>1||pins.some(p=>p.relation!=="reference")||note.comparison)
    values.push(pins.map(s=>[s.pin.sha256,s.pin.page,s.pin.label,s.relation]),note.comparison||"");
  return JSON.stringify(values);
}
function evidenceWasChecked(note){
  const current=evidenceCheckKey(note), saved=note?.evidenceChecked;
  if(!current||typeof saved!=="string")return false;
  if(current===saved)return true;
  try {
    const prior=JSON.parse(saved);
    // Keep older marks only when every underlying field still matches.
    if(!Array.isArray(prior)||prior.length!==4||!validPagePin(prior[3]))return false;
    return current===evidenceCheckKey({route:prior[0],text:prior[1],location:prior[2],pagePin:prior[3]});
  } catch {return false;}
}
function evidenceReadiness(parent,target){
  const checks=entries(target);
  if(!checks.length){hint(parent,"There are no routed notes to check. Review any text written directly in the report against its sources.");return;}
  pinVerification(parent,target);
  let view=evidenceQueueViews.get(target);
  if(!view){view={open:false,all:false};evidenceQueueViews.set(target,view);}
  const details=node(parent,"details","","report-evidence-queue");
  details.open=view.open;
  details.ontoggle=()=>{if(details.isConnected)view.open=details.open};
  const heading=node(details,"summary");
  hint(details,"Check each assessment against its source. These marks don’t cover anything you wrote directly in the report.");
  const controls=line(details,"between");
  const toggle=button(controls,"",()=>{view.all=!view.all;paint();},"link");
  const progress=node(controls,"small");
  progress.setAttribute("role","status");
  const list=node(details,"div");
  function paint(focusKey=null){
    const state=reportChecks(target);
    heading.textContent="evidence checks · "+state.unverified+" of "+checks.length+" to review"+
      (state.conflicts?" · "+state.conflicts+" with conflicting sources":"");
    heading.className=state.conflicts?"warning":"";
    toggle.textContent=view.all?"show only items to check":"show all assessments";
    progress.textContent=(checks.length-state.unverified)+" checked by you";
    list.replaceChildren();
    // In the work list, start with conflicting evidence, then flagged items.
    // On the full list keep the stable outline order for review and undo.
    const rank=e=>{const n=draft.notes[e.key];return hasConflict(n)?0:n.flagged?1:2};
    const shown=view.all?checks:checks.filter(e=>needsCheck(draft.notes[e.key])).sort((a,b)=>rank(a)-rank(b));
    let toFocus=null;
    for(const entry of shown){
      const value=draft.notes[entry.key];if(!value)continue;
      const block=node(list,"div","","checklist");
      const label=node(block,"label"), ck=node(label,"input");
      ck.type="checkbox";
      const proof=evidenceCheckKey(value);
      ck.checked=evidenceWasChecked(value);
      label.append(" "+entry.question);
      if(entry.key===focusKey)toFocus=ck;
      if(hasConflict(value))node(block,"small","conflicting sources","warning");
      if(value.flagged)node(block,"small",hasConflict(value)?" · flagged":"flagged","warning");
      node(block,"p",entry.text);
      if(entry.location)node(block,"small",entry.location);
      Clips.links(block,value);
      ck.onchange=()=>{
        // Only direct reviewer action updates this mark. Changing the note
        // or its pinned sources later makes it reappear in the queue.
        if(ck.checked&&evidenceCheckKey(value)===proof)value.evidenceChecked=proof;
        else delete value.evidenceChecked;
        view.open=details.open;
        save();paint(entry.key);
      };
      const pins=sourcePins(value);
      if(!pins.length&&!entry.location)node(block,"small","no evidence location recorded");
      for(const src of pins){
        const tools=line(block);
        openSource(tools,src.pin);
        node(tools,"small",relations[src.relation],src.relation==="conflict"?"warning":"hint");
      }
      button(block,"edit assessment",()=>{
        view.open=true;
        evidenceQueueReturn={key:entry.key,target};
        jumpQuestion(entry.key);
      },"link");
    }
    if(!shown.length)hint(list,"no routed assessments waiting for a check. use show all to review or undo a mark.");
    if(focusKey)(toFocus||list.querySelector("input[type=checkbox]")||toggle).focus({preventScroll:true});
  }
  paint();
}
const reportWordSegmenter=typeof Intl.Segmenter==="function"?new Intl.Segmenter(undefined,{granularity:"word"}):null;
function report() {
  const head = card();
  Sessions.conflicts(head);
  select(head,audiences,audience,"report audience",v=>{
    audience=v; draw();
    main.querySelector("select[aria-label='report audience']")?.focus({preventScroll:true});
  }).className="wide";
  hint(head,"only visible assessments assigned to this audience enter the outline. removed questions and deselected designs are excluded.");
  const item = draft.reports[audience];
  const outline = compose(), stamp=snapshot();
  const outdated = stale(item) && !!item.text;
  if (outdated) {
    reportChanges(head,item,audience);
    ReportEdits.changed(head,item,audience);
    node(head,"strong","notes have changed since assembly. check the report for text you moved or removed.");
    hint(head,"assemble again, or revise the report below and confirm your revision. export and ai editing are blocked while the report is outdated.");
  }
  const summary = node(head,"details");
  node(summary,"summary","review the outline");
  node(summary,"div",outline||"assign assessments to this audience in review.","result");
  evidenceReadiness(head,audience);
  const box = card("your report");
  const newReport=!item.text;
  const text = field(box,audiences[audience],item,"text",11,"write here or assemble your selected assessments",()=>{
    if (newReport) item.basedOn=stamp;
  });
  const actions = line(box);
  const importButton=button(actions,reportImport?"review imported paragraphs":"import a report",()=>{
    if(reportImportInline){
      focusReportImport();
      return;
    }
    reportImportInline=true;
    draw();
    focusReportImport();
  },"link");
  importButton.id="report-import-toggle";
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
    if(Sessions.pending())return notify("review the saved interview answers before assembling.");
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
  if(reportImportInline)reportImportCard(true);
  const ai = card("drafting and language");
  ai.hidden=assistanceLevel!=="writing"||draft.privacy!=="cloud";
  button(ai,"generate report from assessments",()=>ask("synthesize",text.value)).disabled=busy;
  hint(ai,"draft connected paragraphs in the target language using only the selected questions, evidence locations and your assessments. verify every claim before replacing your report.");
  node(ai,"small",provider==="off" ? "ai is off · choose a provider in settings" : "using "+provider);
  if (provider.startsWith("chatgpt plan")) openLink(line(ai),"manage usage","https://chatgpt.com/settings/usage");
  field(ai,"translation target",draft,"language",0,"choose a language");
  const edit = line(ai);
  button(edit,"generate language edits",()=>ask("polish",text.value)).disabled=busy;
  button(edit,"generate translation",()=>ask("translate-only",text.value)).disabled=busy;
  button(edit,"generate polished translation",()=>ask("translate",text.value)).disabled=busy;
  hint(ai,"editing sends this report after confirmation. review every suggested change against your original.");
  if (item.original !== undefined && !audienceOverlap(item.original,audience)) {
    const original = node(box,"details");
    node(original,"summary","view pre-edit report");
    node(original,"div",item.original,"result");
    // Older backups have no snapshot binding. Keep them readable, never silently restore.
    if (item.originalBasedOn===stamp && item.basedOn===stamp) {
      button(original,"restore pre-edit report",()=>{
        if (stale(item) || item.originalBasedOn!==snapshot()) return notify("the original no longer matches these notes.");
        item.text=item.original;item.operations=item.originalOperations||operations(item);save();draw();
      });
    } else hint(original,"read only · this version may include text now assigned elsewhere.");
  }
  const out = card("preview and export");
  neutralizeDisclosure(item);
  const automatic=disclosureText(item);
  item.append ??= true;
  const disclosure=field(out,"additional disclosure for this audience",item,"disclosure",3,"add journal-specific details as needed");
  check(out,"include additional disclosure",item,"append",preview);
  const finalText = ()=>[text.value.trim(),automatic,item.append ? disclosure.value.trim() : ""].filter(Boolean).join("\n\n");
  const counter=node(out,"small");
  let queued=false;
  function paintCount(){
    queued=false;
    if(!counter.isConnected)return;
    const value=finalText();
    let words=0,characters=0;
    for(const ignored of value)characters++;
    if(reportWordSegmenter && value.length<=24000){
      for(const token of reportWordSegmenter.segment(value))if(token.isWordLike)words++;
    } else {
      for(const ignored of value.matchAll(/[\p{L}\p{N}]+(?:['’][\p{L}\p{N}]+)*/gu))words++;
    }
    counter.textContent=(value.length>24000?"about ":"")+words+" words · "+characters+" characters including disclosure";
  }
  function preview(){
    if(!queued){queued=true;setTimeout(paintCount,80);}
  }
  paintCount();
  text.addEventListener("input",preview);
  disclosure.addEventListener("input",preview);
  const target=audience;
  const buttons=line(out,"flow");
  button(buttons,"preview exact "+audiences[target],()=>{
    if(!item.text?.trim())return notify("write a report before previewing.");
    return checkReport("preview only · nothing copied or exported",finalText(),null,target);
  },"link");
  let output=reportOutputViews.get(target);
  if(!output){
    output={format:"copy",status:"",paint:null};
    reportOutputViews.set(target,output);
  }
  const exportButton=button(buttons,"export report…",()=>{
    if(reportOutputBusy)return notify("finish or cancel the current export first.");
    if(Sessions.pending())return notify("review the saved interview answers before exporting.");
    if(stale(item))return notify("check the changed notes at the top of report before export.");
    if(!text.value.trim())return notify("write a report before exporting.");
    const exact=finalText();
    checkReport("export this exact text",exact,format=>{
      if(reportOutputBusy||Sessions.pending())return notify("the review or export state changed. check again.");
      if(exact!==finalText()||!Object.hasOwn(reportFormats,format))return notify("the final copy changed. check again.");
      const request=String(++reportOutputSerial);
      reportOutputBusy={request,target,format,view:output};
      output.status="";
      output.paint?.();
      send("export",{format,audience:target,text:exact,request});
    },target,false,true,output);
  },"primary");
  const status=node(out,"small");
  status.setAttribute("role","status");
  output.paint=()=>{
    if(!status.isConnected)return;
    exportButton.disabled=!!reportOutputBusy;
    status.textContent=reportOutputBusy?.target===target?"waiting for export to finish…":output.status;
  };
  output.paint();
  recordSubmittedCopy(out,target,finalText);
}

function policyReady(mode) {
  if (provider === "off" || draft.privacy !== "cloud") return false;
  const date = draft.checked;
  if (typeof date !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(date)) return false;
  const day = new Date(date+"T00:00:00Z");
  const now = new Date();
  const today = Date.UTC(now.getFullYear(),now.getMonth(),now.getDate());
  return day.getTime() <= today && day.toISOString().slice(0,10) === date &&
    typeof draft.policySource === "string" && !!draft.policySource.trim() &&
    writingActions.has(mode) && draft.permissions?.[mode] === true;
}
function assistanceChanged(data) {
  if(Object.hasOwn(assistantLevels,data.level))assistanceLevel=data.level;
  if(["assistance","review","report"].includes(page))draw();
  if(data.error)notify(data.error);
}
function showAssistedEvidence(parent,result,packet,skipped,quick=false,showCoverage=true) {
  const anchors=new Map((Array.isArray(packet.anchors)?packet.anchors:[])
    .filter(x=>x && typeof x.id==="string" && validPagePin(x.pin) && typeof x.text==="string").map(x=>[x.id,x]));
  if(showCoverage)coverageLedger(parent,packet,skipped);
  if(anchors.size)hint(parent,"Read the linked passages in context. The model saw excerpts, not every line of the documents.");
  const findings=Array.isArray(result.findings)?result.findings:[];
  let displayed=0;
  function showAnchor(box,id) {
    const s=anchors.get(id);
    if(!s)return;
    const row=line(box,"evidence-lead");
    button(row,s.role+" · PDF p. "+s.pin.page,()=>send("open-pin",{pin:s.pin}),"chip").title=s.label;
    node(row,"p",s.text);
  }
  for(const f of findings) {
    if(!f || (quick && f.route==="editor") || !Array.isArray(f.sources) || !f.sources.length || !f.sources.every(id=>anchors.has(id)))continue;
    const block=node(parent,"details");block.open=displayed<3;
    node(block,"summary",(quick?"":(routes[f.route]||"suggestion")+" · ")+f.title);
    node(block,"p",f.observation);
    if(f.request)hint(block,f.request);
    for(const id of f.sources)showAnchor(block,id);
    displayed++;
  }
  if(anchors.size){
    const all=node(parent,"details");all.open=!displayed;
    node(all,"summary",displayed?"all candidate passages":"candidate passages only");
    for(const id of anchors.keys())showAnchor(all,id);
  }
  if(result.uncertainty)hint(parent,"uncertainty: "+result.uncertainty);
}
function guidedQuestions(){
  return window.methods.filter(activeDesign).flatMap(m=>questionsFor(m)
    .filter(q=>!draft.hidden[m.id+"|"+q.ask]).map(q=>({...q,key:m.id+"|"+q.ask})));
}
function guidedCard(){
  const box=card("guided interview");
  hint(box,"work through the same assessments as your review plan, one question at a time. new answers start private.");
  button(box,"focus on one question",()=>Sessions.focus(),"primary").disabled=!guidedQuestions().length;
  button(box,"review my answers",()=>showApproval("guided"));
}
function reviewDraftRows(kind,selectedModel){
  if(kind==="guided")return guidedQuestions().flatMap(q=>{
    const a=draft.notes[q.key];
    return a?.text?.trim() && a.status!=="na" ? [{key:q.key,title:q.ask,route:a.route,location:a.location||"",text:a.text}] : [];
  });
  const model=selectedModel||draft.fullReviewDraft;
  const anchors=new Map((model?.packet?.anchors||[]).filter(a=>validPagePin(a.pin)).map(a=>[a.id,a]));
  return (model?.result?.findings||[]).filter(f=>f && Object.hasOwn(routes,f.route)&&f.sources?.length&&f.sources.every(id=>anchors.has(id)))
    .map(f=>{
      const refs=f.sources.map(id=>anchors.get(id));
      return {title:f.title,route:f.route,text:[f.observation,f.request].filter(Boolean).join(" "),
        location:refs.map(a=>a.role+" PDF p. "+a.pin.page).join("; "),pin:refs[0]?.pin,pins:refs.map(a=>a.pin)};
    });
}
function showApproval(kind,selectedModel) {
  if(Sessions.pending()){openPage("review");return notify("review the saved interview answers before preparing reports.");}
  const rows=reviewDraftRows(kind,selectedModel);
  if(!rows.length)return notify("nothing has been answered or verified enough to prepare reports.");
  const dialog=node(document.body,"dialog");
  node(dialog,"h2","check and agree before using these drafts");
  hint(dialog,"read the evidence and decide yourself. this adds local notes and fills empty report boxes from notes assigned to that audience. existing report text stays in place. nothing is submitted.");
  for(const route of Object.keys(routes)){
    const slot=rows.filter(x=>x.route===route);
    if(!slot.length)continue;
    const details=node(dialog,"details");details.open=route!=="private";
    node(details,"summary",routes[route]+" · "+slot.length);
    for(const x of slot)node(details,"p",(x.location?x.location+": ":"")+x.text);
  }
  const decision=select(dialog,{"":"no verdict recorded",accept:"accept","minor revision":"minor revision",
        "major revision":"major revision",reject:"reject","insufficient evidence":"insufficient evidence"},
      "","your verdict",()=>{});
  const suggestion=(selectedModel||draft.fullReviewDraft)?.result?.verdict;
  if(kind!=="guided" && suggestion)hint(dialog,"ai suggested: "+suggestion+". choose your own judgment above.");
  const attestation=check(dialog,"I checked the evidence and agree to use these drafts.",{}, "agreed",value=>{apply.disabled=!value});
  // The confirmation checkbox is deliberately not saved into the draft.
  attestation.onchange=()=>{apply.disabled=!attestation.checked};
  const controls=line(dialog);
  button(controls,"cancel",()=>{dialog.close();dialog.remove()});
  const apply=button(controls,"use reviewed drafts",()=>{
    if(!attestation.checked)return;
    const knownTitles=new Set(questionsFor(window.methods[0]).map(q=>q.ask));
    if(kind==="guided" && (Sessions.pending()||JSON.stringify(rows)!==JSON.stringify(reviewDraftRows("guided"))))
      return notify("the assessments changed. return to review before continuing.");
    let added=0,duplicates=0;
    const kept=[],filled=[];
    for(const x of kind==="guided"?[]:rows){
      let title=x.title, key=x.key || "core|"+title, n=1;
      while(draft.hidden[key]||draft.notes[key]&&
            (draft.notes[key].text!==x.text || draft.notes[key].route!==x.route || draft.notes[key].status==="na")){
        title=x.title+" ("+(++n)+")";
        key="core|"+title;
      }
      if(draft.notes[key]?.text?.trim()){duplicates++;continue;}
      added++;
      if(!knownTitles.has(title)){
        (draft.custom.core ||= []).push({ask:title,where:"assistant draft · verify the linked evidence",find:""});
        knownTitles.add(title);
      }
      draft.notes[key]={...draft.notes[key],route:x.route,location:x.location,text:x.text};
      if(kind!=="guided")draft.notes[key].operations=["workspace-review"];
      if(x.pin){
        const pins=Array.from(new Map(x.pins.map(p=>[pinID(p),p])).values());
        draft.notes[key].pagePin=pins[0];
        draft.notes[key].otherPins=pins.slice(1,12).map(pin=>({pin,relation:"reference"}));
      }
    }
    for(const target of ["author","editor"]){
      const out=draft.reports[target];
      if(out.text?.trim()){kept.push(audiences[target]);continue;}
      if(!(rows.some(x=>target==="editor" ? x.route==="editor" : ["major","minor","strength"].includes(x.route)) ||
           (target==="editor"&&decision.value)))continue;
      const lines=[compose(target)].filter(Boolean);
      if(target==="editor"&&decision.value)lines.unshift("Reviewer recommendation: "+decision.value+".");
      if(lines.length){
        filled.push(audiences[target]);out.text=lines.join("\n\n");
        out.basedOn=snapshot(target);
        out.operations=noteOperations(target);
      }
    }
    if(decision.value)draft.humanVerdict=decision.value;
    draft.use.push(new Date().toLocaleString()+" · human reviewed and agreed · "+kind);
    save(true);dialog.close();dialog.remove();openPage("report");
    notify([kind==="guided"?rows.length+" current assessments reviewed.":added+" assessments added · "+duplicates+" already present.",
      filled.length?"prepared "+filled.join(" and ")+".":"no new report prepared.",
      kept.length?"preserved existing "+kept.join(" and ")+". check changes before export.":"",
      "nothing submitted."].filter(Boolean).join(" "));
  },"primary");
  apply.disabled=true;
  dialog.oncancel=()=>{dialog.remove()};
  dialog.showModal();
}
function validReviewPanel(model){
  return Array.isArray(model?.passes) && model.passes.length===3 &&
    model.passes.every(x=>x && typeof x.label==="string" && x.result && typeof x.error==="string") &&
    Array.isArray(model.packet?.anchors) && Array.isArray(model.packet?.coverage);
}
function cleanPanelResolutions(value){
  if(!value||typeof value!=="object"||Array.isArray(value))return {};
  return Object.fromEntries(Object.entries(value).filter(([id,row])=>id.length<=200 && row &&
    typeof row.choice==="string" && typeof row.note==="string" && row.note.length<=3000).slice(-40));
}
function comparablePanelFindings(model){
  const choices=new Map(),anchors=new Map(model.packet.anchors.filter(a=>validPagePin(a?.pin)).map(a=>[a.id,a]));
  model.passes.forEach((pass,i)=>{
    let n=0;
    for(const f of Array.isArray(pass.result?.findings)?pass.result.findings:[]){
      if(!f || !["major","minor","strength"].includes(f.route) ||
         typeof f.title!=="string"||typeof f.observation!=="string")continue;
      n++;
      const id="P"+(i+1)+"."+n;
      const refs=Array.isArray(f.sources)?f.sources.map(s=>anchors.get(s)).filter(Boolean):[];
      if(refs.length)choices.set(id,{id,pass:i,label:pass.label,title:f.title,text:f.observation,request:f.request,refs});
    }
  });
  return choices;
}
function panelCompareSlot(parent,model,findings){
  if(findings.length<2 || new Set(findings.map(x=>x.pass)).size<2)return;
  const ids=findings.map(f=>f.id).sort();
  const key=model.batchID+"|"+ids.join(",");
  const valid=Object.fromEntries([["","unresolved"],["neither","not supported by the checked evidence"],
    ["combine","combine or qualify these readings"],...findings.map(f=>[f.id,"use "+f.label+": "+f.title])]);
  const records=draft.panelResolutions ||= {};
  const decision=records[key] || {choice:"",note:""};
  const grid=node(parent,"div","","panel-compare");
  for(const f of findings){
    const block=node(grid,"section");
    node(block,"small",f.label);
    node(block,"h3",f.title);
    node(block,"p",f.text);
    if(f.request)hint(block,f.request);
    const links=line(block);
    for(const a of f.refs)button(links,a.role+" · PDF p. "+a.pin.page,()=>send("open-pin",{pin:a.pin}),"chip").title=a.label;
  }
  const controls=line(parent);
  select(controls,valid,Object.hasOwn(valid,decision.choice)?decision.choice:"","your reading of the evidence",v=>{
    decision.choice=v;records[key]=decision;save();
  });
  const note=field(parent,"your resolution · private",decision,"note",3,"what do the source pages actually support?",()=>{records[key]=decision;});
  note.maxLength=3000;
  hint(parent,"Saved with this comparison. It does not change a report or generate anything.");
}
function manualPanelComparison(parent,model,choices){
  const from=[...choices.values()];
  if(new Set(from.map(x=>x.pass)).size<2)return;
  const wrapper=node(parent,"details");
  node(wrapper,"summary","compare any two findings");
  hint(wrapper,"Use this even if the master missed a disagreement. Choose two checks from different reviewers.");
  const output=node(wrapper,"div");
  function paint(){
    output.replaceChildren();
    const available=Object.fromEntries([["","choose a finding"],...from.map(f=>[f.id,f.label+" · "+f.title])]);
    const toolbar=line(output);
    comparePair ||= ["",""];
    for(let i=0;i<2;i++)select(toolbar,available,comparePair[i],"finding "+(i+1),v=>{comparePair[i]=v;paint()});
    const selected=comparePair.map(id=>choices.get(id)).filter(Boolean);
    if(selected.length===2 && selected[0].pass===selected[1].pass){
      hint(output,"Choose findings from two different reviewers.");return;
    }
    if(selected.length===2)panelCompareSlot(output,model,selected);
  }
  paint();
}
function showReviewPanel(){
  const model=draft.reviewPanel;
  if(!validReviewPanel(model))return;
  const box=card("saved review passes");
  hint(box,"Previously saved passes from the same model, not independent reviews. No new request is sent.");
  if(model.warning)hint(box,model.warning);
  coverageLedger(box,model.packet,model.skipped);
  const choices=comparablePanelFindings(model);
  manualPanelComparison(box,model,choices);
  const rec=model.passes.map(pass=>pass.result?.verdict||"unavailable");
  node(box,"p",rec.map((v,i)=>model.passes[i].label+": "+v).join(" · "));
  const rated=[...new Set(rec.filter(x=>x!=="unavailable"&&x!=="insufficient evidence"))];
  if(rated.length>1)hint(box,"Recommendations differ. Read the underlying findings rather than treating a majority as a verdict.");
  if(model.master?.findings?.length){
    const summary=node(box,"details");summary.open=true;
    node(summary,"summary","master review draft · not approved");
    hint(summary,"Author findings were synthesised. Editor-only findings were kept separate and carried forward, not shared with the author synthesis.");
    hint(summary,"Read the linked evidence and each pass. The master draft does not choose a verdict.");
    if(Array.isArray(model.master.disagreements) && model.master.disagreements.length){
      node(summary,"h3","unresolved differences");
      for(const d of model.master.disagreements){
        if(!d || typeof d.explanation!=="string" || !Array.isArray(d.inputs))continue;
        const selected=[...new Set(d.inputs)].map(id=>choices.get(id)).filter(Boolean);
        if(new Set(selected.map(f=>f.pass)).size<2)continue;
        const dispute=node(summary,"details");dispute.open=true;
        node(dispute,"summary",d.explanation);
        panelCompareSlot(dispute,model,selected);
      }
    }
    showAssistedEvidence(summary,model.master,model.packet,model.skipped,false,false);
    button(summary,"check and use master draft",()=>showApproval("master",{result:model.master,packet:model.packet}),"primary");
  }
  for(const pass of model.passes){
    const details=node(box,"details");
    node(details,"summary",pass.label+" · "+(pass.result?.findings?.length||"no")+" linked findings");
    if(pass.error)hint(details,pass.error);
    showAssistedEvidence(details,pass.result,model.packet,model.skipped,false,false);
    if(pass.result?.findings?.length)
      button(details,"check and use this pass",()=>showApproval("full",{result:pass.result,packet:model.packet}),"link");
  }
}
function allowedImportRoutes(item){
  if(item.route==="editor" || !item.canAuthor)return {private:routes.private,editor:routes.editor};
  return routes;
}
function focusReportImport() {
  const title=byId("report-import-heading");
  if(!title)return;
  title.focus({preventScroll:true});
  const header=document.querySelector("header").getBoundingClientRect();
  const top=title.getBoundingClientRect().top+window.scrollY-header.height-12;
  window.scrollTo(0,Math.max(0,top));
}
function showReportImport(){
  return page==="assistance" || (page==="report" && reportImportInline);
}
function reportImportResult(data){
  if(!reportImportRequest || data.request!==reportImportRequest)return;
  reportImportRequest=null;
  reportImportBusy=false;
  if(data.cancelled || data.error){
    if(showReportImport()){
      draw();byId("choose-report-file")?.focus({preventScroll:true});
    }
    if(data.error)notify(data.error);
    return;
  }
  const items=Array.isArray(data.items)?data.items.filter(item=>item&&typeof item.id==="string"&&
    typeof item.title==="string"&&typeof item.text==="string"&&!!item.text.trim()&&Object.hasOwn(routes,item.route)):[];
  if(!items.length){if(showReportImport())draw();return notify("no readable paragraphs were returned.");}
  reportFill=false;
  reportImport={...data,items:items.map(item=>({...item,selected:true,
    destination:Object.hasOwn(allowedImportRoutes(item),item.route)?item.route:"private"}))};
  notify("report ready to check. no paragraphs have been added.");
  if(showReportImport()){draw();focusReportImport();}
}
function selectedImports(items){
  return items.filter(x=>x.selected&&typeof x.text==="string"&&x.text.trim()&&Object.hasOwn(allowedImportRoutes(x),x.destination));
}
function placeReportImports(batch){
  if(reportImport!==batch)return;
  const rows=selectedImports(batch.items);
  if(!rows.length)return notify("select at least one paragraph to add.");
  const choices=new Map(questionsFor(window.methods[0]).map(q=>[q.ask,q]));
  const known=new Set(Object.values(draft.notes).map(n=>n.route+"\n"+n.text?.trim()));
  let added=0;
  for(const x of rows){
    const key=x.destination+"\n"+x.text.trim();
    if(known.has(key))continue;
    const label=(x.title||"report text").slice(0,100);
    let name="imported report · "+label, i=1;
    while(choices.has(name)||Object.hasOwn(draft.notes,"core|"+name))name="imported report · "+label+" ("+(++i)+")";
    const q={ask:name,where:"original report text · open the assessment to edit",find:""};
    (draft.custom.core ||= []).push(q);choices.set(name,q);
    draft.notes["core|"+name]={route:x.destination,location:"",text:x.text,
      operations:[]};
    known.add(key);added++;
  }
  let filled=0;
  if(reportFill)for(const target of ["author","editor"]){
    const out=draft.reports[target];
    if(out.text?.trim())continue;
    if(!rows.some(x=>target==="editor"?x.destination==="editor":["major","minor","strength"].includes(x.destination)))continue;
    const text=compose(target);
    if(!text)continue;
    out.text=text;out.basedOn=snapshot(target);out.operations=noteOperations(target);filled++;
  }
  if(added||filled){
    draft.use.push(new Date().toLocaleString()+" · imported report paragraphs · placed by reviewer");
    save(true);
  }
  reportImport=null;reportImportTarget="mixed";reportFill=false;
  if(page==="report")reportImportInline=false;
  draw();
  if(page==="report")byId("report-import-toggle")?.focus({preventScroll:true});
  notify(added+" new paragraphs added · "+filled+" empty report boxes filled. Existing text was kept.");
}
function reportImportCard(inline=false){
  const box=card();
  box.classList.add("report-import-card");
  const title=node(box,"h2",reportImport?"review imported paragraphs":"import a report");
  title.id="report-import-heading";title.tabIndex=-1;
  if(!reportImport){
    hint(box,"Choose a Word file, searchable PDF, plain text, or Markdown. Referee sorts by headings without using AI and keeps the original wording.");
    const controls=line(box);
    select(controls,{mixed:"mixed or unsure",author:"author-facing report",editor:"confidential editor report"},
      reportImportTarget,"who is this report for?",v=>{reportImportTarget=v;}).disabled=reportImportBusy;
    const picker=button(controls,"choose report…",()=>{
      if(reportImportBusy)return;
      reportImportBusy=true;
      reportImportRequest=String(++reportImportSerial);
      draw();
      send("report-import",{audience:reportImportTarget,request:reportImportRequest});
    },"primary");
    picker.id="choose-report-file";picker.disabled=reportImportBusy;
    if(inline)button(controls,"hide import",()=>{
      reportImportInline=false;draw();byId("report-import-toggle")?.focus({preventScroll:true});
    },"link");
    if(reportImportBusy)hint(box,"reading the report locally…").setAttribute("role","status");
    return;
  }
  const batch=reportImport;
  hint(box,(batch.file||"report")+" · "+batch.items.length+" paragraphs. Check the recipients before adding anything. Imported claims are not verified manuscript evidence.");
  if(batch.blank)hint(box,batch.blank+" PDF pages had no readable text and were not imported.");
  if(batch.warning)hint(box,batch.warning);
  const selectRow=line(box);
  const meter=node(box,"p","","import-meter");
  meter.setAttribute("role","status");
  const boxes=[];
  let add;
  function refresh(){
    const selected=selectedImports(batch.items);
    const counts={author:0,editor:0,private:0};
    for(const item of selected)counts[["major","minor","strength"].includes(item.destination)?"author":item.destination]++;
    meter.textContent=selected.length+" selected · "+counts.author+" for authors · "+counts.editor+" editor only · "+counts.private+" private";
    if(add)add.disabled=!selected.length || reportImportBusy;
  }
  function selectAll(enabled){
    for(const [item,box] of boxes)item.selected=box.checked=enabled;
    refresh();
  }
  button(selectRow,"select all",()=>selectAll(true),"link");
  button(selectRow,"clear selection",()=>selectAll(false),"link");
  for(const routesGroup of ["strength","major","minor","editor","private"]){
    const items=batch.items.filter(x=>x.route===routesGroup);
    if(!items.length)continue;
    const group=node(box,"details");group.open=routesGroup!=="editor";
    node(group,"summary",routes[routesGroup]+" · "+items.length);
    for(const item of items){
      const row=node(group,"details");row.open=batch.items.length<=5&&item.route!=="editor";
      node(row,"summary",item.title+(item.page?" · report PDF p. "+item.page:""));
      node(row,"p",item.text,"result");
      const tools=line(row);
      const label=node(tools,"label"), ck=node(label,"input");ck.type="checkbox";ck.checked=item.selected;
      boxes.push([item,ck]);
      label.append(" include paragraph");
      ck.onchange=()=>{item.selected=ck.checked;refresh()};
      select(tools,allowedImportRoutes(item),item.destination,"destination for this paragraph",v=>{
        item.destination=v;refresh();
      });
    }
  }
  const label=node(box,"label"),fill=node(label,"input");fill.type="checkbox";fill.checked=reportFill;
  label.append(" also assemble into empty author or editor report boxes");
  fill.onchange=()=>{reportFill=fill.checked;};
  hint(box,"Assembly also includes notes already assigned to that audience. Existing reports are never replaced. Confidential or unclassified mixed text cannot go to authors.");
  const controls=line(box,"import-actions");
  add=button(controls,"add selected paragraphs",()=>placeReportImports(batch),"primary");
  button(controls,"discard import",()=>{
    reportImport=null;reportFill=false;reportImportTarget="mixed";draw();
    byId("choose-report-file")?.focus({preventScroll:true});
  });
  refresh();
}
function assistance(){
  guidedCard();
  reportImportCard();
  const box=card("optional ai writing tools");
  select(box,assistantLevels,assistanceLevel,"assistance level",level=>send("assistance-level",{level})).className="wide";
  hint(box,"Human reviewed keeps AI off. Writing tools work only on selected reviewer text after journal permission and per-request confirmation. Linked PDFs are never attached.");
  if(assistanceLevel==="writing")hint(box,"Use the translation actions in Review or the writing tools in Report. Check the exact text before sending.");
  else if(provider==="off" || draft.privacy!=="cloud")
    hint(box,"To use writing tools, record journal permission and choose a provider in Settings.");
  button(box,"policy and provider setup",()=>openPage("settings"),"link");
  showReviewPanel();
  const proposal=draft.fullReviewDraft;
  if(proposal){
    const result=card("saved review draft · not approved");
    if(proposal.error)hint(result,proposal.error);
    if(proposal.persona)hint(result,"reviewed as: "+proposal.persona);
    if(proposal.result?.verdict)node(result,"strong","suggested verdict: "+proposal.result.verdict);
    showAssistedEvidence(result,proposal.result||{},proposal.packet||{},proposal.skipped||0);
    if(proposal.result?.findings?.length)button(result,"check and use draft",()=>showApproval("full"),"primary");
  }
}
function refreshRecovery(){
  const view=recoveryView;
  if(!view?.status.isConnected)return;
  view.status.textContent=savePhase==="saving"?"saving current changes…":
    savePhase==="failed"?"current changes are not saved. retry save or make an encrypted backup below.":
    lastSavedAt?"last saved locally: "+lastSavedAt:"this draft has no saved version yet.";
  view.slot.hidden=!versions.length;
  const signature=JSON.stringify(versions);
  if(signature!==view.signature){
    view.list.replaceChildren(...versions.map(v=>new Option(v.label,v.id)));
    view.list.value=versions.some(v=>v.id===checkpointSelection)?checkpointSelection:(versions[0]?.id||"");
    checkpointSelection=view.list.value;
    view.signature=signature;
  }
}
function draftCheckpoint(data){
  if(page!=="settings"||!checkpointView||data.request!==checkpointView.request||
     data.id!==checkpointView.id||data.audience!==checkpointView.audience)return;
  checkpointView=null;
  if(!data.exists){notify(data.error||"that checkpoint is no longer available.");return;}
  const dialog=node(document.body,"dialog");
  const heading=node(dialog,"h2","saved version · "+data.label);
  heading.id="draft-checkpoint-heading";
  dialog.setAttribute("aria-labelledby",heading.id);
  hint(dialog,audiences[data.audience]+". This preview changes nothing. Restoring replaces the whole draft, including both reports and notes, after confirmation.");
  node(dialog,"div",data.text||"this version has no text for this audience.","result");
  const controls=line(dialog);
  const close=()=>{dialog.close();dialog.remove();};
  button(controls,"keep current draft",close,"primary");
  if(savePhase!=="saved")hint(controls,"save your current edits before restoring. you can preview saved versions without changing anything.");
  button(controls,"restore whole draft…",()=>{
    if(savePhase!=="saved"){close();notify("save your current changes before restoring.");return;}
    close();send("restore",{id:data.id});
  },"link").disabled=savePhase!=="saved";
  dialog.oncancel=e=>{e.preventDefault();close()};
  dialog.showModal();
}
function settings() {
  Sessions.settings();
  const box = card("confidentiality for this review");
  node(box,"p",context.meta || "current assignment");
  select(box,{strict:"strict confidential · no ai",cloud:"approved cloud ai · external provider"},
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
    hint(box,"check the journal’s rules for external writing tools. enter the source and date above. select only permitted uses. nothing is generated until you press a Generate button.");
    check(box,"polish a report",draft.permissions,"polish");
    check(box,"translate only · assessment or report",draft.permissions,"translate-only");
    check(box,"translate and polish · assessment or report",draft.permissions,"translate");
    check(box,"draft from routed assessments and questions",draft.permissions,"synthesize");
    hint(box,"select ai writing tools in assistance to translate, edit or assemble selected text without giving a model access to linked pdfs.");
    hint(box,"only use an approved service. report text can contain confidential material. never send manuscript excerpts.");
  }
  hint(box,"use the policy supplied by this journal or editor. do not enter a private invitation link or access token.");
  const connection = card("ai connection");
  node(connection,"p",provider);
  hint(connection,"editing sends a selected report or one assessment with its question and location, including a private note only if explicitly selected. drafting sends the routed assessments, questions and locations for one audience.");
  const choices = line(connection);
  function connect(action) {
    notify(action==="plan" ? "complete sign-in in your browser or choose a saved account…" : "checking connection…");
    send("configure",{action});
  }
  if(draft.privacy==="cloud"){
    button(choices,"Continue with ChatGPT",()=>connect("plan"),"primary");
    button(choices,"api settings",()=>connect("api"));
  } else hint(connection,"strict mode blocks ai requests even when a provider is connected.");
  hint(connection,"chatgpt uses your eligible plan or credits. sign-in is saved in macos keychain. the app asks before sending any text.");
  const controls=line(connection);
  if(provider!=="off") button(controls,"turn off ai",()=>connect("off"),"link");
  button(controls,"sign out of chatgpt",()=>connect("signout"),"link");
  openLink(controls,"manage usage","https://chatgpt.com/settings/usage");
  const storage = card("draft recovery");
  const recoveryStatus=node(storage,"p");
  recoveryStatus.setAttribute("role","status");
  protectionPanel(storage);
  const buttons = line(storage);
  button(buttons,"save encrypted backup",()=>send("backup",{draft}));
  button(buttons,"import backup",()=>send("import")).disabled=busy;
  const history=node(storage,"div");
  node(history,"div","","rule");
  const list=select(history,{},"","saved versions",value=>{checkpointSelection=value;checkpointView=null});
  select(history,audiences,checkpointAudience,"checkpoint preview audience",value=>{checkpointAudience=value;checkpointView=null});
  button(history,"preview saved version",()=>{
    if(!list.value)return;
    checkpointView={id:list.value,audience:checkpointAudience,request:String(++checkpointSerial)};
    send("checkpoint-preview",checkpointView);
  }).disabled=busy;
  recoveryView={status:recoveryStatus,slot:history,list,signature:null};
  refreshRecovery();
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
  if (assistanceLevel!=="writing"||req.level!==assistanceLevel||req.session!==draft || req.provider!==provider || req.language!==draft.language || !policyReady(req.mode)) return false;
  if (snapshot(req.audience)!==req.outline) return false;
  if (req.scope==="assessment") return draft.notes[req.key]===req.item && (req.item.text||"")===req.text;
  return draft.reports[req.audience]===req.item && (req.item.text||"")===req.text;
}
function ask(mode,text,key) {
  if(!key && Sessions.pending())return notify("review the saved interview answers first.");
  if (busy||reportImportBusy) return notify("finish the current request first.");
  const synthesis=mode==="synthesize";
  const scope=key ? "assessment" : "report";
  if (assistanceLevel!=="writing" || !policyReady(mode)) {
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
  } else {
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
  const req={...payload,level:assistanceLevel,session:draft,item,moduleID,outline:snapshot(target)};
  function request(){
    if (busy || !stillCurrent(req)) return notify("the text, permission or provider changed. check again.");
    pending=req;
    busy=true;
    notify("waiting for ai response…");
    send("request",payload);
  }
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
    draw();notify("the text, permission, provider or level changed. the proposed text was discarded.");return;
  }
  const assessment = req.scope==="assessment";
  draft.use.push(new Date().toLocaleString()+" · "+req.provider+" · "+actionsUsed[req.mode]+" · "+req.scope+" · "+req.audience);
  save();
  const dialog=node(document.body,"dialog");
  dialog.style.cssText="max-width:90%;width:620px;background:var(--paper);color:var(--ink);border:1px solid var(--line);border-radius:14px;padding:20px";
  node(dialog,"h2",assessment?"check the proposed assessment":"check the proposed "+audiences[req.audience]);
  const details=node(dialog,"details");
  details.open=true;
  node(details,"summary",assessment?"original assessment":req.mode==="synthesize"?"routed assessments":"original report");
  node(details,"div",req.mode==="synthesize"?req.assessments.map(x=>[x.location,x.text].filter(Boolean).join(" · ")).join("\n\n"):req.text,"result");
  if(req.mode==="synthesize" && req.text.trim())hint(dialog,"accepting will replace your current report. the original is kept under your report.");
  node(dialog,"h3","proposed wording");
  hint(dialog,"check meaning, uncertainty, numerical details, quotations and negations against the original.");
  node(dialog,"div",data.output,"result proposed-text");
  let confirmNumbers=numericReview(dialog,req,data.output);
  const actions=line(dialog,"flow");
  let closed=false;
  const close=()=>{closed=true;dialog.close();dialog.remove();draw();notify("")};
  button(actions,"dismiss",close);
  dialog.oncancel=e=>{e.preventDefault();close()};
  const accept=button(actions,"accept edited copy",()=>{
      if (closed || !data.output?.trim() || (confirmNumbers&&!confirmNumbers.checked)) return;
      if (!stillCurrent(req)) {
        hint(dialog,"the assessment, report, plan or permission changed. dismiss this suggestion and check the current text.");return;
      }
        const item=req.item;
        item.original=req.text;
        item.originalOperations=operations(item);
        item.text=data.output;
        const used=req.mode==="synthesize" ? [...noteOperations(req.audience),...(data.reusesOriginal?operations(item):[])] : operations(item);
        item.operations=[...new Set([...used,req.mode])];
        if (assessment) {
          item.originalRoute=item.route;
          page="review";moduleID=req.moduleID;
        } else {
          item.originalBasedOn=item.basedOn=req.outline;
          audience=req.audience;page="report";
        }
      for(const report of Object.values(draft.reports)) neutralizeDisclosure(report);
      save(true);close();if (!assessment) window.scrollTo(0,0);
    },"primary");
    if(confirmNumbers){
      accept.disabled=true;
      confirmNumbers.onchange=()=>{accept.disabled=!confirmNumbers.checked;};
    }
    if(req.scope==="report")ReportEdits.proposal(dialog,req,data,accept,confirmNumbers,box=>{confirmNumbers=box});
  dialog.showModal();
}


// Treat imported files as data. Reject invalid shapes before replacing a draft.
function validateImport(next) {
  const record = value => value && typeof value==="object" && !Array.isArray(value);
  const optionalText = value => value===undefined || typeof value==="string";
  const validOps=arr=>arr===undefined || (Array.isArray(arr) && arr.every(k=>typeof k==="string" && Object.hasOwn(actionsUsed,k)));
  const validEdits=item=>record(item) && optionalText(item.text) && optionalText(item.original) &&
    validOps(item.operations) && validOps(item.originalOperations);
  const validPlan=plan=>record(plan) && optionalText(plan.lastQuestion) &&
    (plan.guidedAnswers===undefined||(record(plan.guidedAnswers)&&Object.values(plan.guidedAnswers).every(n=>
      record(n)&&typeof n.text==="string"&&typeof n.location==="string"&&Object.hasOwn(routes,n.route)))) &&
    record(plan.notes) && record(plan.custom) && record(plan.designs) &&
    (plan.hidden===undefined || (record(plan.hidden) && Object.values(plan.hidden).every(v=>typeof v==="boolean"))) &&
    Object.values(plan.notes).every(n=>validEdits(n) && Object.hasOwn(routes,n.route) && optionalText(n.location) &&
      (n.pagePin===undefined || validPagePin(n.pagePin)) && optionalText(n.comparison) &&
      (n.relation===undefined || Object.hasOwn(relations,n.relation)) &&
      (n.otherPins===undefined || (Array.isArray(n.otherPins)&&n.otherPins.length<=11&&n.otherPins.every(validSource)&&validPagePin(n.pagePin)))) &&
    Object.values(plan.custom).every(list=>Array.isArray(list) && list.every(q=>
      record(q) && typeof q.ask==="string" && optionalText(q.find) && optionalText(q.where)));
  const valid = validPlan(next) && record(next.reports) && Array.isArray(next.use) &&
    (next.previousPlan===undefined || (validPlan(next.previousPlan) && record(next.previousPlan.hidden))) &&
    Sessions.valid(next) && Clips.valid(next) && validRevisionData(next) &&
    validConsistency(next.consistency) && journalFormValid(next.journalForm) &&
    next.use.every(v=>typeof v==="string") && optionalText(next.language) &&
    ["author","editor"].every(id=>{
      const item=next.reports[id];
      return validEdits(item) && ["basedOn","originalBasedOn","disclosure","generated","assistance"].every(k=>optionalText(item[k]));
    });
  if (!valid) return notify("this backup has an invalid draft format.");
  send("validated",{draft:next});
}
