"use strict";

// Only deliberate confirmations and private follow-up records live in the
// draft. Earlier reports and comparison excerpts belong to the current view.
const revisionTools=(()=>{
  const states={pending:"not checked",resolved:"addressed",partial:"partly addressed",open:"unresolved",unclear:"unable to verify"};
  const pinNames={original:"original",response:"author response",revised:"revision"};
  const record=o=>o&&typeof o==="object"&&!Array.isArray(o);
  const text=(s,n)=>typeof s==="string"&&s.length<=n&&!!s.trim();
  const iso=s=>typeof s==="string"&&Number.isFinite(Date.parse(s))&&new Date(s).toISOString()===s;
  const maxCopy=200000,maxPoint=12000,maxItems=200;
  function valid(d){
    const copies=d?.submittedCopies,points=d?.revisionPoints;
    return !!(record(d) && (copies===undefined || (record(copies)&&Object.entries(copies).every(([k,c])=>
      Object.hasOwn(audiences,k)&&record(c)&&Object.keys(c).length===2&&text(c.text,maxCopy)&&iso(c.confirmedAt)))) &&
      (points===undefined || (Array.isArray(points)&&points.length<=maxItems&&points.every(p=>
        record(p)&&Object.keys(p).length===7&&text(p.point,maxPoint)&&typeof p.assessment==="string"&&
        p.assessment.length<=maxPoint&&typeof p.status==="string"&&Object.hasOwn(states,p.status)&&
        typeof p.sourceKey==="string"&&p.sourceKey.length<=256&&text(p.sourceLabel,400)&&iso(p.confirmedAt)&&
        record(p.pins)&&Object.entries(p.pins).every(([k,pin])=>Object.hasOwn(pinNames,k)&&validPagePin(pin))))));
  }
  function privateTexts(){
    if(!valid(draft))return [];
    return [draft.submittedCopies?.editor?.text,...(draft.revisionPoints||[]).flatMap(p=>[p.point,p.assessment])].filter(Boolean);
  }
  function confirmation(parent,statement,area,limit,title,apply){
    // Let pastes arrive intact. Textarea maxlength would silently cut a long
    // submission before the reviewer could check it against the original.
    const excess=node(parent,"small","this exceeds the "+limit.toLocaleString()+" character limit.","warning");
    excess.hidden=true;
    const label=node(parent,"label");
    const box=node(label,"input");box.type="checkbox";
    label.append(" "+statement);
    const ok=button(parent,title,()=>{
      if(box.checked&&text(area.value,limit))apply(area.value);
    },"primary");
    box.onchange=()=>{ok.disabled=!box.checked||!text(area.value,limit)};
    area.addEventListener("input",()=>{
      excess.hidden=area.value.length<=limit;
      box.checked=false;box.onchange();
    });
    box.onchange();
  }
  function scratch(parent,title,rows){
    const area=node(node(parent,"label",title),"textarea");
    area.rows=rows;
    area.spellcheck=false;
    area.setAttribute("autocomplete","off");
    area.setAttribute("aria-label",title);
    cleanup(line(parent),area,title);
    return area;
  }
  function removeControl(parent,title,action){
    const row=line(parent,"flow");
    const initial=()=>{row.replaceChildren();button(row,title,()=>{
      row.replaceChildren();
      node(row,"small","remove from this draft? earlier checkpoints and backups may retain a copy.");
      button(row,"confirm removal",action);
      button(row,"cancel",initial,"link");
    },"link")};
    initial();
  }
  function copy(parent,target,finalText){
    if(!valid(draft)||!Object.hasOwn(audiences,target))return;
    const panel=node(parent,"details","","flow");
    const paint=()=>{
      panel.replaceChildren();
      const saved=draft.submittedCopies?.[target],name=audiences[target];
      node(panel,"summary",saved?"submitted copy · "+name:"keep a submitted copy · optional");
      if(saved){
        hint(panel,"confirmed by you on "+new Date(saved.confirmedAt).toLocaleString()+". editing the report leaves this copy unchanged.");
        node(panel,"div",saved.text,"result");
        removeControl(panel,"remove submitted copy",()=>{
          delete draft.submittedCopies[target];
          if(!Object.keys(draft.submittedCopies).length)delete draft.submittedCopies;
          save();paint();
        });
        return;
      }
      hint(panel,"keep the exact wording you submitted to the journal only if retention is allowed. this saves a local copy with the draft and its backups. it does not submit anything or change the round status.");
      const usePreview=button(panel,"load final copy for checking",()=>{
        if(!draft.reports[target].text?.trim()||stale(draft.reports[target]))
          return notify("update the report first, or paste the text you submitted.");
        const value=finalText();
        if(value.length>maxCopy)return notify("this copy exceeds the 200,000 character limit.");
        area.value=value;
        area.dispatchEvent(new Event("input"));
      });
      const area=scratch(panel,"exact submitted text · "+name,6);
      area.placeholder="paste the final wording, including any edits in the portal";
      area.addEventListener("input",()=>{usePreview.disabled=!!area.value});
      confirmation(panel,"i verified this exact text was submitted as "+name+".",area,maxCopy,"keep confirmed copy",value=>{
        (draft.submittedCopies??={})[target]={text:value,confirmedAt:new Date().toISOString()};
        save();paint();
      });
    };
    paint();
  }

  // Bind each async reply to a single live control. Changing the audience,
  // editing a comparison, removing a point or leaving this view invalidates it.
  let serial=0;
  function request(el,type,params,accept){
    const id="rev-"+(++serial);
    el.dataset.revRequest=id;
    el.revReply=(channel,payload)=>{if(channel===type&&payload.request===id&&el.dataset.revRequest===id){
      delete el.dataset.revRequest;
      delete el.revReply;
      accept(payload);
    }};
    send(type,{...params,request:id});
  }
  function reply(channel,payload){
    if(typeof payload?.request!=="string"||!/^rev-\d+$/.test(payload.request))return false;
    for(const el of main.querySelectorAll("[data-rev-request]"))
      if(el.dataset.revRequest===payload.request)el.revReply(channel,payload);
    return true;
  }
  function earlier(parent,add){
    const rounds=context.earlierRounds||[];
    let reopen;
    if(rounds.length){
      const picks=line(parent),result=node(parent,"div","","flow");
      function clear(){
        result.replaceChildren();
        delete result.dataset.revRequest;
        delete result.revReply;
      }
      const round=select(picks,Object.fromEntries(rounds.map(r=>[r.key,r.label])),rounds[0].key,"earlier round",clear);
      const target=select(picks,audiences,"author","earlier report audience",clear);
      function load(point){
        clear();
        hint(result,"reading earlier draft locally…");
        const key=round.value,audience=target.value,sourceLabel=round.selectedOptions[0].text;
        request(result,"earlier-round",{key,audience},data=>{
          result.replaceChildren();
          if(data.key!==key||data.audience!==audience)return hint(result,"the round or audience did not match.");
          if(data.error)return hint(result,data.error);
          if(point&&(data.confirmedAt!==point.confirmedAt||typeof data.submittedText!=="string"||!data.submittedText.includes(point.point)))
            return hint(result,"the confirmed source copy is missing or changed. the tracked wording has been preserved.");
          if(text(data.submittedText,maxCopy)&&iso(data.confirmedAt)){
            const label=node(result,"label","submitted copy · "+audiences[audience]+" · confirmed "+new Date(data.confirmedAt).toLocaleString());
            const area=node(label,"textarea");area.readOnly=true;area.rows=7;area.value=data.submittedText;
            if(point){
              const start=area.value.indexOf(point.point);
              area.focus();
              area.setSelectionRange(start,start+point.point.length);
              if(area.value.lastIndexOf(point.point)!==start)hint(result,"this wording appears more than once. showing the first match.");
            }
            if(audience==="author"){
              hint(result,"select the words of one point to follow up privately in this round.");
              button(result,"track selected point",()=>{
                const point=area.value.slice(area.selectionStart,area.selectionEnd);
                add(point,key,sourceLabel,data.confirmedAt);
              });
            }
          } else hint(result,"no confirmed copy for this audience. a saved draft alone cannot show what you submitted.");
          const last=node(result,"details","","flow");
          node(last,"summary","last saved draft · read only");
          if(data.text)node(last,"div",data.text,"result");
          else hint(last,"no report text saved for this audience.");
          last.open=!data.submittedText;
        });
      }
      button(picks,"view earlier report",()=>load());
      reopen=point=>{
        round.value=point.sourceKey;target.value="author";
        parent.scrollIntoView({block:"center"});
        load(point);
      };
    } else hint(parent,"no linked earlier round. you can still compare documents or enter an earlier point yourself.");
    const manual=node(parent,"details","","flow");
    node(manual,"summary","enter a submitted point manually");
    hint(manual,"use your own verified copy when the previous round has no submission record.");
    const area=scratch(manual,"point submitted to the authors",3);
    confirmation(manual,"i verified this wording against my earlier submission to the authors.",area,maxPoint,"track verified point",value=>{
      if(add(value,"","manual entry",new Date().toISOString())){
        area.value="";
        area.dispatchEvent(new Event("input"));
      }
    });
    return reopen;
  }

  // Token LCS preserves punctuation, signs and numbers. Bound the matrix on
  // long PDF pages. A coarse changed block is preferable to a partial diff.
  function differences(before,after){
    const tokens=s=>s.normalize("NFC").match(/[\p{L}\p{M}]+|\p{N}+|[^\s]/gu)||[];
    const a=tokens(before),b=tokens(after);
    let first=0,lastA=a.length,lastB=b.length;
    while(first<lastA&&first<lastB&&a[first]===b[first])first++;
    while(first<lastA&&first<lastB&&a[lastA-1]===b[lastB-1]){lastA--;lastB--}
    const removed=new Set(),added=new Set();
    const m=lastA-first,n=lastB-first,coarse=m*n>1500000;
    let i=0,j=0;
    if(m&&n&&!coarse){
      const w=n+1,table=new Uint16Array((m+1)*w);
      for(let x=m-1;x>=0;x--)for(let y=n-1;y>=0;y--){
        const k=x*w+y;
        table[k]=a[x+first]===b[y+first]?1+table[k+w+1]:Math.max(table[k+w],table[k+1]);
      }
      while(i<m&&j<n){
        if(a[first+i]===b[first+j]){i++;j++}
        else if(table[(i+1)*w+j]>=table[i*w+j+1])removed.add(first+i++);
        else added.add(first+j++);
      }
    }
    while(i<m)removed.add(first+i++);
    while(j<n)added.add(first+j++);
    return {removed,added,coarse};
  }
  function highlight(parent,source,changes,tag){
    const tools=line(parent);
    const out=node(parent,"div","","result");
    let offset=0,index=0,start=-1;
    const value=source.normalize("NFC");
    function flush(end){
      if(start<0)return;
      out.append(value.slice(offset,start));
      const mark=node(out,tag,value.slice(start,end));
      mark.style.background=tag==="ins"?"var(--soft)":"light-dark(#fce2d4,#652f23)";
      mark.style.color=tag==="ins"?"var(--accent)":"var(--warn)";
      offset=end;start=-1;
    }
    let end=0;
    for(const m of value.matchAll(/[\p{L}\p{M}]+|\p{N}+|[^\s]/gu)){
      if(changes.has(index++)){if(start<0)start=m.index}
      else flush(end);
      end=m.index+m[0].length;
    }
    flush(end);
    out.append(value.slice(offset));
    const marks=out.querySelectorAll(tag);
    if(!marks.length)return;
    let active=-1;
    const jump=button(tools,tag==="ins"?"find addition":"find deletion",()=>{
      if(active>=0)marks[active].style.outline="";
      active=(active+1)%marks.length;
      const current=marks[active];
      current.style.outline="2px solid currentColor";
      out.scrollTop+=current.getBoundingClientRect().top-out.getBoundingClientRect().top-32;
      jump.textContent=(tag==="ins"?"addition ":"deletion ")+(active+1)+" of "+marks.length+(marks.length>1?" · next":"");
    },"link");
  }
  function columns(parent){
    const grid=node(parent,"div","","panel-compare");
    grid.style.gridTemplateColumns="repeat(2,minmax(0,1fr))";
    return grid;
  }
  function compare(parent){
    const panel=node(parent,"details");
    node(panel,"summary","compare original and revised passages");
    hint(panel,"open each page in the reader or paste short passages. excerpts clear when you leave this view. check pdf extraction and layout against the pages.");
    const grid=columns(panel);
    const sides=["original","revision"].map(name=>{
      const slot=node(grid,"div");
      const area=scratch(slot,name+" passage",6);
      area.placeholder="paste a passage or read the current page";
      area.style.minWidth="0";
      const source=node(slot,"div");
      const capture=button(slot,"read page as "+name,()=>{
        capture.disabled=true;
        source.replaceChildren();
        hint(source,"reading page locally…");
        request(slot,"revision-page",{},data=>{
          source.replaceChildren();
          if(data.error||!validPagePin(data.pin)||!text(data.text,32000)){
            capture.disabled=false;
            return hint(source,data.error||"no readable page text. paste a passage instead.");
          }
          area.value=data.text;
          area.dispatchEvent(new Event("input"));
          openSource(source,data.pin);
          if(data.truncated)node(source,"p","page truncated · compare a shorter passage","warning");
        });
      });
      area.addEventListener("input",()=>{
        delete slot.dataset.revRequest;
        delete slot.revReply;
        source.replaceChildren();
        capture.disabled=!!area.value;
        results.replaceChildren();
      });
      return area;
    });
    button(panel,"highlight changes",()=>{
      const [old,next]=sides.map(el=>el.value);
      if(!text(old,32000)||!text(next,32000))return notify("enter two passages, each up to 32,000 characters.");
      results.replaceChildren();
      const {removed,added,coarse}=differences(old,next);
      if(!removed.size&&!added.size)return hint(results,"no wording changes found. check layout and whitespace separately.");
      hint(results,coarse?"large change · showing the full changed region. shorten both passages for finer detail.":"deletions are struck through and additions underlined. check whitespace separately.");
      const split=columns(results);
      for(const [name,value,changes,tag] of [["original",old,removed,"del"],["revision",next,added,"ins"]]){
        const side=node(split,"div");
        node(side,"h3",name);
        highlight(side,value,changes,tag);
      }
    },"primary");
    const results=node(panel,"div","","flow");
    results.setAttribute("aria-live","polite");
  }

  function tracker(parent,reopen){
    const head=line(parent,"between");
    const total=node(head,"small");
    const list=node(parent,"div");
    const filter=select(head,{all:"all points",follow:"needs follow-up",resolved:"addressed"},"all","filter points",refresh);
    function refresh(){
      const points=draft.revisionPoints||[];
      const done=points.filter(p=>p.status==="resolved").length;
      total.textContent=points.length?done+" of "+points.length+" addressed · "+(points.length-done)+" to revisit":"no points tracked yet";
      for(const row of list.children)row.hidden=filter.value!=="all"&&((filter.value==="resolved")!==(row.item.status==="resolved"));
    }
    function render(p){
      const row=node(list,"details","","checklist");
      row.item=p;
      const title=node(row,"summary");
      const titleText=()=>{title.textContent=states[p.status]+" · "+p.point.slice(0,90)+(p.point.length>90?"…":"")};
      titleText();
      node(row,"small",p.sourceLabel+" · confirmed "+new Date(p.confirmedAt).toLocaleString());
      node(row,"div",p.point,"result");
      if(p.sourceKey&&context.earlierRounds?.some(r=>r.key===p.sourceKey))
        button(row,"show point in submitted copy",()=>reopen(p),"link");
      for(const [key,name] of Object.entries(pinNames)){
        const controls=line(row,"page-pin");
        const update=pin=>{
          if(pin)p.pins[key]=pin;
          else delete p.pins[key];
          if(p.status!=="pending")notify("source changed · reassess this point.");
          p.status=status.value="pending";titleText();refresh();paint();save();
        };
        function paint(){
          controls.replaceChildren();
          if(p.pins[key]){
            node(controls,"small",name);
            openSource(controls,p.pins[key]);
            button(controls,"unpin "+name,()=>update(null),"link");
          }else button(controls,"pin "+name+" page",()=>{
            request(controls,"capture-pin",{},data=>{
              if(data.error||!validPagePin(data.pin))return notify(data.error||"page unavailable.");
              update(data.pin);
            });
          });
        }
        paint();
      }
      const area=field(row,"private assessment",p,"assessment",3,"what changed? check the response against the revised text and note what remains.");
      area.maxLength=maxPoint;
      const status=select(row,states,p.status,"resolution",value=>{
        p.status=value;titleText();refresh();save();
      });
      removeControl(row,"remove point",()=>{
        draft.revisionPoints=draft.revisionPoints.filter(x=>x!==p);
        row.remove();refresh();save();
      });
      return row;
    }
    for(const p of draft.revisionPoints||[])render(p);
    refresh();
    return (value,sourceKey,sourceLabel,confirmedAt)=>{
      if(!text(value,maxPoint)){notify("select one point of up to 12,000 characters.");return false}
      const point=value.trim();
      const points=draft.revisionPoints??=[];
      const existing=[...list.children].find(r=>r.item.sourceKey===sourceKey&&r.item.point===point);
      if(!existing&&points.length>=maxItems){notify("this round already has 200 tracked points.");return false}
      let row=existing;
      if(!existing){
        const p={point,sourceKey,sourceLabel,confirmedAt,status:"pending",assessment:"",pins:{}};
        points.push(p);row=render(p);save();
      }
      filter.value="all";refresh();
      row.open=true;
      row.scrollIntoView({block:"center"});
      notify(existing?"already tracked in this round.":"added for private follow-up.");
      return !existing;
    };
  }
  function page(){
    if(!valid(draft))return hint(card("revisions"),"invalid revision records. restore a valid backup to use this view.");
    const source=card("earlier rounds");
    hint(source,"earlier reports are read only. select only the points you may retain in this draft and its backups."+
      (context.protected?"":" draft encryption is off for this round."));
    compare(card());
    const board=card("revision tracker");
    hint(board,"open a point and pin the displayed pages. assessments and statuses stay private and never enter reports automatically.");
    const reopen=earlier(source,(...args)=>add(...args));
    const add=tracker(board,reopen);
  }
  return {valid,privateTexts,copy,page,reply};
})();
function validRevisionData(d){return revisionTools.valid(d)}
function revisionPrivateTexts(){return revisionTools.privateTexts()}
function recordSubmittedCopy(parent,target,finalText){revisionTools.copy(parent,target,finalText)}
function revisionsPage(){revisionTools.page()}
function revisionEarlierResult(data){return revisionTools.reply("earlier-round",data)}
function revisionPageResult(data){return revisionTools.reply("revision-page",data)}
function revisionPinResult(data){return revisionTools.reply("capture-pin",data)}
