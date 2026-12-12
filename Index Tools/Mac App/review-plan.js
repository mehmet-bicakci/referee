"use strict";

// Navigation has no separate answer store. Both views edit draft.notes.
const reviewPlan=(()=>{
  let focus="", pending=null, serial=0;
  const states={auto:"follow assessment",clear:"reviewed · no concern",na:"not applicable"};
  function list(){
    const items=[];
    for(const m of window.methods.filter(activeDesign)){
      for(const q of questionsFor(m)){
        const key=m.id+"|"+q.ask;
        if(!draft.hidden[key]) items.push({key,design:m.id,label:m.label,ask:q.ask});
      }
    }
    return items;
  }
  function status(note){
    if(note?.reviewState==="na")return states.na;
    if(note?.reviewState==="clear")return states.clear;
    return note?.text?.trim()?routes[note.route]:"unanswered";
  }
  function reset(){
    pending=null;focus="";
  }
  function go(key){
    const target=list().find(row=>row.key===key);
    if(!target)return notify("choose an active question.");
    moduleID=target.design;
    focus=target.key;
    draft.cursor=focus;
    save();openPage("review");
  }
  function move(step){
    const items=list(),i=items.findIndex(r=>r.key===focus);
    if(i>=0&&items[i+step])go(items[i+step].key);
  }
  function controls(box,progress){
    const items=list();
    const idx=items.findIndex(r=>r.key===focus);
    if(idx<0)focus="";
    const meter=node(box,"progress","","wide");
    meter.setAttribute("aria-label","questions reviewed across active designs");
    meter.max=items.length||1;
    const nav=line(box,"between");
    if(focus){
      const prev=button(nav,"previous",()=>move(-1));prev.disabled=idx===0;prev.title="⌥ ↑";
      node(nav,"small","question "+(idx+1)+" of "+items.length);
      const next=button(nav,"next",()=>move(1),"primary");next.disabled=idx===items.length-1;next.title="⌥ ↓";
      button(nav,"full plan",()=>{focus="";openPage("review")},"link");
    }else{
      const current=items.find(r=>r.design===moduleID)||items[0];
      button(nav,"focus on one question",()=>go(current.key),"primary").disabled=!current;
      if(items.some(r=>r.key===draft.cursor))button(nav,"resume last question",()=>go(draft.cursor),"link");
    }
    const row=line(box,"between flow");
    function next(predicate){
      const i=items.findIndex(r=>r.key===(focus||draft.cursor));
      const match=items.slice(i+1).concat(items.slice(0,i+1)).find(predicate);
      if(match)go(match.key);
    }
    const flagged=q=>draft.notes[q.key]?.flagged;
    const open=q=>!flagged(q)&&status(draft.notes[q.key])==="unanswered";
    const skip=button(row,"next unanswered",()=>next(open),"link");
    const flag=button(row,"next flagged",()=>next(flagged),"link");
    const finder=node(box,"details","","flow");
    node(finder,"summary","find a question or assessment");
    const fields=node(finder,"div","","planbar");
    const search=node(fields,"input");search.type="search";
    search.placeholder="search across designs";
    search.setAttribute("aria-label",search.placeholder);
    const filter=select(fields,{all:"all",open:"unanswered",flags:"flagged",marks:"bookmarked"},"all","show questions",paint);
    const results=node(finder,"div","","queue");
    function paint(){
      const words=(search.value||"").toLocaleLowerCase().trim().split(/\s+/);
      results.replaceChildren();
      for(const q of items){
        const n=draft.notes[q.key];
        if((filter.value==="open"&&!open(q))||(filter.value==="flags"&&!flagged(q))||
           (filter.value==="marks"&&!n?.bookmarks?.length))continue;
        const hay=[q.label,q.ask,n?.text,n?.location].join(" ").toLocaleLowerCase();
        if(!words.every(w=>hay.includes(w)))continue;
        const b=button(results,"",()=>go(q.key),"jump");
        node(b,"small",q.label+" · "+status(n)+(n?.flagged?" · flagged":""));
        node(b,"div",q.ask);
      }
      if(!results.children.length)hint(results,"no matches in the active plan.");
    }
    search.oninput=paint;
    finder.ontoggle=()=>{if(finder.open)paint()};
    search.onkeydown=e=>{
      if(e.key==="Enter"){e.preventDefault();results.querySelector("button")?.click();}
    };
    return ()=>{
      const remaining=items.filter(open).length,flags=items.filter(flagged).length;
      meter.value=items.length-remaining-flags;
      progress.textContent=meter.value+" of "+items.length+" reviewed · "+flags+" flagged";
      skip.disabled=!remaining;flag.disabled=!flags;
      if(finder.open)paint();
    };
  }
  function stateControls(row,n,route,changed){
    const actions=line(row,"between flow");
    const flag=button(actions,"",()=>{
      n.flagged=!n.flagged;changed();save();refresh();
    },"link");
    const state=select(actions,states,n.reviewState||"auto","review progress",s=>{
      if(s==="na"&&n.route!=="private"){
        state.value=n.reviewState||"auto";
        return notify("choose private note before marking this question not applicable.");
      }
      n.reviewState=s;changed();save();refresh();
    });
    function refresh(){
      flag.textContent=n.flagged?"clear flag":"flag for later";
      flag.setAttribute("aria-pressed",String(!!n.flagged));
      route.disabled=n.reviewState==="na";
      state.title="progress is private. use the audience selector to route an assessment.";
    }
    refresh();
  }
  function isMark(m){
    return !!m&&typeof m==="object"&&!Array.isArray(m)&&Object.keys(m).length===3&&
      typeof m.sha256==="string"&&/^[a-f0-9]{64}$/.test(m.sha256)&&
      Number.isInteger(m.page)&&m.page>0&&m.page<=1000000&&
      typeof m.label==="string"&&m.label.length>0&&m.label.length<=255&&!/[\/\x00-\x1f\x7f-\x9f]/.test(m.label);
  }
  const markKey=m=>m.sha256+"."+m.page;
  function valid(n){
    const marks=n.bookmarks;
    return (n.flagged===undefined||typeof n.flagged==="boolean")&&
      (n.reviewState===undefined||typeof n.reviewState==="string"&&Object.hasOwn(states,n.reviewState))&&
      (n.reviewState!=="na"||n.route==="private")&&
      (marks===undefined||Array.isArray(marks)&&marks.length<=12&&marks.every(isMark)&&
       new Set(marks.map(markKey)).size===marks.length);
  }
  function displayMark(parent,m){
    const label=m.label+" · p. "+m.page;
    const buttonEl=button(parent,label,()=>send("open-bookmark",{mark:m}),"chip");
    buttonEl.title="open exact PDF · "+m.sha256;
    node(parent,"small",m.sha256.slice(0,8));
  }
  function bookmarks(row,n,key,changed){
    const wrap=node(row,"div","","bookmarks flow");
    const marks=node(wrap,"div");
    function paint(){
      marks.replaceChildren();
      for(const m of n.bookmarks||[]){
        const slot=line(marks,"flow");displayMark(slot,m);
        const remove=button(slot,"remove bookmark",()=>{
          n.bookmarks=n.bookmarks.filter(a=>a!==m);
          changed();save();paint();
        },"link");
        remove.setAttribute("aria-label","remove bookmark for "+m.label+" page "+m.page);
      }
    }
    paint();
    const add=button(wrap,"bookmark current page",()=>{
      if((n.bookmarks||[]).length>=12)return notify("remove a bookmark before adding another.");
      if(pending)return notify("waiting for the current page.");
      const id=String(++serial);
      pending={id,key,plan:draft.notes,add(mark){
        const saved=n.bookmarks||=[];
        if(saved.some(a=>markKey(a)===markKey(mark)))return notify("this page is already linked.");
        saved.push(mark);changed();save();paint();
        notify("private bookmark added. use evidence location for text that belongs in the report.");
      }};
      send("bookmark",{id});
    },"link");
    add.title="save a private link to this PDF version and page";
  }
  function result(data){
    if(!pending||data.id!==pending.id)return;
    const request=pending;pending=null;
    if(request.plan!==draft.notes||draft.hidden[request.key]||page!=="review")return;
    if(!isMark(data.mark))return notify("open a linked local pdf up to 128 mb to add a bookmark.");
    request.add(data.mark);
  }
  function reportLinks(parent,selected){
    const linked=selected.filter(n=>draft.notes[n.key].bookmarks?.length);
    if(!linked.length)return;
    const box=node(parent,"details","","bookmarks");
    node(box,"summary","verify sources · "+linked.length+" linked assessments");
    hint(box,"open the original page and check the claim. these links stay out of the report and ai requests.");
    for(const n of linked){
      node(box,"p",n.text);
      for(const mark of draft.notes[n.key].bookmarks)displayMark(line(box,"flow"),mark);
    }
  }
  function redraw(){
    pending=null;
    if(focus&&!list().some(r=>r.key===focus))focus="";
  }
  window.addEventListener("keydown",event=>{
    if(!focus||page!=="review"||!event.altKey||event.metaKey||event.ctrlKey||event.shiftKey||
       event.target.closest?.("input,textarea,select,dialog")||document.querySelector("dialog[open]"))return;
    if(event.key==="ArrowDown"||event.key==="ArrowUp"){
      event.preventDefault();move(event.key==="ArrowDown"?1:-1);
    }
  });
  return {controls,stateControls,bookmarks,reportLinks,valid,result,go,reset,redraw,focused:()=>focus};
})();
function bookmarkResult(data){reviewPlan.result(data)}

