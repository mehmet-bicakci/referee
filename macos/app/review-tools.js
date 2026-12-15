"use strict";
// Private annotations live beside an assessment. Only the explicit fields in
// entries() may enter an outline, report, or assistant request.
const relations={reference:"reference",support:"supports",conflict:"contradicts",context:"context"};
function sourcePins(note){
  if(!validPagePin(note?.pagePin))return [];
  const first=Object.hasOwn(relations,note.relation)?note.relation:"reference";
  const rest=Array.isArray(note.otherPins)?note.otherPins.filter(validSource):[];
  return [{pin:note.pagePin,relation:first},...rest];
}
function validSource(value){
  return value && validPagePin(value.pin) && Object.hasOwn(relations,value.relation);
}
function pinID(pin){return pin.sha256+"."+pin.page;}
function pageLabel(pin){return pin.label+" · p. "+pin.page+" · "+pin.sha256.slice(0,8);}
function openSource(parent,pin){
  const b=button(parent,pageLabel(pin),()=>{
    notify("looking for the exact pdf version…");
    send("open-pin",{pin});
  },"chip page-link");
  b.setAttribute("aria-label","go to pinned page · "+pageLabel(pin));
  return b;
}
function hasConflict(note){return sourcePins(note).some(p=>p.relation==="conflict");}
function reviewSources(row,key,note,changed){
  const box=node(row,"div","","sources");
  const list=node(box,"div");
  const capture=button(box,"pin this page",()=>{
    pendingPagePin={request:String(++nextPinRequest),plan:draft.notes,draft,key,note,add};
    send("capture-pin",{request:pendingPagePin.request});
  },"link");
  capture.title="private navigation only. use evidence location for text that belongs in a report.";
  const resolution=node(box,"details");
  node(resolution,"summary","private comparison notes");
  field(resolution,"what do the sources support or contradict?",note,"comparison",2,
    "only for you · check the surrounding pages before drawing a conclusion",changed);
  const review=line(box,"between");
  const label=node(review,"label"), checked=node(label,"input");
  checked.type="checkbox";
  label.append(" evidence checked");
  checked.onchange=()=>{
    if(checked.checked && note.text?.trim())note.evidenceChecked=evidenceCheckKey(note);
    else delete note.evidenceChecked;
    changed();save();
  };
  const status=node(review,"small");
  function refresh(){
    checked.disabled=!note.text?.trim();
    checked.checked=!checked.disabled&&evidenceWasChecked(note);
    status.textContent=checked.disabled?"write your assessment first":
      checked.checked?"checked by you":hasConflict(note)?"review the conflicting sources":
      note.evidenceChecked?"changed · check again":"after you verify the source";
    status.className=!checked.checked&&hasConflict(note)?"warning":"";
  }
  function apply(pins){
    if(pins.length){
      note.pagePin=pins[0].pin;note.relation=pins[0].relation;
    }else{delete note.pagePin;delete note.relation;}
    if(pins.length>1)note.otherPins=pins.slice(1);else delete note.otherPins;
    changed();save();paint();
  }
  function add(pin){
    if(!box.isConnected||!validPagePin(pin)||draft.hidden[key])return;
    const pins=sourcePins(note);
    if(pins.some(s=>pinID(s.pin)===pinID(pin)))return notify("this page is already pinned to this assessment.");
    if(pins.length>=12)return notify("this assessment already has 12 pages. remove one to add another.");
    apply([...pins,{pin,relation:"reference"}]);
    notify("saved a private page link. check the passage in context.");
  }
  function paint(){
    list.replaceChildren();
    const pins=sourcePins(note);
    for(const [i,s] of pins.entries()){
      const tools=line(list,"page-pin");
      openSource(tools,s.pin);
      select(tools,relations,s.relation,"relationship to assessment · "+pageLabel(s.pin),v=>{
        pins[i]={pin:s.pin,relation:v};apply(pins);
      });
      button(tools,"remove pin",()=>apply(pins.filter((_,j)=>j!==i)),"link")
        .setAttribute("aria-label","remove pin · "+pageLabel(s.pin));
    }
    capture.textContent=pins.length?"pin another page":"pin this page";
    resolution.hidden=pins.length<2&&!note.comparison&&!hasConflict(note);
    refresh();
  }
  paint();
  return {add,refresh};
}
function capturedPagePin(data){
  if(Clips.bookmark(data))return;
  if(typeof revisionPinResult==="function"&&revisionPinResult(data))return;
  const pending=pendingPagePin;
  if(!pending||pending.request!==data.request)return;
  pendingPagePin=null;
  if(pending.draft!==draft||pending.plan!==draft.notes||draft.hidden[pending.key]||
      (draft.notes[pending.key]&&draft.notes[pending.key]!==pending.note))return;
  if(!validPagePin(data.pin))return notify(data.error||"could not capture this pdf page.");
  pending.add(data.pin);
}

