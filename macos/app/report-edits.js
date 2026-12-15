"use strict";

// All suggestions stay in the review dialog until accepted. The only persisted
// objects are the usual report, its prior wording and its outline binding.
const ReportEdits = (() => {
  const block = value => (value.location.trim() ? value.location.trim()+" — " : "")+value.text.trim();
  const split = text => text ? text.split(/(\r?\n(?:[ \t]*\r?\n)+)/) : [];
  function paragraphs(text) {
    const parts=split(text), output=[];
    for(let i=0;i<parts.length;i+=2) output.push({prefix:parts[i-1]||"",body:parts[i]});
    return output;
  }
  function assemble(parts) {
    return parts.filter(Boolean).map(({prefix,body},i)=>(i ? prefix||"\n\n" : "")+body).join("");
  }
  function textBox(parent,text,label) {
    const box=node(parent,"textarea");
    box.value=text;
    box.rows=4;
    box.setAttribute("aria-label",label);
    cleanup(line(parent),box,label);
    return box;
  }
  // Preserve the longest ordered run of identical blocks or words. Always
  // bound the table before allocating it, including for pasted reports.
  function matches(a,b,key) {
    const m=a.length,n=b.length;
    const dp=Array.from({length:m+1},()=>new Uint16Array(n+1));
    for(let i=m-1;i>=0;i--)for(let j=n-1;j>=0;j--)
      dp[i][j]=key(a[i])===key(b[j]) ? 1+dp[i+1][j+1] : Math.max(dp[i+1][j],dp[i][j+1]);
    const anchors=[];
    let i=0,j=0;
    while(i<m&&j<n){
      if(key(a[i])===key(b[j]))anchors.push([i++,j++]);
      else if(dp[i+1][j]>=dp[i][j+1])i++;
      else j++;
    }
    return anchors;
  }
  function showDiff(card,oldText,newText) {
    const words=text=>text?.match(/[\p{L}\p{M}\p{N}]+|\s+|[^\s]/gu)||[];
    const a=words(oldText),b=words(newText);
    const anchors=a.length+b.length<900 && a.length*b.length<120000 ? matches(a,b,w=>w) : [];
    for(const [side,label,text,parts] of [[0,"original",oldText,a],[1,"proposal",newText,b]]) {
      if(text===undefined)continue;
      node(card,"small",label);
      const box=node(card,"div","","result");
      if(!anchors.length){box.textContent=text;continue}
      const same=new Set(anchors.map(pair=>pair[side]));
      let mark=null;
      for(const [i,w] of parts.entries()) {
        if(same.has(i)){box.append(w);mark=null}
        else{
          if(!mark){
            mark=node(box,side?"ins":"del");
            mark.style.cssText=side?"color:var(--accent);font-weight:600":"color:var(--warn)";
          }
          mark.append(w);
        }
      }
    }
  }
  function compare(oldText,newText) {
    // Match unchanged paragraphs before pairing replacements. This prevents an
    // insertion from shifting every subsequent paragraph by one.
    if(oldText.length+newText.length>150000)return null;
    const a=paragraphs(oldText), b=paragraphs(newText), m=a.length,n=b.length;
    if(m+n>600 || m*n>80000)return null;
    let x=0,y=0;
    const rows=[];
    function pairUntil(endA,endB){
      while(x<endA||y<endB) rows.push({before:x<endA?a[x++]:null,after:y<endB?b[y++]:null});
    }
    for(const [i,j] of matches(a,b,p=>p.body)){
      pairUntil(i,j);
      rows.push({before:a[i],after:b[j],same:true});
      x=i+1;y=j+1;
    }
    pairUntil(m,n);
    return rows;
  }

  function proposal(dialog,req,data,accept,initial,setConfirmation) {
    const result=dialog.querySelector(".proposed-text");
    const rows=compare(req.text,data.output);
    if(!result || !rows || !rows.some(r=>!r.same))return;
    const list=document.createElement("details");
    result.before(list);
    node(list,"summary","review paragraph changes · "+rows.filter(r=>!r.same).length);
    hint(list,"choose the wording to keep for each paragraph. read the combined report below before accepting.");
    const warning=document.createElement("div");
    result.after(warning);
    let confirmation=initial;
    function valid(){
      return data.output.trim() && data.output!==req.text && (!confirmation||confirmation.checked);
    }
    function check(){accept.disabled=!valid()}
    function refresh(){
      data.output=assemble(rows.map(r=>r.choice==="keep"?r.before:r.choice==="edit"?r.custom:r.after));
      data.reusesOriginal=rows.some(r=>r.before&&(r.same||r.choice==="keep"||r.choice==="edit"));
      result.textContent=data.output||"no paragraphs selected";
      // A blend can introduce a number change even when both complete versions
      // have identical numbers. Never reuse an earlier confirmation.
      confirmation?.closest(".attention")?.remove();
      confirmation=numericReview(warning,req,data.output);
      setConfirmation(confirmation);
      if(confirmation)confirmation.onchange=check;
      check();
    }
    accept.addEventListener("click",event=>{
      if(!valid())event.stopImmediatePropagation();
    },true);
    for(const row of rows) {
      if(row.same)continue;
      const card=node(list,"section","","paragraph-change");
      const before=row.before?.body,after=row.after?.body;
      node(card,"h3",!row.before?"added paragraph":!row.after?"removed paragraph":"changed paragraph");
      showDiff(card,before,after);
      const controls=line(card,"flow");
      const choice=select(controls,{use:row.after?"use proposal":"remove paragraph",
        keep:row.before?"keep original":"omit addition",edit:"edit wording"},"use","paragraph decision",value=>{
        row.choice=value; area.hidden=value!=="edit"; refresh();
      });
      const area=node(card,"div");
      area.hidden=true;
      row.custom={...(row.after||row.before)};
      const editor=textBox(area,row.custom.body,"paragraph wording");
      editor.addEventListener("input",()=>{row.custom.body=editor.value;refresh()});
      choice.className="wide";
    }
    data.reusesOriginal=rows.some(r=>r.same);
    check();
  }

  // Remove only complete numbered assessments under known outline headings.
  // Never show withdrawn text in the comparison. If it was already edited,
  // the overlap check below may require manual cleanup before reconciling.
  function omitRemoved(parts,previous){
    if(!previous.size)return parts;
    const withdrawn=new Set([...previous.values()].map(([n])=>block(n)));
    let heading="",carry="",expected=1,number=1;
    const output=[];
    for(const part of parts){
      const match=part.body.match(/^((?:Strengths|Major comments|Minor comments|Confidential comments to the editor)\r?\n)?(\d+)\. ([\s\S]*)$/);
      if(match?.[1]){
        heading=carry=match[1];
        number=expected=1;
      }
      if(!match || !heading || Number(match[2])!==expected){
        heading=carry="";
        output.push(part);
        continue;
      }
      expected++;
      if(withdrawn.has(match[3]))continue;
      output.push({...part,body:carry+number+++". "+match[3]});
      carry="";
    }
    return output;
  }

  function changed(parent,item,target) {
    if(!Object.hasOwn(audiences,target))return;
    const session=draft,stamp=snapshot(target),base=item.basedOn;
    let previous;
    try{
      previous=new Map(JSON.parse(base).map(pair=>{
        const n=pair[0];
        if(!n.key || typeof n.location!=="string" || typeof n.text!=="string")throw Error();
        return [n.key,pair];
      }));
    }catch{return}
    const changes=[];
    for(const pair of JSON.parse(stamp)){
      const current=pair[0],old=previous.get(current.key);
      previous.delete(current.key);
      if(JSON.stringify(old)!==JSON.stringify(pair))changes.push({current,old:old?.[0]});
    }
    // Never reveal the contents of removed / reassigned notes, including an
    // exact copy still embedded in a previously assembled report.
    const normalize=s=>s.normalize("NFKC").toLowerCase().replace(/\s+/g," ").trim();
    function restricted(text) {
      const t=normalize(text);
      if(audienceOverlap(text,target))return true;
      for(const [n] of previous.values())if(n.text.trim()&&t.includes(normalize(n.text)))return true;
      for(const n of Object.values(draft.notes)){
        if(n.route==="private" || (n.route==="editor")!==(target==="editor")){
          if(n.text?.trim()&&t.includes(normalize(n.text)))return true;
        }
      }
      return false;
    }
    const current=()=>session===draft && target===audience && draft.reports[target]===item &&
      item.basedOn===base && snapshot(target)===stamp;
    const message=node(parent,"p","","warning");
    message.hidden=true;
    button(parent,"review changes one by one",()=>{
      if(!current())return draw();
      message.hidden=false;
      if(Sessions.pending()){
        message.textContent="review the saved interview answers before reconciling.";
        return;
      }
      const original=item.text||"";
      const before=paragraphs(original),parts=omitRemoved(before,previous);
      const omitted=before.length-parts.length;
      if(!changes.length&&!assemble(parts).trim()){
        message.textContent="no paragraphs remain after removing withdrawn assessments. clear the report below or write a new one.";
        return;
      }
      if(restricted(assemble(parts))){
        message.textContent="check the report below for withdrawn or confidential wording. remove it or reassemble before comparing.";
        return;
      }
      message.hidden=true;
      const dialog=node(document.body,"dialog","","report-changes");
      const close=()=>{dialog.close();dialog.remove()};
      dialog.oncancel=e=>{e.preventDefault();close()};
      node(dialog,"h2","reconcile "+audiences[target]);
      hint(dialog,"choose how to handle each change. only paragraphs you select will be replaced. review headings and numbering in the combined report.");
      if(previous.size)node(dialog,"p",previous.size+" no longer included. "+(omitted?
        omitted+" matching paragraphs omitted from the preview. the previous report will remain in local version history. ":"")+
        "check that related wording is gone, including any paraphrases.","attention");
      const decisions=[];
      const list=node(dialog,"div");
      const status=node(dialog,"p","","hint");
      status.setAttribute("role","status");
      node(dialog,"h3","combined report");
      const preview=node(dialog,"div","","result");
      const label=node(dialog,"label"),confirm=node(label,"input");
      confirm.type="checkbox";
      label.append(" i checked this report against my current assessments and the selected audience.");
      const controls=line(dialog,"flow");
      button(controls,"cancel",close);
      let merged,ok=false;
      const apply=button(controls,"save reviewed report",()=>{
        if(!ok||!confirm.checked || !dialog.open)return;
        if(!current() || Sessions.pending() || item.text!==original){
          close();draw();notify("the report or its assessments changed. check the current report again.");return;
        }
        if(restricted(merged)){
          status.textContent="the combined report may contain withdrawn or confidential wording. check the selected paragraphs.";
          confirm.checked=false;apply.disabled=true;status.scrollIntoView({block:"center"});return;
        }
        if(original!==merged) {
          if(omitted){
            delete item.original; delete item.originalOperations; delete item.originalBasedOn;
          }else{
            item.original=original;
            item.originalOperations=operations(item);
            item.originalBasedOn=base;
          }
          item.text=merged;
          const used=decisions.filter(d=>d.action!=="keep").flatMap(d=>operations(draft.notes[d.key]));
          item.operations=[...new Set([...operations(item),...used])];
        }
        item.basedOn=stamp;
        neutralizeDisclosure(item);
        save(true);close();draw();
      },"primary");
      confirm.onchange=()=>{apply.disabled=!ok||!confirm.checked};
      function refresh(){
        const result=parts.slice(),used=new Set();
        let duplicate=false,empty=false,done=0;
        for(const d of decisions) {
          if(!d.action)continue;
          done++;
          if(d.action==="keep")continue;
          const word=d.action==="edit"?d.editor.value:d.word;
          if(!word.trim())empty=true;
          if(d.index<0)result.push({prefix:"\n\n",body:word});
          else {
            if(used.has(d.index))duplicate=true;
            used.add(d.index);
            const part=parts[d.index];
            result[d.index]={...part,body:d.prefix+word};
          }
        }
        merged=assemble(result);
        preview.textContent=merged;
        const problem=duplicate?"two changes target the same paragraph. combine them in one edit or choose another paragraph.":
          empty?"enter wording or keep the current report.":!merged.trim()?"a report cannot be empty.":"";
        status.textContent=problem||done+" of "+decisions.length+" changes reviewed";
        ok=!problem && done===decisions.length;
        confirm.checked=false;confirm.disabled=!ok;apply.disabled=true;
      }
      const positions={"-1":"append at the end"};
      parts.forEach(({body},i)=>{positions[i]="paragraph "+(i+1)+" · "+body.replace(/\s+/g," ").slice(0,55)});
      for(const {current:n,old} of changes){
        const card=node(list,"section","","assessment-change");
        node(card,"small",(old?"changed":"added")+" · "+routes[n.route]);
        node(card,"h3",n.question);
        node(card,"div",block(n),"result");
        // Preserve numbering and headings only on an unambiguous exact match.
        const matches=[];
        if(old && old.route===n.route)parts.forEach(({body},index)=>{
          const text=block(old);
          if(!body.endsWith(text))return;
          const prefix=body.slice(0,body.length-text.length);
          if(/^(?:(?:Strengths|Major comments|Minor comments|Confidential comments to the editor)\r?\n)?(?:\d+\. )?$/.test(prefix))
            matches.push({index,prefix});
        });
        const d={key:n.key,action:"",word:block(n),index:-1,prefix:""};
        decisions.push(d);
        if(matches.length===1)Object.assign(d,matches[0]);
        else hint(card,"no unique match. append a paragraph or choose the paragraph to replace.");
        const edits=new Map();
        const location=select(card,positions,String(d.index),"report position",v=>{
          d.index=Number(v);
          d.prefix=matches.find(m=>m.index===d.index)?.prefix||"";
          d.action=choice.value="";
          d.editor.value=edits.get(d.index)??initial();
          d.editor.dispatchEvent(new Event("input"));
          update();
        });
        location.className="wide";
        const source=node(card,"div","","result");
        const choice=select(line(card,"flow"),{"":"choose an action",keep:"keep report as written",use:"use assessment",edit:"edit paragraph"},"","review decision",v=>{
          d.action=v;update();
        });
        const area=node(card,"div");
        const initial=()=>d.index<0?d.word:parts[d.index].body.slice(d.prefix.length);
        d.editor=textBox(area,initial(),"reviewed paragraph");
        d.editor.addEventListener("input",()=>{edits.set(d.index,d.editor.value);refresh()});
        function update(){
          source.hidden=d.index<0;
          source.textContent=parts[d.index]?.body||"";
          area.hidden=d.action!=="edit";
          refresh();
        }
        source.hidden=d.index<0;
        source.textContent=parts[d.index]?.body||"";
        area.hidden=true;
      }
      refresh();dialog.showModal();
    });
  }
  return {changed,proposal};
})();