// Compare only the currently active audience with its saved outline.
// Count removals without echoing withdrawn questions or confidential text.
function outlineChanges(parent,item,selected){
  let old;
  try {
    const rows=JSON.parse(item.basedOn);
    if(!Array.isArray(rows)||rows.some(pair=>!Array.isArray(pair)||typeof pair[0]?.key!=="string"))return;
    old=new Map(rows.map(([entry,ops])=>[entry.key,{entry,ops}]));
  }catch{return;}
  const added=[],changed=[];
  for(const entry of selected){
    const previous=old.get(entry.key);
    if(!previous)added.push(entry);
    else if(["text","location","route"].some(k=>previous.entry[k]!==entry[k])||
            JSON.stringify(previous.ops)!==JSON.stringify(draft.notes[entry.key].operations||[]))
      changed.push(entry);
    old.delete(entry.key);
  }
  const details=node(parent,"details","","warning");
  node(details,"summary",added.length+" new · "+changed.length+" changed · "+old.size+" removed from this report");
  if(old.size)hint(details,"check the existing report for withdrawn text before confirming your revision.");
  for(const entry of [...added,...changed]){
    node(details,"small",routes[entry.route]);
    node(details,"div",entry.text,"result");
    button(details,"open assessment",()=>reviewPlan.go(entry.key),"link");
  }
}

