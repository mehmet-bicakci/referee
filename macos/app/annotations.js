"use strict";
// Paper coordinates and reviewer observations are deliberately separate from
// manuscript text and from report notes. Selections never include OCR output.
const Clips=(()=>{
  let position=null,serial=0,bookmarkToken="";
  function geometry(c){
    return c&&Object.keys(c).length===3&&validPagePin(c.pin)&&["text","area"].includes(c.kind)&&
      Array.isArray(c.rects)&&c.rects.length>0&&c.rects.length<=(c.kind==="area"?1:128)&&
      c.rects.every(r=>Array.isArray(r)&&r.length===4&&r.every(x=>Number.isFinite(x)&&x>=0&&x<=1)&&
        r[2]>0&&r[3]>0&&r[0]+r[2]<=1.000000001&&r[1]+r[3]<=1.000000001);
  }
  function valid(d){
    if(d.readingPlace!==undefined&&!validPagePin(d.readingPlace))return false;
    const clips=d.clips===undefined?[]:d.clips;
    if(!Array.isArray(clips)||clips.length>1500)return false;
    const ids=new Set();
    for(const c of clips){
      if(!c||Object.keys(c).length!==3||typeof c.id!=="string"||!/^clip-[a-z0-9-]{1,60}$/.test(c.id)||
        ids.has(c.id)||!geometry(c.capture)||typeof c.comment!=="string")return false;
      ids.add(c.id);
    }
    return [d,d.previousPlan].filter(Boolean).every(p=>Object.values(p.notes||{}).every(n=>
      n.clipIDs===undefined||Array.isArray(n.clipIDs)&&n.clipIDs.length<=1500&&
      n.clipIDs.every(id=>ids.has(id))&&new Set(n.clipIDs).size===n.clipIDs.length));
  }
  function start(){
    position=null;bookmarkToken="";
    if(draft.appearance?.resume&&validPagePin(draft.readingPlace))send("open-pin",{pin:draft.readingPlace});
  }
  function moved(pin){
    if(!draft||!validPagePin(pin))return;
    position=pin;
    const label=byId("reading-position");
    if(label)label.textContent=pageLabel(pin);
  }
  function remember(){
    if(draft.appearance?.resume&&position)draft.readingPlace=position;
  }
  function resume(parent){
    if(!validPagePin(draft.readingPlace))return;
    const pin=draft.readingPlace;
    button(parent,"return to p. "+pin.page,()=>send("open-pin",{pin}),"link").title=pageLabel(pin);
  }
  function linked(note){
    const ids=new Set(note?.clipIDs||[]);
    return (draft.clips||[]).filter(c=>ids.has(c.id));
  }
  function proof(note){
    return linked(note).map(c=>[c.id,c.capture.kind,pinID(c.capture.pin),c.capture.rects]);
  }
  function label(c){
    return (c.capture.kind==="area"?"area":"passage")+" · "+pageLabel(c.capture.pin);
  }
  function open(parent,c){
    button(parent,label(c),()=>send("open-capture",{capture:c.capture}),"chip page-link");
  }
  function unlink(n,c){
    n.clipIDs=n.clipIDs.filter(id=>id!==c.id);
    if(!n.clipIDs.length)delete n.clipIDs;
    delete n.evidenceChecked;
  }
  function links(parent,n,key){
    const all=linked(n);if(!all.length)return;
    const panel=node(parent,"details");
    node(panel,"summary","linked selections · "+all.length);
    for(const c of all){
      const row=line(panel,"flow");open(row,c);
      if(!key)continue;
      if(c.comment)node(panel,"div",c.comment,"result");
      button(row,"detach",()=>{unlink(n,c);save();draw();notify("selection kept in reading. page pins are managed separately.");},"link");
    }
  }
  function attach(c,key){
    if(!key||!guidedQuestions().some(q=>q.key===key)||!draft.clips.includes(c))return false;
    const n=draft.notes[key]||={route:"private"};
    const ids=n.clipIDs||=[];
    if(ids.includes(c.id))return true;
    const pins=sourcePins(n),pin=c.capture.pin;
    if(!pins.some(s=>pinID(s.pin)===pinID(pin))){
      if(pins.length>=12){notify("this assessment already has 12 pages. the selection stays in reading.");return false;}
      if(!pins.length)n.pagePin=pin;
      else (n.otherPins||=[]).push({pin,relation:"reference"});
    }
    ids.push(c.id);delete n.evidenceChecked;draft.lastQuestion=key;
    return true;
  }
  function chooser(parent,initial=""){
    const values={"":"keep in reading only"};
    for(const [i,q] of guidedQuestions().entries())values[q.key]=(i+1)+" · "+q.ask;
    const target=select(parent,values,Object.hasOwn(values,initial)?initial:"","link to assessment",()=>{});
    target.className="wide";return target;
  }
  function receive(capture){
    if(!draft||!geometry(capture))return notify("the selection could not be verified. try a smaller area on one page.");
    const clips=draft.clips||=[];
    if(clips.length>=1500)return notify("this round already holds 1,500 selections.");
    let id;
    do{id="clip-"+Date.now().toString(36)+"-"+(++serial).toString(36)}while(clips.some(c=>c.id===id));
    const c={id,capture,comment:""};
    clips.unshift(c);save();
    if(document.querySelector("dialog[open]"))return notify("selection saved privately in reading.");
    const dialog=node(document.body,"dialog");
    node(dialog,"h2","selection saved in reading");
    hint(dialog,label(c));
    const fieldEl=field(dialog,"private observation",c,"comment",3,"what caught your attention?");
    hint(dialog,"link the location to a question. this observation stays separate from the assessment and report.");
    const target=chooser(dialog,page==="review"?Sessions.focused()||draft.lastQuestion:"");
    const actions=line(dialog,"flow");
    function close(link){
      const key=link&&target.value;
      const ok=key&&attach(c,key);
      dialog.close();dialog.remove();
      if(ok)save();
      if(page==="reading"||page==="review"&&ok)draw();
      if(ok)notify("selection linked. your assessment text and audience are unchanged.");
    }
    button(actions,"done",()=>close(true),"primary");
    button(actions,"keep unlinked",()=>close(false),"link");
    dialog.oncancel=e=>{e.preventDefault();close(false)};
    dialog.showModal();fieldEl.focus();
  }
  function pageView(){
    const box=card("reading");
    hint(box,"select text in the manuscript and choose pin selection. use pin area for a figure or table, or scan page for on-device text recognition.");
    const currentPage=node(box,"small",position?pageLabel(position):"open a pdf and save a place to return to.");
    currentPage.id="reading-position";
    const tools=line(box,"flow");
    button(tools,"save my place",()=>{bookmarkToken="bookmark-"+(++serial);send("capture-pin",{request:bookmarkToken})});
    resume(tools);
    const info=node(box,"details","","flow");
    node(info,"summary","privacy and timing");
    hint(info,"saved selections use coordinates and a pdf fingerprint. the source pdf remains unchanged. observations stay private in this draft and its backups.");
    Sessions.clock(info);
    const clips=draft.clips||[];
    const head=line(box,"between flow");node(head,"strong","selections · "+clips.length);
    if(!clips.length)return;
    const filter=node(box,"input");filter.type="search";filter.placeholder="find an observation or source";
    filter.setAttribute("aria-label",filter.placeholder);
    const body=node(main,"div");
    const active=guidedQuestions();
    function paint(){
      body.replaceChildren();
      const query=filter.value.toLocaleLowerCase().trim();
      const matches=clips.filter(c=>[label(c),c.comment].join(" ").toLocaleLowerCase().includes(query));
      if(!matches.length)return hint(body,"no matching selections.");
      for(const c of matches){
        const row=node(body,"section","","clip");
        open(row,c);
        field(row,"private observation",c,"comment",2,"add an observation");
        for(const q of active.filter(q=>draft.notes[q.key]?.clipIDs?.includes(c.id))){
          const linkedRow=line(row,"between");
          button(linkedRow,q.ask,()=>Sessions.focus(q.key),"link");
          button(linkedRow,"detach",()=>{unlink(draft.notes[q.key],c);save();paint();},"link");
        }
        const panel=node(row,"details");
        node(panel,"summary","link or remove selection");
        let target;
        const actions=line(panel,"flow");
        panel.ontoggle=()=>{
          if(panel.open&&!target){
            target=chooser(panel);panel.insertBefore(target,actions);
          }
        };
        button(actions,"link",()=>{
          if(!target?.value)return notify("choose a question first.");
          if(attach(c,target.value)){save();paint();notify("location linked to the assessment.");}
        });
        button(actions,"remove selection",()=>{
          const confirm=line(panel,"flow");
          hint(confirm,"remove this selection and observation from both plans? separate page pins stay in place.");
          button(confirm,"confirm removal",()=>{
            for(const plan of [draft,draft.previousPlan].filter(Boolean)){
              for(const n of Object.values(plan.notes))if(n.clipIDs?.includes(c.id))unlink(n,c);
            }
            draft.clips=clips.filter(other=>other!==c);save(true);draw();
          });
          button(confirm,"cancel",()=>confirm.remove());
        },"link");
      }
    }
    filter.oninput=paint;paint();
  }
  function bookmark(data){
    if(!bookmarkToken||data.request!==bookmarkToken)return false;
    bookmarkToken="";
    if(page!=="reading")return true;
    if(!validPagePin(data.pin)){notify(data.error||"open a readable pdf first.");return true;}
    position=draft.readingPlace=data.pin;save();draw();notify("saved your reading position.");return true;
  }
  return {start,moved,remember,resume,pins:n=>linked(n).map(c=>c.capture.pin),page:pageView,links,proof,receive,valid,bookmark};
})();
function receiveCapture(capture){Clips.receive(capture)}
function readingPositionChanged(pin){Clips.moved(pin)}
