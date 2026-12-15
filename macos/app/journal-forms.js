"use strict";
// Per-round journal answers stay in the local draft. Templates use a separate,
// strict schema. No journal login, submission, page scraping or AI calls.
const journalFormUI=(()=>{
  const views=new WeakMap();
  const targets={unassigned:"set audience first",author:"authors",editor:"editor only"};
  const units={characters:"characters",words:"words"};
  const schema="referee-journal-1";
  const maxFields=100;
  const exact=(obj,keys)=>obj && typeof obj==="object"&&!Array.isArray(obj)&&
    Object.keys(obj).length===keys.length&&keys.every(k=>Object.hasOwn(obj,k));
  const short=(value,max)=>typeof value==="string"&&value.trim().length>0&&value.length<=max;
  function definition({prompt,target,required,choices,limit,unit}){
    return {prompt,target,required,choices,limit,unit};
  }
  function validField(f,blank){
    const keys=["prompt","target","required","choices","limit","unit"];
    if(!blank)keys.push("answer","sources");
    if(!exact(f,keys)||!short(f.prompt,3000)||typeof f.target!=="string"||!Object.hasOwn(targets,f.target)||
       typeof f.required!=="boolean"||!Array.isArray(f.choices)||f.choices.length>50||
       f.choices.length===1||new Set(f.choices).size!==f.choices.length||
       !f.choices.every(c=>short(c,300)&&!/[\r\n]/.test(c)&&c===c.trim())||
       !Number.isSafeInteger(f.limit)||f.limit<0||f.limit>1000000||
       typeof f.unit!=="string"||!Object.hasOwn(units,f.unit))return false;
    if(blank)return true;
    return typeof f.answer==="string"&&Array.isArray(f.sources)&&
      (f.target!=="unassigned"||(!f.answer&&!f.sources.length))&&
      (!f.choices.length||(!f.sources.length&&(!f.answer||f.choices.includes(f.answer))))&&
      f.sources.every(s=>exact(s,["key","version"])&&typeof s.key==="string"&&
        (s.key==="report"||s.key.includes("|"))&&typeof s.version==="string")&&
      new Set(f.sources.map(s=>s.key)).size===f.sources.length&&
      (!f.sources.some(s=>s.key==="report")||f.sources.length===1);
  }
  function valid(form){
    return form===undefined||(exact(form,["fields"])&&Array.isArray(form.fields)&&
      form.fields.length<=maxFields&&form.fields.every(f=>validField(f,false)));
  }
  function blankField(prompt,target="unassigned"){
    return {prompt,target,required:true,choices:[],limit:0,unit:"characters",answer:"",sources:[]};
  }
  function template(form){
    return JSON.stringify({schema,fields:form.fields.map(definition)},null,2);
  }
  function parse(text,target){
    text=text.trim();
    if(!text)return [];
    if(/^(?:\{|\[\s*[\[\{"])/.test(text)){
      let data;
      try{data=JSON.parse(text)}catch{return []}
      if(!exact(data,["schema","fields"])||data.schema!==schema||!Array.isArray(data.fields)||
         data.fields.length>maxFields||!data.fields.every(f=>validField(f,true)))return [];
      return data.fields.map(f=>({...definition(f),answer:"",sources:[]}));
    }
    const fields=text.split(/\r\n?|\n/).map(x=>x.trim()).filter(Boolean).map(x=>blankField(x,target));
    return valid({fields})?fields:[];
  }
  function privateTexts(){
    return (valid(draft?.journalForm)?draft?.journalForm?.fields||[]:[])
      .filter(f=>f.target!=="author"&&f.answer.trim()).map(f=>f.answer);
  }
  // Source keys are resolved only against visible assessments for this
  // destination. An outdated report can never supply an answer.
  function available(target){
    const result=new Map(), item=draft.reports[target];
    if(item?.text?.trim()&&item.basedOn===snapshot(target)){
      const footer=[disclosureText(item),item.append!==false?item.disclosure?.trim():""].filter(Boolean).join("\n\n");
      result.set("report",{label:"current report",text:item.text.trim(),footer,
        version:JSON.stringify([target,item.text,footer,item.basedOn])});
    }
    for(const n of entries(target)){
      const ops=operations(draft.notes[n.key]);
      result.set(n.key,{label:routes[n.route]+" · "+n.question,text:n.text.trim(),
        assisted:!!ops.length,version:JSON.stringify([n.text,n.route,n.location,ops])});
    }
    return result;
  }
  function status(f,options){
    const changed=f.sources.some(s=>options.get(s.key)?.version!==s.version);
    const footer=f.sources[0]?.key==="report"?options.get("report")?.footer:"";
    const text=f.answer.trim()?[f.answer.trim(),footer].filter(Boolean).join("\n\n"):"";
    const count=f.unit==="characters"?Array.from(text).length:!text?0:
      typeof Intl.Segmenter==="function"?Array.from(new Intl.Segmenter(undefined,{granularity:"word"}).segment(text)).filter(s=>s.isWordLike).length:
      text.split(/\s+/).length;
    return {text,changed,count,footer,over:!!f.limit&&count>f.limit};
  }
  function promptDialog(title,commitLabel,onAccept){
    const dialog=node(document.body,"dialog");
    node(dialog,"h2",title);
    const body=node(dialog,"div");
    const error=node(dialog,"p","","warning");
    error.setAttribute("role","alert");
    const close=()=>{dialog.close();dialog.remove()};
    const original=draft;
    dialog.oncancel=e=>{e.preventDefault();close()};
    const buttons=line(dialog,"flow");
    button(buttons,"cancel",close);
    button(buttons,commitLabel,()=>{
      if(draft!==original||page!=="forms"){close();return}
      const why=onAccept();
      if(why){error.textContent=why;return}
      close();save(true);draw();
    },"primary");
    return {body,show:()=>dialog.showModal()};
  }
  function localInput(box,title,value,rows,locked=false){
    const el=node(node(box,"label",title),rows?"textarea":"input");
    el.value=value;
    if(rows)el.rows=rows;
    el.disabled=locked;
    if(!locked)cleanup(box,el,title);
    return el;
  }
  function editField(f){
    const locked=!!(f.answer||f.sources.length);
    const modal=promptDialog("journal field","apply changes",()=>{
      const next={...f,prompt:prompt.value.trim(),required:required.checked,target:target.value,
        choices:choices.value.split(/\r\n?|\n/).map(x=>x.trim()).filter(Boolean),
        unit:unit.value,limit:Number(limit.value)};
      if(!short(next.prompt,3000))return "enter a prompt of up to 3,000 characters.";
      if(!/^\d*$/.test(limit.value)||next.limit>1000000)return "use a whole number up to 1,000,000 or leave the limit empty.";
      if(locked&&(next.target!==f.target||JSON.stringify(next.choices)!==JSON.stringify(f.choices)))
        return "clear the answer and its sources before changing audience or choices.";
      if(!validField(next,false))return "enter 2–50 distinct choices of up to 300 characters each, or leave choices blank.";
      Object.assign(f,next);
    });
    const prompt=localInput(modal.body,"journal prompt",f.prompt,2);
    const target=select(node(modal.body,"label","visible to "),targets,f.target,"visible to",()=>{});
    const label=node(modal.body,"label");
    const required=node(label,"input");required.type="checkbox";required.checked=f.required;label.append(" required");
    const options=line(modal.body);
    const limit=node(node(options,"label","maximum"),"input");
    limit.value=f.limit||"";limit.inputMode="numeric";limit.placeholder="no limit";
    const unit=select(options,units,f.unit,"limit unit",()=>{});
    const choices=localInput(modal.body,"single choice · one option per line, blank for free text",f.choices.join("\n"),3,locked);
    const presets=line(modal.body);
    if(locked){
      target.disabled=true;
      hint(modal.body,"clear the answer and its sources before changing visibility or response type.");
    } else {
      for(const [name,value] of [["yes / no / n.a.","Yes\nNo\nNot applicable"],["rating 1–5","1\n2\n3\n4\n5"]])
        button(presets,name,()=>{choices.value=value;choices.dispatchEvent(new Event("input"))},"link");
    }
    modal.show();
  }
  function importFields(form){
    const modal=promptDialog("add journal prompts","add to form",()=>{
      const fields=parse(input.value,target.value);
      if(!fields.length)return "enter one prompt per line, or paste a valid blank Referee template. template answers and extra properties are refused.";
      if(form.fields.length+fields.length>maxFields)return "up to 100 fields fit in one form.";
      form.fields.push(...fields);
    });
    const input=localInput(modal.body,"one prompt per line or a blank template","",6);
    input.placeholder="Comments to the authors\nAre the methods appropriate?";
    hint(modal.body,"paste prompts only. omit names, identifiers and answers. a blank template keeps its own visibility settings. check each against the current journal.");
    const target=select(node(modal.body,"label","new lines visible to "),targets,"unassigned","new lines visible to",()=>{});
    modal.show();
  }
  function confirmChange(f,why,label,change){
    const modal=promptDialog(why,label,change);
    node(modal.body,"p",f.prompt);
    hint(modal.body,"the current answer and its links will be removed from this draft. existing saved versions may retain them.");
    modal.show();
  }
  function copyTemplate(form){
    const text=template(form);
    checkReport("copy blank template for reuse · check prompts and choices for confidential details",text,()=>{
      if(draft.journalForm!==form||page!=="forms"||template(form)!==text)return notify("the form changed. check again.");
      send("export",{format:"copy",audience:"author",text});
    },"author",true);
  }
  function setup(form){
    const box=card("form setup");
    hint(box,"add the journal’s prompts in portal order. assign each audience before writing. reusable templates include prompts, choices and limits only.");
    const buttons=line(box);
    button(buttons,"add prompts or paste template",()=>importFields(form),"primary");
    if(form.fields.length)button(buttons,"copy blank template",()=>copyTemplate(form));
    form.fields.forEach((f,i)=>{
      const row=node(box,"div","","checklist");
      node(row,"strong",(i+1)+". "+f.prompt);
      node(row,"small",[targets[f.target],f.required?"required":"optional",
        f.choices.length?f.choices.length+" choices":"text",f.limit?f.limit+" "+f.unit:"",
        f.answer.trim()?"answered":""].filter(Boolean).join(" · "),"wide").style.display="block";
      const tools=line(row);
      const target=select(tools,targets,f.target,"audience for field "+(i+1),value=>{
        if(f.answer||f.sources.length)return;
        f.target=value;save();draw();
      });
      target.disabled=!!(f.answer||f.sources.length);
      button(tools,"edit field",()=>editField(f));
      for(const [name,delta] of [["move up",-1],["move down",1]]){
        const j=i+delta;
        button(tools,name,()=>{
          if(!form.fields[j])return;
          [form.fields[i],form.fields[j]]=[form.fields[j],form.fields[i]];save();draw();
        },"link").disabled=!form.fields[j];
      }
      button(tools,"remove",()=>confirmChange(f,"remove this field?","remove field",()=>{
        form.fields.splice(i,1);
      }),"link");
    });
  }
  function sourcePicker(box,f,options){
    const eligible=[...options].filter(([key])=>!f.sources.some(s=>s.key===key)&&
      (key!=="report"||(!f.sources.length&&!f.answer.trim())));
    if(!eligible.length||f.sources.some(s=>s.key==="report"))return;
    const tools=node(box,"details","","sources");
    node(tools,"summary","insert from "+audiences[f.target]);
    const preview=node(tools,"div","","result");
    const choices=select(tools,Object.fromEntries(eligible.map(([k,o])=>[k,o.label])),
      eligible[0][0],"approved source",show);
    tools.insertBefore(choices,preview);
    function show(){
      const src=options.get(choices.value);
      preview.textContent=[src.text,src.footer].filter(Boolean).join("\n\n");
    }
    show();
    button(tools,"approve and insert",()=>{
      const key=choices.value,src=options.get(key);
      if(Sessions.pending()||!src||available(f.target).get(key)?.version!==src.version)return notify("the source changed. reopen forms.");
      if(key==="report"&&(f.sources.length||f.answer.trim()))return notify("insert a report in an empty field.");
      f.sources.push({key,version:src.version});
      f.answer=[f.answer.trim(),src.text].filter(Boolean).join("\n\n");
      save(true);draw();
    });
  }
  function answer(form,f,index,options,update){
    const box=card((index+1)+". "+f.prompt);
    node(box,"small",targets[f.target]+" · "+(f.required?"required":"optional"));
    const current=status(f,options);
    if(current.changed){
      node(box,"p","a source changed or left this audience. copying is blocked. clear this answer and reselect current sources.","attention");
      const old=node(box,"details");
      node(old,"summary","inspect prior answer privately");
      old.ontoggle=()=>{
        old.querySelector(".result")?.remove();
        if(old.open)node(old,"div",f.answer,"result");
      };
    }else if(!f.choices.length){
      sourcePicker(box,f,options);
      if(f.sources.length)hint(box,"inserted · "+f.sources.map(s=>options.get(s.key).label).join(" / "));
      if(f.sources.some(s=>options.get(s.key).assisted))
        hint(box,"this answer uses AI-assisted assessments. include the appropriate disclosure in the journal’s designated field.");
    }
    if(f.choices.length){
      const choices={"none":"choose an answer"};
      f.choices.forEach((s,i)=>choices["value"+i]=s);
      select(box,choices,f.answer?"value"+f.choices.indexOf(f.answer):"none","answer to "+f.prompt,value=>{
        f.answer=value==="none"?"":f.choices[Number(value.slice(5))];save();refresh();
      }).className="wide";
    }else if(!current.changed)field(box,"your answer",f,"answer",5,"write the response as it should appear in the portal",()=>refresh());
    if(current.footer&&!current.changed){
      hint(box,"included with the report");
      node(box,"div",current.footer,"result");
    }
    const counter=node(box,"small");
    const buttons=line(box,"flow");
    function inspect(copy){
      const {text,over,changed}=status(f,available(f.target));
      if(!text||changed||(copy&&over))return notify("check the answer, source links and limit.");
      const binding=JSON.stringify(f),target=f.target;
      checkReport((copy?"copy answer only":"preview answer")+" · "+f.prompt,text,copy?()=>{
        if(Sessions.pending()||draft.journalForm!==form||page!=="forms"||!form.fields.includes(f)||binding!==JSON.stringify(f)||
          status(f,available(target)).changed)return notify("the answer or source changed. check again.");
        send("export",{format:"copy",audience:target,text});
      }:null,target,true);
    }
    const copy=button(buttons,"check and copy",()=>inspect(true),"primary");
    const preview=button(buttons,"preview",()=>inspect(false),"link");
    button(buttons,"edit field",()=>editField(f),"link");
    if(f.sources.length)button(buttons,"clear answer and sources",()=>confirmChange(f,"clear this response?","clear response",()=>{
      f.answer="";f.sources=[];
    }),"link");
    function refresh(){
      const {text,changed,count,over}=status(f,options);
      counter.textContent=changed?"source review required":count+(f.limit?" / "+f.limit:"")+" "+f.unit+
        (over?" · over limit":!text&&f.required?" · required":"");
      counter.className=over?"warning":"";
      preview.disabled=changed||!text;
      copy.disabled=preview.disabled||over;
      update(index,changed||over||(!text&&f.required),box);
    }
    refresh();
  }
  function render(){
    const head=card("journal form");
    if(!valid(draft.journalForm)){
      hint(head,"this saved form could not be read. export a backup before restoring an earlier version.");
      return;
    }
    const form=draft.journalForm??={fields:[]};
    const modes={setup:"set up fields"};
    for(const key of ["author","editor"]){
      const n=form.fields.filter(f=>f.target===key).length;
      if(n)modes[key]=targets[key]+" · "+n;
    }
    const view=Object.hasOwn(modes,views.get(form))?views.get(form):"setup";
    const tabs=line(head);
    for(const [key,name] of Object.entries(modes)){
      const b=button(tabs,name,()=>{views.set(form,key);draw();window.scrollTo(0,0)},key===view?"primary":"");
      b.setAttribute("aria-pressed",String(key===view));
    }
    const count=form.fields.filter(f=>f.target==="unassigned").length;
    hint(head,(count?count+" awaiting audience. ":"")+"local preparation only. check the portal’s visibility and limits before pasting each answer. nothing is submitted.");
    if(view==="setup")return setup(form);
    if(Sessions.pending()){
      node(head,"p","resolve your saved interview answers before preparing journal responses.","attention");
      button(head,"review saved answers",()=>openPage("review"));
      return;
    }
    const options=available(view);
    if(draft.reports[view]?.text?.trim()&&!options.has("report"))
      hint(head,"the report is unavailable. check the current outline and revise or assemble it in report.");
    const progress=line(head,"between");
    const summary=node(progress,"strong");
    const blockers=new Map();
    const jump=button(progress,"first issue",()=>{
      const i=Math.min(...blockers.keys());
      const box=blockers.get(i);
      if(!box)return;
      box.tabIndex=-1;
      box.style.scrollMarginTop=(document.querySelector("header").offsetHeight+12)+"px";
      box.scrollIntoView({block:"start"});
      (box.querySelector("textarea,select.wide")||box).focus({preventScroll:true});
    },"link");
    function update(index,blocked,box){
      if(blocked)blockers.set(index,box);
      else blockers.delete(index);
      summary.textContent=blockers.size?
        blockers.size+" field"+(blockers.size===1?" needs":"s need")+" attention · "+targets[view]:
        "required fields filled · "+targets[view];
      jump.hidden=!blockers.size;
    }
    form.fields.forEach((f,index)=>{if(f.target===view)answer(form,f,index,options,update)});
  }
  return {render,valid,privateTexts};
})();
function journalForms(){journalFormUI.render()}
function journalFormValid(value){return journalFormUI.valid(value)}
function journalPrivateTexts(){return journalFormUI.privateTexts()}