let questionFilter="all", questionQuery="", focusKey="", questionRows=new Map();
const questionScopes={all:"all questions",open:"unanswered",follow:"needs follow-up",clear:"no concern",na:"not applicable",flag:"flagged",checks:"evidence to check",conflicts:"conflicting evidence",
  author:"for authors",editor:"for editor",private:"private notes"};
function resetNavigation(){
  questionFilter="all";questionQuery="";focusKey="";questionRows.clear();
}
function needsCheck(n){return !!n?.text?.trim()&&!evidenceWasChecked(n);}
function visibleQuestion(q){
  const note=draft.notes[q.key], text=note?.text?.trim(),route=note?.route;
  const match={all:true,open:!Sessions.done(note),follow:note?.status==="follow",clear:note?.status==="clear",na:note?.status==="na",flag:!!note?.flagged,checks:needsCheck(note),conflicts:hasConflict(note),
    author:text&&["strength","minor","major"].includes(route),editor:text&&route==="editor",private:text&&route==="private"};
  if(!match[questionFilter])return false;
  const hay=[q.ask,q.where,text,note?.location,note?.comparison].join(" ").toLocaleLowerCase();
  return questionQuery.trim().toLocaleLowerCase().split(/\s+/).every(word=>hay.includes(word));
}
function jumpQuestion(key){
  if(!guidedQuestions().some(q=>q.key===key))return notify("that question is no longer in the active plan.");
  resetNavigation();
  Sessions.jump(key);moduleID=key.split("|")[0];focusKey=key;openPage("review");
}
function scrollQuestion(key){
  const row=questionRows.get(key);
  if(!row?.isConnected)return;
  row.tabIndex=-1;
  row.focus({preventScroll:true});
  const offset=document.querySelector("header").getBoundingClientRect().height+12;
  window.scrollTo(0,Math.max(0,window.scrollY+row.getBoundingClientRect().top-offset));
}
function planNavigation(box,progress){
  const meter=node(box,"progress","","wide");
  meter.setAttribute("aria-label","answered across all active study designs");
  const controls=line(box,"plan-tools");
  const scope=select(controls,questionScopes,questionFilter,"filter across all active designs",value=>{
    questionFilter=value;refresh();results.open=true;
  });
  const input=node(controls,"input");input.type="search";
  input.value=questionQuery;input.placeholder="find a question or note";
  input.setAttribute("aria-label","find a question or note across designs");
  input.oninput=()=>{questionQuery=input.value;refresh();results.open=true;};
  input.onkeydown=e=>{
    if(e.key==="Enter"){e.preventDefault();results.querySelector("button")?.click();}
  };
  const actions=line(box,"between");
  const next=button(actions,"next unanswered",()=>{
    const all=guidedQuestions(), i=all.findIndex(q=>q.key===draft.lastQuestion);
    const q=all.slice(i+1).concat(all.slice(0,i+1)).find(q=>!Sessions.done(draft.notes[q.key]));
    if(q)jumpQuestion(q.key);
  },"link");
  const resume=button(actions,"resume last edit",()=>jumpQuestion(draft.lastQuestion),"link");
  const flag=button(actions,"flagged",()=>{
    questionQuery=input.value="";scope.value=questionFilter="flag";refresh();results.open=true;
  },"link");
  const results=node(box,"details","","queue");
  const label=node(results,"summary"),list=node(results,"div");
  results.open=!!questionQuery||questionFilter!=="all";
  function refresh(){
    const all=guidedQuestions(), answered=all.filter(q=>Sessions.done(draft.notes[q.key])).length;
    const marked=all.filter(q=>draft.notes[q.key]?.flagged).length;
    meter.max=all.length||1;meter.value=answered;
    progress.textContent=answered+" of "+all.length+" reviewed · all designs";
    Sessions.meter(all,answered);
    flag.textContent=marked+" flagged";flag.disabled=!marked;
    resume.hidden=!all.some(q=>q.key===draft.lastQuestion);
    next.disabled=answered===all.length;
    const matches=all.filter(visibleQuestion);
    label.textContent="jump to a question · "+matches.length+" matches";
    list.replaceChildren();
    if(!matches.length)hint(list,"no questions match. change the filter or search terms.");
    for(const q of matches){
      const n=draft.notes[q.key],design=window.methods.find(m=>m.id===q.key.split("|")[0]);
      const row=button(list,"",()=>jumpQuestion(q.key),"jump");
      node(row,"small",design.label+" · "+(Sessions.caption(n))+(n?.flagged?" · flagged":""));
      node(row,"span",q.ask);
    }
  }
  return refresh;
}