function audienceWarning(text,target){
  const normalize=s=>typeof s==="string"?s.normalize("NFKC").toLowerCase().replace(/[^\p{L}\p{N}]+/gu," ").trim():"";
  const outgoing=normalize(text);
  if(!outgoing)return false;
  function includes(s){
    if(!s?.trim())return false;
    const phrase=normalize(s);
    return text.includes(s.trim())||phrase.length>=8&&outgoing.includes(phrase);
  }
  for(const plan of [draft,draft.previousPlan]){
    for(const n of Object.values(plan?.notes||{})){
      const audience=n.route==="editor"?"editor":n.route==="private"?"private":"author";
      if((audience!==target||audience==="private")&&(includes(n.text)||includes(n.location)))return true;
    }
  }
  for(const [id,item] of Object.entries(draft.reports)){
    if(id===target)continue;
    for(const value of [item.text,item.disclosure]){
      if(typeof value==="string"&&value.split(/\n+/).some(s=>s.trim().length>=8&&includes(s)))return true;
    }
  }
  return false;
}

// A changed sign, inequality or repeated value deserves a deliberate check.
// These lexical comparisons do not verify statistics or translated meaning.
function numericDifferences(original,proposal){
  const tokens=text=>text.normalize("NFKC").replace(/−/g,"-")
    .match(/(?:[<>≤≥]=?\s*)?[+-]?(?:\d+(?:[.,]\d+)*|[.,]\d+)(?:[eE][+-]?\d+)?(?:\s*%)?/g)||[];
  const totals=new Map();
  for(const [s,delta] of [[original,1],[proposal,-1]]){
    for(const raw of tokens(s)){
      const token=raw.replace(/\s+/g,"");
      totals.set(token,(totals.get(token)||0)+delta);
    }
  }
  const less=[],more=[];
  for(const [key,n] of totals){
    if(n)(n>0?less:more).push(key+(Math.abs(n)>1?" × "+Math.abs(n):""));
  }
  return {less,more};
}
function numberCheck(parent,req,proposal){
  const source=req.mode==="synthesize"?req.assessments.map(n=>n.text).join("\n"):req.text;
  const {less,more}=numericDifferences(source,proposal);
  if(!less.length&&!more.length)return null;
  const callout=node(parent,"div","","warning");
  node(callout,"strong","check changed numbers");
  const show=xs=>xs.slice(0,16).join(", ")+(xs.length>16?" …":"");
  if(less.length)node(callout,"p","missing or less frequent · "+show(less));
  if(more.length)node(callout,"p","new or more frequent · "+show(more));
  hint(callout,"formatting, page references and numbering may also trigger a warning. verify the original values and signs.");
  const label=node(callout,"label"),check=node(label,"input");
  check.type="checkbox";
  label.append(" i checked the numerical differences.");
  return check;
}
