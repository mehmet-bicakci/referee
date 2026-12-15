"use strict";

// Private checks never enter entries(), report text or provider inputs.
// Page text is transient. Only deliberately kept values, notes and pins persist.
const reviewConsistency=(()=>{
  const topics={
    outcomes:["outcomes & time points","registered outcome, measure and timing","reported outcome, measure and timing","which outcomes were added, omitted or reclassified? where is the reason reported?"],
    sample:["sample & exclusions","planned sample and eligibility","reported flow and analysis sample","distinguish recruitment, eligibility, exclusions, missing data and the final denominator."],
    analysis:["analysis plan","prespecified model and decisions","reported model and decisions","compare covariates, contrasts, missing-data handling and exploratory analyses."],
    measure:["measurement","construct, scale and scoring plan","measure actually used","compare score direction, reliability, validity and comparability across groups."],
    numbers:["reported numbers","first value and context","second value and context","compare the same outcome, group, denominator, model and time point. check rounding."],
    claim:["claim & evidence","claim and its scope","evidence and counterevidence","does the design support this inference? consider alternative explanations and uncertainty."],
    critique:["review my criticism","my proposed criticism","specific evidence or counterexample","am i asking for a necessary correction or a preference? identify a proportionate, feasible request."],
    other:["custom comparison","first source","second source","record enough detail to revisit each source."]
  };
  const judgments={
    open:"not checked",follow:"needs follow-up",aligned:"consistent",explained:"difference explained",
    unresolved:"unresolved difference",unclear:"unable to verify",na:"not applicable"
  };
  const limits={title:150,left:6000,right:6000,notes:6000};
  const fields=["topic","status","leftPin","rightPin",...Object.keys(limits)];
  const maxRows=160,maxText=32000,maxMatches=80;
  function valid(list){
    return list===undefined||(Array.isArray(list)&&list.length<=maxRows&&list.every(row=>
      row&&typeof row==="object"&&!Array.isArray(row)&&Object.keys(row).every(k=>fields.includes(k))&&
      typeof row.topic==="string"&&Object.hasOwn(topics,row.topic)&&
      typeof row.status==="string"&&Object.hasOwn(judgments,row.status)&&
      Object.entries(limits).every(([k,n])=>typeof row[k]==="string"&&row[k].length<=n)&&
      ["leftPin","rightPin"].every(k=>row[k]===undefined||validPagePin(row[k]))));
  }
  function privateTexts(){
    if(!valid(draft.consistency)||!draft.consistency?.length)return [];
    // An untouched snapshot of a still-routed author comment is already
    // checked under its audience. Treat edits and withdrawn comments as private.
    const routed=new Set(entries("author").map(n=>n.text));
    return draft.consistency.flatMap(r=>[r.title,r.topic==="critique"&&routed.has(r.left)?"":r.left,r.right,r.notes]);
  }

  // Parse only explicitly labelled candidates. These mechanical bounds checks
  // cannot infer study design, test equivalence, units or inferential validity.
  const decimal=String.raw`[+−-]?(?:\d+(?:[.,]\d+)?|[.,]\d+)(?:[eE][+−-]?\d+)?`;
  function number(s){return Number(s.replaceAll("−","-").replace(",","."))}
  function scan(input){
    const text=input.slice(0,maxText);
    const matches=[];
    const end="(?![\\w]|[.,]\\d|\\s*%)";
    const collect=(pattern,make)=>{
      let count=0;
      for(const m of text.matchAll(pattern)){
        const item=make(m);
        if(!item||m[0].length>160)continue;
        matches.push({...item,offset:m.index,raw:m[0]});
        if(++count>maxMatches)break;
      }
    };
    // Use whole numbers so a rounding tie may go in either direction.
    collect(/(?<![\w/.,−-])(\d{1,12})\s*\/\s*(\d{1,12})\s*\(\s*(\d{1,3}(?:[.,]\d{1,6})?)\s*%\s*\)/g,m=>{
      const a=BigInt(m[1]), b=BigInt(m[2]), [whole,part=""]=m[3].split(/[.,]/);
      const reported=BigInt(whole+part);
      const difference=2n*(a*100n*(10n**BigInt(part.length))-reported*b);
      return {kind:"count and percentage",warning:b===0n||a>b||number(m[3])>100?"check counts and denominator":
        difference>b||difference< -b?"percentage differs from the simple fraction · check weights, denominator and rounding":""};
    });
    collect(/\bn\s*(?:=|:)\s*(\d{1,3}(?:[,\u202f ]\d{3})+|\d+)(?!\w|[.,]\d|\s*%)/gi,
      m=>({kind:"sample size",warning:Number(m[1].replace(/\D/g,""))===0?"check the zero denominator":""}));
    collect(new RegExp("\\bp(?:[ -]?value)?\\s*(<=|>=|=|<|>|≤|≥|≈)\\s*("+decimal+")"+end,"gi"),m=>{
      const p=number(m[2]);
      return {kind:"p value",warning:p<0||p>1?"check the p value or bound outside 0–1":
        p===0&&!/[1-9]/.test(m[2].split(/[eE]/)[0])?"check the zero value or bound and reporting precision":""};
    });
    collect(new RegExp("(?:\\b(OR|RR|HR|IRR|MD|SMD|r|d|beta)|([βρ]))\\s*[=:]\\s*("+decimal+")"+end,"gi"),m=>{
      const v=number(m[3]), label=m[1]||m[2];
      return {kind:"estimate",value:v,warning:/^(OR|RR|HR|IRR)$/i.test(label)&&v<0?"negative ratio · check the scale and label":
        /^(r|ρ)$/i.test(label)&&Math.abs(v)>1?"if a correlation, check its magnitude":""};
    });
    collect(new RegExp("(?:\\d{1,3}(?:[.,]\\d+)?\\s*%\\s*)?\\b(?:CI|confidence interval)\\b(?:\\s*[=:])?(?:\\s*[\\[(])?\\s*("+decimal+")\\s*(?:[,;–—]|\\bto\\b)\\s*("+decimal+")"+end+"(?:\\s*[\\])])?","gi"),
      m=>({kind:"interval",low:number(m[1]),high:number(m[2]),warning:number(m[1])>number(m[2])?"check the order of the interval limits":""}));
    matches.sort((a,b)=>a.offset-b.offset);
    for(let i=1;i<matches.length;i++){
      const left=matches[i-1],right=matches[i];
      if(left.kind!=="estimate"||right.kind!=="interval"||right.warning)continue;
      // Only suggest a comparison for adjacent tokens. The association and
      // interval construction must be checked against the actual source.
      if(/^[\s,;(]{0,12}$/.test(text.slice(left.offset+left.raw.length,right.offset))&&
         (left.value<right.low||left.value>right.high)){
        right.warning="nearby estimate outside these limits · check which estimate, scale and interval method apply";
      }
    }
    return {text,items:matches.slice(0,maxMatches),limited:matches.length>maxMatches||input.length>maxText};
  }

  let pendingRead=null,serial=0;
  function requestPage(control,pinOnly,receive){
    if(pendingRead?.control.isConnected)return notify("a page is already being read.");
    const request="consistency-"+(++serial);
    pendingRead={request,owner:draft,control,receive};
    control.disabled=true;
    notify("reading the current page locally…");
    send("consistency-page",{request,pinOnly});
  }
  function received(data){
    const ticket=pendingRead;
    if(!ticket||data?.request!==ticket.request)return;
    pendingRead=null;
    if(ticket.owner!==draft||!ticket.control.isConnected)return;
    ticket.control.disabled=false;
    if(data.error||!validPagePin(data.pin))return notify(data.error||"the page could not be identified.");
    notify("");
    ticket.receive(data);
  }

  function scanner(box,rows,add,update){
    const controls=line(box);
    const capture=button(controls,"scan current pdf page",()=>{
      output.replaceChildren();
      clear.hidden=true;
      requestPage(capture,false,data=>{
        show(typeof data.text==="string"?data.text:"",data.pin,data.truncated);
      });
    },"primary");
    const clear=button(controls,"clear results",()=>{output.replaceChildren();clear.hidden=true});
    clear.hidden=true;
    const manual=node(box,"details");
    node(manual,"summary","scan pasted text");
    const label=node(manual,"label","temporary text · cleared when leaving checks");
    const input=node(label,"textarea");
    input.rows=3;
    input.placeholder="e.g. 19/45 (40.2%), OR=1.2, 95% CI [1.01, 1.4]";
    fieldControls(manual,label,input,"temporary text");
    button(manual,"scan pasted text",()=>{
      if(pendingRead?.control===capture){
        pendingRead=null;
        capture.disabled=false;
        notify("");
      }
      show(input.value);
    });
    const output=node(box,"div");
    let destination,selected;
    function refresh(){
      if(!destination?.isConnected)return;
      const previous=selected?String(rows.indexOf(selected)):"";
      destination.replaceChildren(new Option("new comparison",""));
      rows.forEach((r,i)=>{
        if(r.topic==="numbers"&&!r.right.trim()&&!r.rightPin){
          destination.add(new Option("second value for #"+(i+1)+" · "+(r.title||r.left).slice(0,42),String(i)));
        }
      });
      destination.value=previous;
      if(destination.selectedIndex<0){destination.selectedIndex=0;selected=null}
    }
    function show(raw,pin,truncated){
      output.replaceChildren();
      clear.hidden=false;
      if(pin)openSource(output,pin);
      const {items,text,limited}=scan(raw);
      if(limited||truncated)node(output,"p","partial results · up to 32,000 characters and 80 matches.","attention");
      if(!items.length){
        hint(output,text.trim()?"no supported patterns found. check the source manually.":"no readable text. try pasting an excerpt or compare manually.");
        return;
      }
      const flagged=items.filter(m=>m.warning).length;
      hint(output,items.length+" candidates · "+flagged+" prompts to inspect. choose keep to save a value and any source pin.");
      destination=select(output,{"":"new comparison"},"","save value to",value=>{
        selected=value===""?null:rows[Number(value)];
      });
      refresh();
      const filter=line(output);
      const warnings=node(filter,"label");
      const only=node(warnings,"input");
      only.type="checkbox";
      warnings.append(" show prompts only");
      warnings.hidden=!flagged;
      only.onchange=()=>[...results.children].forEach((el,i)=>el.hidden=only.checked&&!items[i].warning);
      const results=node(output,"div");
      results.style.maxHeight="320px";
      results.style.overflow="auto";
      for(const m of items){
        const item=node(results,"div","","source-card");
        node(item,"small",m.kind);
        const excerpt=node(item,"p");
        excerpt.append(text.slice(Math.max(0,m.offset-54),m.offset));
        node(excerpt,"mark",m.raw);
        excerpt.append(text.slice(m.offset+m.raw.length,m.offset+m.raw.length+54));
        if(m.warning)node(item,"p",m.warning,"attention");
        const keep=button(item,"keep",()=>{
          const row=destination.value===""?null:rows[Number(destination.value)];
          if(row){
            if(row.right.trim()||row.rightPin)return notify("choose another comparison.");
            row.right=m.raw;
            if(pin)row.rightPin=pin;
            row.status="open";
            update(row);
            notify("second value saved. check the context below.");
          }else{
            const next=add("numbers",{left:m.raw,...(pin?{leftPin:pin}:{})});
            if(!next)return;
            selected=next;
            destination.value=String(rows.indexOf(next));
            notify("first value saved. keep another value to compare it or choose a new comparison.");
          }
        });
        keep.setAttribute("aria-label","keep "+m.raw);
      }
    }
    return refresh;
  }

  function render(){
    const intro=card("consistency checks");
    hint(intro,"private to this draft · no ai or report text. compare a protocol or registration with the manuscript and supplements. record your own judgment for each item.");
    if(!valid(draft.consistency)){
      return hint(intro,"the saved checks have an unfamiliar format. the original data has been preserved.");
    }
    const rows=draft.consistency||[];
    const menu=line(intro);
    const topic=select(menu,Object.fromEntries(Object.entries(topics).map(([k,v])=>[k,v[0]])),"outcomes","new comparison type",()=>{});
    button(menu,"add check",()=>add(topic.value,{},true),"primary");
    const plan=button(intro,"add missing plan checks",()=>{
      const missing=planTopics.filter(t=>!rows.some(r=>r.topic===t));
      if(rows.length+missing.length>maxRows)return notify("remove a check to make room.");
      const additions=missing.map(t=>newRow(t));
      rows.push(...additions);
      update(additions[0],true);
    },"link");
    const planTopics=["outcomes","sample","analysis"];
    hint(intro,"plan checks cover outcomes, sample and exclusions, and analyses. check registration dates and amendments before interpreting differences.");
    const notes=entries("author");
    if(notes.length){
      const audit=node(intro,"details");
      node(audit,"summary","test a comment for the authors");
      hint(audit,"copy a snapshot of an assessment into a private check. later edits to either copy remain separate.");
      const pick=select(audit,Object.fromEntries(notes.map((n,i)=>[i,n.route+" · "+n.text.slice(0,84)])),"0","assessment to examine",()=>{});
      button(audit,"check this comment",()=>{
        const n=notes[Number(pick.value)];
        if(n.text.length>limits.left)return notify("this comment is too long. paste a shorter passage into a new criticism check.");
        const pin=draft.notes[n.key].pagePin;
        const title=n.question.slice(0,limits.title).replace(/[\uD800-\uDBFF]$/,"");
        add("critique",{title,left:n.text,...(validPagePin(pin)?{leftPin:pin}:{})},true);
      });
    }
    const find=card("inspect reported numbers");
    hint(find,"find labelled N, p, estimates, confidence intervals and percentages such as 19/45 (40.2%). extraction may miss or misread values. range prompts do not verify statistics. always check the original page.");
    const refresh=scanner(find,rows,add,update);
    const ledger=card("my comparisons");
    const counters=node(ledger,"p","","hint");
    counters.setAttribute("role","status");
    const statusFilter=select(ledger,{all:"all checks",attention:"needs attention",...judgments},"all","filter by judgment",()=>display());
    const list=node(ledger,"div");
    const needsAttention=r=>["open","follow","unresolved","unclear"].includes(r.status);
    function newRow(topic,values={}){
      return {topic,title:"",left:"",right:"",notes:"",status:"open",...values};
    }
    function add(topic,values={},focus=false){
      if(rows.length>=maxRows){notify("remove a check to make room.");return}
      const next=newRow(topic,values);
      rows.push(next);
      update(next,focus);
      return next;
    }
    function update(row,focus){
      draft.consistency=rows;
      save(true);
      statusFilter.value="all";
      display(row,focus);
      refresh();
    }
    function count(){
      counters.textContent=rows.length+" saved · "+rows.filter(needsAttention).length+" need attention";
      plan.disabled=planTopics.every(t=>rows.some(r=>r.topic===t));
    }
    function display(active,focus){
      list.replaceChildren();
      count();
      const filter=statusFilter.value;
      const matches=rows.filter(r=>filter==="all"||filter===r.status||(filter==="attention"&&needsAttention(r)));
      if(!matches.length)return hint(list,rows.length?"no checks match this filter.":"add a check above or keep a number to start a comparison.");
      hint(list,"changes reopen a check. set your judgment after editing.");
      for(const row of matches){
        const index=rows.indexOf(row)+1;
        const [type,left,right,guide]=topics[row.topic];
        const item=node(list,"details","","checklist");
        const summary=node(item,"summary");
        function caption(){
          const value=row.topic==="numbers"?[row.left,row.right].filter(Boolean).map(s=>s.slice(0,35)).join(" ↔ "):"";
          summary.textContent="#"+index+" · "+(row.title.trim()||value||type)+" · "+judgments[row.status];
        }
        caption();
        // Keep collapsed comparisons lightweight even in a long review.
        function expand(){
          if(!item.open||item.childElementCount>1)return;
          const body=node(item,"div");
          node(body,"strong",type);
          hint(body,guide);
          function edited(){
            row.status=decision.value="open";
            caption();
            count();
            refresh();
          }
          function bind(parent,label,key,height,example=""){
            const el=field(parent,label,row,key,height,example,edited);
            el.maxLength=limits[key];
            return el;
          }
          bind(body,"label","title",0,"e.g. fatigue at week 8");
          const pair=node(body,"div","","panel-compare");
          function source(side,label){
            const panel=node(pair,"section");
            bind(panel,label,side,3);
            const controls=line(panel,"page-pin");
            const key=side+"Pin";
            function pins(){
              controls.replaceChildren();
              if(row[key]){
                openSource(controls,row[key]);
                button(controls,"unpin",()=>{delete row[key];edited();pins();save(true)},"link");
              }else{
                const pin=button(controls,"pin current page",()=>requestPage(pin,true,data=>{
                  row[key]=data.pin;
                  edited();pins();save();
                }));
                pin.setAttribute("aria-label","pin current page · "+label);
              }
            }
            pins();
          }
          source("left",left);
          source("right",right);
          bind(body,"interpretation and next step","notes",3,"what matters, what remains uncertain and what would resolve it?");
          const actions=line(body,"between flow");
          const decision=select(actions,judgments,row.status,"your judgment for check "+index,value=>{
            row.status=value;
            caption();
            count();
            save();
            if(statusFilter.value!=="all")display();
          });
          const remove=button(actions,"remove check",()=>{confirmRow.hidden=false;remove.hidden=true},"link");
          const confirmRow=line(body,"flow");
          confirmRow.hidden=true;
          node(confirmRow,"small","remove this comparison and both source pins?");
          button(confirmRow,"confirm removal",()=>{
            rows.splice(rows.indexOf(row),1);
            update();
          });
          button(confirmRow,"cancel",()=>{confirmRow.hidden=true;remove.hidden=false});
          if(focus&&row===active){
            summary.focus();
            summary.scrollIntoView({block:"center"});
          }
        }
        item.ontoggle=expand;
        if(row===active){item.open=true;expand()}
      }
    }
    display();
  }
  return {render,received,valid,privateTexts,scan};
})();
function consistencyPage(){return reviewConsistency.render()}
function consistencyPDF(data){return reviewConsistency.received(data)}
function validConsistency(value){return reviewConsistency.valid(value)}
function consistencyPrivateTexts(){return reviewConsistency.privateTexts()}