function protectionChanged(data){
  context.protected=data.protected===true;
  lastSavedAt=data.savedAt||lastSavedAt;
  byId("save").textContent=savedStatus();
  if(page==="settings")draw();
  notify(context.protected?"this round’s draft and history are protected. close the review to lock it.":"protection removed for this round.");
}
function protectionPanel(storage){
  node(storage,"strong",context.protected?"encrypted on disk · unlocked in this window":"this round’s draft is unencrypted");
  hint(storage,"covers this draft and up to eight earlier versions. other rounds, old copies, archive files, pdfs, exports and browser drafts are separate. older builds cannot open a protected draft.");
  button(storage,context.protected?"remove passphrase…":"protect this draft…",()=>{
    if(!busy&&!reportImportBusy)send("protect-draft",{enable:!context.protected});
    else notify("wait for the current request to finish.");
  },context.protected?"":"primary");
  if(context.protected)hint(storage,"close this review to lock it. keep your passphrase safe. there is no reset.");
  node(storage,"div","","rule");
  if(lastSavedAt)button(storage,"keep this version before my next change",()=>send("checkpoint-next"),"link");
  hint(storage,"save a separate encrypted backup before large changes. it contains your draft, without linked files or history.");
}
function reportChanges(parent,item,target){
  // Never show old text or titles removed from this audience.
  try{
    const before=JSON.parse(item.basedOn);
    if(!Array.isArray(before))return;
    const previous=new Map(before.map(pair=>[pair[0].key,JSON.stringify(pair)]));
    let added=0,edited=0;
    for(const pair of JSON.parse(snapshot(target))){
      if(!previous.has(pair[0].key))added++;
      else if(previous.get(pair[0].key)!==JSON.stringify(pair))edited++;
      previous.delete(pair[0].key);
    }
    node(parent,"p",added+" added · "+edited+" changed · "+previous.size+" no longer included","attention");
  }catch{/* legacy outlines have no reliable comparison */}
}
function reportChecks(target){
  const selected=entries(target).map(e=>draft.notes[e.key]);
  return {count:selected.length,unverified:selected.filter(needsCheck).length,
    conflicts:selected.filter(n=>hasConflict(n)&&needsCheck(n)).length,
    flagged:selected.filter(n=>n.flagged).length};
}
function preflightSummary(target){
  const checks=reportChecks(target);
  if(!checks.count)return "no routed assessments. check the report against your sources.";
  return checks.unverified+" of "+checks.count+" assessments need evidence checks"+
    (checks.conflicts?" · "+checks.conflicts+" with conflicting sources":"")+
    (checks.flagged?" · "+checks.flagged+" flagged":"")+". check any text added directly to the report.";
}
function audienceOverlap(text,target){
  // Whitespace and punctuation edits must not hide a confidential paragraph.
  // Never print the private passage to the other audience.
  const normalize=value=>typeof value==="string"?value.normalize("NFKC").toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu," ").trim():"";
  const outgoing=normalize(text);
  if(!outgoing)return false;
  const other=target==="author"?"editor":"author";
  const sources=[draft.checks,...(draft.clips||[]).map(c=>c.comment)];
  for(const plan of [draft,draft.previousPlan].filter(Boolean)){
    for(const a of Object.values(plan.guidedAnswers||{}))sources.push(a.text,a.location);
    for(const entry of Object.values(plan.notes||{})){
      if(entry.route==="private" || (entry.route==="editor")!==(target==="editor"))sources.push(entry.text,entry.location);
      sources.push(entry.comparison);
    }
  }
  if(target==="author"){
    if(typeof consistencyPrivateTexts==="function")sources.push(...consistencyPrivateTexts());
    if(typeof revisionPrivateTexts==="function")sources.push(...revisionPrivateTexts());
    if(typeof journalPrivateTexts==="function")sources.push(...journalPrivateTexts());
  }
  if(target!=="private")sources.push(draft.reports[other]?.text,draft.reports[other]?.disclosure);
  const fragments=new Set();
  for(const source of sources){
    const value=normalize(source);
    if(value.length<12)continue;
    if(outgoing.includes(value))return true;
    if(value.length>=48)for(let i=0;i+40<=value.length;i+=8)fragments.add(value.slice(i,i+40));
  }
  if(fragments.size)for(let i=0;i+40<=outgoing.length;i++)if(fragments.has(outgoing.slice(i,i+40)))return true;
  return false;
}

