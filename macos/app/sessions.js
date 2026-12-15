"use strict";
// Per-review preferences and navigation. No provider, network or global storage.
const Sessions=(()=>{
  let single="", tools=false, lastMode="", meterLabel=null, started=0, timer=0, elapsed=0;
  const states={normal:"assessment",clear:"no concern",follow:"needs follow-up",na:"not applicable"};
  const sizes={small:"compact",regular:"standard",large:"large",larger:"extra large"};
  const palettes={auto:"follow mac",light:"light",dark:"dark",sepia:"warm paper"};
  const preferences=()=>draft.appearance||{};
  function valid(d){
    const pref=d.appearance;
    if(pref!==undefined){
      if(!pref||typeof pref!=="object"||Array.isArray(pref))return false;
      if(Object.keys(pref).some(k=>!["theme","size","roomy","resume","paperSide"].includes(k)))return false;
      if(pref.theme!==undefined&&!Object.hasOwn(palettes,pref.theme))return false;
      if(pref.paperSide!==undefined&&!["left","right"].includes(pref.paperSide))return false;
      if(pref.size!==undefined&&!Object.hasOwn(sizes,pref.size))return false;
      if(["roomy","resume"].some(k=>pref[k]!==undefined&&typeof pref[k]!=="boolean"))return false;
    }
    return (d.reviewSeconds===undefined || Number.isSafeInteger(d.reviewSeconds)&&d.reviewSeconds>=0&&d.reviewSeconds<=1e9) &&
      [d,d.previousPlan].filter(Boolean).every(p=>Object.values(p.notes||{}).every(n=>
        n.status===undefined||Object.hasOwn(states,n.status)&&!(n.status==="na"&&n.route!=="private")));
  }
  function apply(){
    const pref=preferences(),root=document.documentElement;
    root.dataset.theme=pref.theme||"auto";
    root.style.setProperty("--reading-size",({small:13,regular:14,large:16,larger:18}[pref.size]||14)+"px");
    root.style.setProperty("--leading",pref.roomy?"1.85":"1.53");
  }
  function start(){
    single="";tools=false;lastMode="";meterLabel=null;
    clearInterval(timer);started=timer=elapsed=0;
    apply();Clips.start();
    if(preferences().resume&&guidedQuestions().some(q=>q.key===draft.lastQuestion)){
      single=draft.lastQuestion;moduleID=single.split("|")[0];
    }
  }
  function time(){
    const total=(draft.reviewSeconds||0)+elapsed+(started?Math.floor((performance.now()-started)/1000):0);
    return Math.floor(total/3600)+"h "+String(Math.floor(total/60)%60).padStart(2,"0")+"m "+String(total%60).padStart(2,"0")+"s";
  }
  function tick(){
    const label=byId("round-clock");
    if(label)label.textContent=(started?"timing · ":"recorded · ")+time();
  }
  function stop(){
    if(!started)return;
    elapsed+=Math.floor((performance.now()-started)/1000);started=0;
    clearInterval(timer);timer=0;
    draft.reviewSeconds=Math.min(1e9,(draft.reviewSeconds||0)+elapsed);elapsed=0;
    tick();save();
  }
  function clock(parent){
    const row=line(parent,"between");
    node(row,"small").id="round-clock";tick();
    const toggle=button(row,started?"stop and save time":"start timer",()=>{
      if(started){stop();toggle.textContent="start timer";}
      else {started=performance.now();timer=setInterval(tick,1000);toggle.textContent="stop and save time";tick();}
    },"link");
    hint(parent,"time stays in this round. stop the timer to save the interval before closing the window.");
  }
  let navState=null;
  function navigate(){
    apply();meterLabel=null;
    const nav=byId("nav"),extra=byId("tools");
    const primary=tabs.slice(0,3);
    const mode=page==="forms"?"report":primary.includes(page)?page:"review";
    if(mode!==lastMode){lastMode=mode;send("layout",{mode,paperSide:preferences().paperSide||"left"});}
    if(!navState || !navState.more.isConnected){
      nav.replaceChildren();extra.replaceChildren();
      const links=new Map();
      for(const tab of tabs){
        const b=button(primary.includes(tab)?nav:extra,tab,()=>{tools=false;openPage(tab,true)});
        links.set(tab,b);
        if(primary.includes(tab))b.title="⌥ "+(primary.indexOf(tab)+1);
      }
      const more=button(nav,"tools",()=>{
        tools=!tools;toggleTools();
        if(tools)extra.querySelector("button")?.focus({preventScroll:true});
      });
      more.title="evidence, checks, revisions, forms, assistance and settings";
      more.setAttribute("aria-controls","tools");more.className="tools-toggle";
      const full=button(nav,"⛶",()=>send("fullscreen"));
      full.title="toggle full screen";full.setAttribute("aria-label",full.title);
      navState={links,more,extra};
    }
    for(const [tab,b] of navState.links){
      if(tab===page)b.setAttribute("aria-current","page");
      else b.removeAttribute("aria-current");
    }
    navState.more.textContent=primary.includes(page)?"tools":page;
    if(!primary.includes(page))navState.more.setAttribute("aria-current","page");
    else navState.more.removeAttribute("aria-current");
    toggleTools();
  }
  function toggleTools(){
    if(!navState)return;
    navState.extra.hidden=!tools;
    navState.more.setAttribute("aria-expanded",String(tools));
  }
  function done(n){return n?.status==="clear"||n?.status==="na"||!!n?.text?.trim()&&n.status!=="follow";}
  function caption(n){return n?.status&&n.status!=="normal"?states[n.status]:n?.text?.trim()?routes[n.route]:"unanswered";}
  function status(parent,note,route,changed){
    const selector=select(parent,states,note.status||"normal","review status",v=>{
      if(v==="na"&&note.route!=="private"){
        selector.value=note.status||"normal";
        return notify("change the assessment to a private note first. not applicable entries are excluded from reports.");
      }
      note.status=v;route.disabled=v==="na";changed();save();
    });
    selector.title="review status";route.disabled=note.status==="na";
  }
  function focus(key){
    const list=guidedQuestions();
    key=key||list.find(q=>q.key===draft.lastQuestion)?.key||list.find(q=>!done(draft.notes[q.key]))?.key||list[0]?.key;
    if(!key||!list.some(q=>q.key===key)){single="";return openPage("review");}
    single=key;resetNavigation();moduleID=key.split("|")[0];
    if(draft.lastQuestion!==key){draft.lastQuestion=key;save();}
    openPage("review");
  }
  function step(direction){
    const list=guidedQuestions(),i=list.findIndex(q=>q.key===(single||draft.lastQuestion));
    const q=list[i<0?0:i+direction];if(q)focus(q.key);
  }
  function plan(parent){
    const list=guidedQuestions(),i=list.findIndex(q=>q.key===single);
    if(i<0)single="";
    const controls=line(parent,"between focus-controls");
    if(!single){
      button(controls,"focus on one question",()=>focus(),"primary").disabled=!list.length;
      Clips.resume(controls);
      return parent;
    }
    button(controls,"previous",()=>step(-1)).disabled=!i;
    meterLabel=node(controls,"small",(i+1)+" / "+list.length);
    button(controls,"next",()=>step(1),"primary").disabled=i+1===list.length;
    button(controls,"full plan",()=>{const key=single;single="";jumpQuestion(key)},"link");
    const expanded=node(parent,"details","","flow");expanded.open=!!questionQuery||questionFilter!=="all";
    node(expanded,"summary","navigate or edit the plan");Clips.resume(expanded);
    return expanded;
  }
  function meter(all,answered){
    if(meterLabel)meterLabel.title=answered+" reviewed across "+all.length+" questions";
  }
  function visible(questions,m){return single?questions.filter(q=>m.id+"|"+q.ask===single):questions;}
  function outstanding(){
    const active=new Set(guidedQuestions().map(q=>q.key));
    return Object.entries(draft.guidedAnswers||{}).filter(([k,a])=>active.has(k)&&(a.text?.trim()||a.location?.trim()));
  }
  function pending(){return outstanding().length>0;}
  function conflicts(parent){
    const list=outstanding();if(!list.length)return;
    const panel=node(parent,"details","","attention");panel.open=true;
    node(panel,"summary","saved interview answers to reconcile · "+list.length);
    hint(panel,"older interviews kept a second answer. choose which text to keep for each question. hidden questions return here when restored. a replacement or combination starts private.");
    for(const [key,a] of list){
      const box=node(panel,"details"),q=guidedQuestions().find(q=>q.key===key);
      node(box,"summary",q.ask);
      const current=draft.notes[key]||{route:"private"};
      const show=(title,n)=>{
        node(box,"small",title+" · "+routes[n.route]);
        node(box,"div",[n.location,n.text].filter(Boolean).join("\n")||"empty","result");
      };
      show("assessment",current);show("interview",a);
      const before=JSON.stringify(current),actions=line(box,"flow");
      function finish(mode){
        if(busy)return notify("finish the current request first.");
        if(before!==JSON.stringify(draft.notes[key]||{route:"private"})||draft.guidedAnswers[key]!==a){
          draw();return notify("the assessment changed. review both copies again.");
        }
        if(mode!=="keep"){
          const combine=k=>[...new Set([...(mode==="merge"?[current[k]]:[]),a[k]].filter(Boolean))].join(k==="text"?"\n\n":" · ");
          const n={...current,route:"private",text:combine("text"),location:combine("location"),status:"normal"};
          for(const k of ["evidenceChecked","original","originalOperations","originalRoute"])delete n[k];
          if(mode!=="merge")delete n.operations;
          draft.notes[key]=n;
        }
        delete draft.guidedAnswers[key];draft.lastQuestion=key;save(true);draw();
        notify(mode==="keep"?"current assessment kept.":"saved privately. check the evidence and choose an audience in review.");
      }
      button(actions,"keep assessment",()=>finish("keep"));
      button(actions,"use interview privately",()=>finish("replace"));
      if(current.text||current.location)button(actions,"combine privately",()=>finish("merge"));
    }
  }
  function settings(){
    const parent=card("workspace"),prefs=draft.appearance||={};
    const row=line(parent);
    select(row,palettes,prefs.theme||"auto","panel appearance",v=>{prefs.theme=v;apply();save()});
    select(row,sizes,prefs.size||"regular","reading size",v=>{prefs.size=v;apply();save()});
    select(row,{left:"paper on the left",right:"paper on the right"},prefs.paperSide||"left","manuscript position",v=>{
      prefs.paperSide=v;
      send("layout",{mode:lastMode,paperSide:v});
      save();
    });
    check(parent,"more space between lines",prefs,"roomy",apply);
    check(parent,"reopen my last question in focus mode and return to the saved pdf page",prefs,"resume");
    hint(parent,"these settings stay in this review round. choose the paper position and drag the divider to adjust either pane.");
    const short=node(parent,"details");node(short,"summary","keyboard shortcuts in the review pane");
    hint(short,"⌥ 1 reading · ⌥ 2 review · ⌥ 3 report · ⌥ ↑ previous question · ⌥ ↓ next question · ⌥ 0 full screen. arrow shortcuts pause inside text fields.");
    const summary=node(parent,"details");node(summary,"summary","my progress and time");
    for(const m of window.methods.filter(activeDesign)){
      const notes=questionsFor(m).map(q=>m.id+"|"+q.ask).filter(k=>!draft.hidden[k]).map(k=>draft.notes[k]);
      node(summary,"p",m.label+" · "+notes.filter(done).length+" / "+notes.length+" reviewed · "+notes.filter(n=>n?.status==="follow").length+" follow-up");
    }
    clock(summary);
  }
  window.addEventListener("keydown",ev=>{
    if(!draft||document.querySelector("dialog[open]"))return;
    if(ev.key==="Escape"&&tools&&navState&&(navState.extra.contains(ev.target)||ev.target===navState.more)){
      ev.preventDefault();tools=false;toggleTools();navState.more.focus();return;
    }
    if(!ev.altKey||ev.metaKey||ev.ctrlKey||ev.shiftKey||ev.repeat)return;
    if(["Digit1","Digit2","Digit3"].includes(ev.code)){ev.preventDefault();tools=false;openPage(tabs[Number(ev.code.slice(-1))-1],true);}
    else if(ev.code==="Digit0"){ev.preventDefault();send("fullscreen");}
    else if(page==="review"&&["ArrowUp","ArrowDown"].includes(ev.code)&&!ev.target.closest?.("input,textarea,select,[contenteditable]")){
      ev.preventDefault();step(ev.code==="ArrowDown"?1:-1);
    }
  });
  return {start,navigate,plan,meter,done,caption,status,focus,focused:()=>single,visible,
    jump:key=>{if(single)single=key},reset:()=>{single=""},afterRemoval:()=>{single="";focus()},
    conflicts,pending,settings,valid,clock};
})();