// Compare numerical tokens as a multiset. The reviewer decides whether a
// difference is legitimate (for example a locale change or new numbering).
function numberChanges(source,proposal){
  const values=text=>(text.normalize("NFKC").replace(/−/g,"-")
    .match(/(?:[<>≤≥]=?\s*)?[+-]?(?:\d+(?:[.,]\d+)*|[.,]\d+)(?:[eE][+-]?\d+)?(?:\s*%)?/g)||[])
    .map(x=>x.replace(/\s/g,""));
  const counts=new Map();
  for(const n of values(source))counts.set(n,(counts.get(n)||0)+1);
  for(const n of values(proposal))counts.set(n,(counts.get(n)||0)-1);
  const missing=[],added=[];
  for(const [number,count] of counts){
    if(count)(count>0?missing:added).push(number+(Math.abs(count)>1?" × "+Math.abs(count):""));
  }
  return {missing,added};
}
// These are lexical reminders, never a translation score. Absence of a cue
// does not prove equivalence. Inspect the complete source and proposed wording.
function wordingCues(source,proposal){
  const rules=[
    ["negation",/^(?:not|no|never|cannot|neither|without|doesn’t|don’t|nicht|kein(?:e|en|em|er|es)?|ohne|nie|değil(?:dir)?|yok(?:tur)?|hayır)$/u],
    ["uncertainty",/^(?:may|might|possibly|could|seems?|suggests?|uncertain|perhaps|möglich(?:erweise)?|könnte[n]?|vermutlich|olabilir|belki|muhtemelen|görünüyor)$/u],
    ["causal language",/^(?:causal|causality|causes?|caused|proves?|demonstrates?|verursacht|kausal|nedensel|kanıtlar)$/u],
    ["direction",/^(?:higher|lower|increase[sd]?|decrease[sd]?|negative|positive|more|less|höher|weniger|mehr|azalma|artış|düşük|yüksek)$/u]
  ];
  const words=s=>new Set(s.normalize("NFC").toLowerCase().replace(/'/g,"’").match(/[\p{L}’]+/gu)||[]);
  const a=words(source),b=words(proposal);
  return rules.flatMap(([label,pattern])=>{
    const before=[...a].filter(v=>pattern.test(v)),after=[...b].filter(v=>pattern.test(v));
    return before.join(" ")===after.join(" ")?[]:[label+" · "+(before.join(", ")||"—")+" → "+(after.join(", ")||"—")];
  });
}
function numericReview(dialog,req,proposal){
  const source=req.mode==="synthesize"?req.assessments.map(x=>[x.location,x.text].join(" ")).join("\n"):req.text;
  const {missing,added}=numberChanges(source,proposal);
  const cues=wordingCues(source,proposal);
  if(!missing.length&&!added.length&&!cues.length)return null;
  const warning=node(dialog,"div","","attention");
  if(cues.length){
    node(warning,"strong","check meaning against the original");
    for(const cue of cues)node(warning,"p",cue);
    hint(warning,"simple word checks in english, german and turkish can miss meaning or flag valid translations. check each sentence in context.");
  }
  if(missing.length||added.length)node(warning,"strong","check changed numbers");
  const summarize=values=>values.slice(0,20).join(", ")+(values.length>20?" and "+(values.length-20)+" more":"");
  if(missing.length)node(warning,"p","only in the original or less frequent in the proposal · "+summarize(missing));
  if(added.length)node(warning,"p","new or more frequent in the proposal · "+summarize(added));
  if(missing.length||added.length)hint(warning,"formatting or list numbers can cause a warning. check estimates, signs, sample sizes and citations yourself.");
  const label=node(warning,"label"),confirm=node(label,"input");
  confirm.type="checkbox";
  label.append(cues.length?" i checked the wording and any numerical differences.":" i checked the numerical differences.");
  return confirm;
}

// Availability is a session observation, not an evidence review or draft field.
const pinChecks=new Map();
let verifyID=0;
function resetPinVerification(){pinChecks.clear()}
function reportPins(target){
  return Array.from(new Map(entries(target).flatMap(e=>{
    const n=draft.notes[e.key];
    return [...sourcePins(n).map(s=>s.pin),...Clips.pins(n)].map(pin=>[pinID(pin),pin]);
  })).values());
}
function reportPinState(target){
  const pins=reportPins(target);
  if(!pins.length){pinChecks.delete(target);return null;}
  const key=pins.map(pinID).sort().join("|");
  let record=pinChecks.get(target);
  if(record?.key!==key){
    record={key,pins,pending:null,result:null,error:"",paint:null,previewPaint:null,revision:0};
    pinChecks.set(target,record);
  } else record.pins=pins;
  return record;
}
function pinAvailabilityLabel(record){
  const total=record.pins.length, missing=record.result?.missing.length??0;
  const time=record.result?.checkedAt;
  return "last check"+(time?" at "+time:"")+" · "+(total-missing)+" of "+total+" exact pages available"+
    (missing?" · "+missing+" unavailable":"");
}
function paintPinCheck(record){
  record.paint?.();
  record.previewPaint?.();
}
function requestPinVerification(record,target){
  if(reportPinState(target)!==record||record.pending)return;
  const request=String(++verifyID);
  record.pending=request;
  record.error="";
  record.revision++;
  paintPinCheck(record);
  send("verify-pins",{request,pins:record.pins});
}
function pinVerification(parent,target){
  const record=reportPinState(target);
  if(!record)return;
  const box=node(parent,"div","","verification");
  const verify=button(box,"check pinned files",()=>requestPinVerification(record,target),"link");
  verify.title="check that the exact pages are available without changing the open pdf";
  const state=node(box,"div");
  state.setAttribute("role","status");
  function paint(){
    if(!box.isConnected)return;
    verify.disabled=!!record.pending;
    state.replaceChildren();
    const hasMissing=!!record.result?.missing.length;
    state.className=hasMissing?"attention":record.error?"warning":"hint";
    if(record.pending)hint(state,"checking linked pdf versions on this mac…");
    if(record.error)node(state,"p","file check could not be completed · "+record.error);
    if(!record.result&&!record.pending&&!record.error)state.textContent=record.pins.length+" unique pages · file availability not checked this session";
    if(record.result){
      node(state,"strong",pinAvailabilityLabel(record));
      if(hasMissing){
        hint(state,"find the original pdf or revisit the assessment. a past evidence check refers to the version originally reviewed.");
        const list=node(state,"ul");
        const missing=new Set(record.result.missing);
        for(const pin of record.pins)if(missing.has(pinID(pin)))node(list,"li",pageLabel(pin));
      }else hint(state,"file versions matched at the last check. this does not verify what the passages mean.");
    }
  }
  record.paint=paint;
  paint();
}
function sourcePinsVerified(data){
  const match=Array.from(pinChecks).find(([,record])=>record.pending===data.request);
  if(!match)return;
  const [target,record]=match;
  if(reportPinState(target)!==record)return;
  record.pending=null;
  record.revision++;
  if(data.error)record.error=data.error;
  else if(!Array.isArray(data.available))record.error="no file availability result was returned.";
  else{
    const available=new Set(data.available.filter(validPagePin).map(pinID));
    const checkedAt=new Date().toLocaleTimeString(undefined,{hour:"2-digit",minute:"2-digit",second:"2-digit"});
    record.result={missing:record.pins.map(pinID).filter(id=>!available.has(id)),checkedAt};
    record.error="";
  }
  paintPinCheck(record);
}
