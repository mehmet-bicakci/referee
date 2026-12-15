(()=>{
  let count=0;
  try{
    function assert(value,what){if(!value)throw Error(what); count++}
    const buttonNamed=(parent,name)=>[...parent.querySelectorAll("button")].find(b=>b.textContent===name);
    function choose(el,value){el.value=value;el.dispatchEvent(new Event("change"))}
    function write(el,value){el.value=value;el.dispatchEvent(new Event("input"))}
    const dialog=()=>document.querySelector("dialog.report-changes");
    const decide=(d,v,i=0)=>choose(d.querySelectorAll('select[aria-label="review decision"]')[i],v);
    const saveButton=d=>buttonNamed(d,"save reviewed report");
    const tick=d=>d.querySelector('input[type="checkbox"]').click();
    start({title:"fictional example",meta:"synthetic",draft:{},history:[],provider:"off"});
    const [a,b,c]=guidedQuestions().map(q=>q.key);
    const item=draft.reports.author;
    draft.notes[a]={text:"Original concern.",route:"major",location:"p. 7"};
    draft.notes[b]={text:"A precise recommendation.",route:"minor"};
    draft.notes[c]={text:"Hidden caution.",route:"editor"};
    item.basedOn=snapshot();
    const before=item.text=compose()+"\n\nManually written conclusion.";
    function open(){
      const head=node(document.body,"section");
      ReportEdits.changed(head,item,"author");
      buttonNamed(head,"review changes one by one").click();
      head.remove();
      return dialog();
    }
    draft.notes[a].text="New wording.";
    draft.notes[a].operations=["translate"];
    let d=open();
    assert(d&&!d.textContent.includes("Hidden caution."),"editor isolation");
    assert(saveButton(d).disabled,"no default approval");
    decide(d,"use");
    assert(saveButton(d).disabled,"no implicit approval");
    tick(d);
    saveButton(d).click();
    assert(item.text===before.replace("Original concern.","New wording."),"precise replacement preserves other paragraphs");
    assert(item.original===before && item.originalBasedOn!==item.basedOn,"previous wording bound to its old snapshot");
    assert(item.operations.includes("translate")&&events.at(-1).checkpoint,"disclosure and checkpoint");
    const current=item.text;
    draft.notes[b].text="A fresh recommendation.";
    d=open();decide(d,"keep");tick(d);saveButton(d).click();
    assert(item.text===current&&!stale(item),"unchanged report can be explicitly reviewed");
    draft.notes[b].text="Revision after manual edit.";
    d=open();
    assert(d.querySelector('select[aria-label="report position"]').value==="-1","no inferred manual replacement");
    choose(d.querySelector('select[aria-label="report position"]'),"2");
    decide(d,"edit");tick(d);
    write(d.querySelector("textarea"),"A more nuanced ending.");
    assert(saveButton(d).disabled,"approval reset after edit");
    tick(d);saveButton(d).click();
    assert(item.text===current.replace("Manually written conclusion.","A more nuanced ending."),"manual choice honored");
    draft.notes[a].route="private";
    d=open();
    assert(d&&!d.textContent.includes("New wording.")&&d.textContent.includes("matching paragraphs omitted"),"withdrawn copy hidden");
    buttonNamed(d,"cancel").click();
    assert(stale(item)&&item.text.includes("New wording."),"cancel preserves the draft");
    item.text="I think that New wording. requires manual cleanup.";
    assert(!open()&&stale(item),"withdrawn wording in manually edited report denied");
    item.text="A revised synthesis.";
    d=open();
    assert(!d.textContent.includes("New wording.")&&!d.textContent.includes(draft.notes[a].text),"removed note hidden");
    tick(d);saveButton(d).click();
    assert(!stale(item),"review after removal");
    draft.notes[a].route="major";
    d=open();decide(d,"use");tick(d);draft.notes[a].text="Changed in review.";
    saveButton(d).click();
    assert(item.text==="A revised synthesis."&&stale(item),"concurrent assessment changes refused");
    d=open();decide(d,"use");tick(d);item.text="New manual draft.";
    saveButton(d).click();
    assert(item.text==="New manual draft."&&stale(item),"concurrent report change refused");
    d=open();decide(d,"use");tick(d);saveButton(d).click();
    assert(item.text==="New manual draft.\n\n"+"p. 7 — Changed in review.","new comment appended");
    function proposal(text,output){
      const box=node(document.body,"div");
      const req={text,mode:"polish",audience:"author"},data={output};
      node(box,"div",output,"result proposed-text");
      let guard=numericReview(box,req,output);
      const accept=button(box,"accept",()=>{if(!guard||guard.checked)data.saved=data.output});
      if(guard){accept.disabled=true;guard.onchange=()=>{accept.disabled=!guard.checked}};
      ReportEdits.proposal(box,req,data,accept,guard,value=>{guard=value});
      return {box,data,accept,choices:box.querySelectorAll("select")};
    }
    let p=proposal("First 24.\n\nLast 10.","First 10.\n\nLast 24.");
    assert(!p.accept.disabled,"unchanged number set");
    assert(p.box.querySelector("ins").textContent==="10"&&p.box.querySelector("del").textContent==="24","inline numeric changes");
    choose(p.choices[0],"keep");
    assert(p.accept.disabled&&p.box.textContent.includes("check changed numbers"),"blend generates numerical warning");
    tick(p.box);assert(!p.accept.disabled,"new numbers checked");
    choose(p.choices[1],"edit");
    write(p.box.querySelectorAll("textarea")[1],"Last 42.");
    assert(p.accept.disabled,"new blend revokes check");
    tick(p.box);p.accept.click();
    assert(p.data.saved==="First 24.\n\nLast 42.","selected proposal");
    p=proposal("Same.\n\nEnd.","Same.\n\nInsert 1.\n\nEnd.");
    assert(p.choices.length===1 && p.accept.disabled,"single insertion guarded");
    choose(p.choices[0],"keep");
    assert(p.accept.disabled && !p.box.querySelector("input[type=checkbox]"),"no-op rejected and numeric warning withdrawn");
    p=proposal("","Single addition.");
    choose(p.choices[0],"keep");
    assert(p.accept.disabled&&!p.data.output,"all paragraphs rejected");
    // Exercise the real answer dialog without a provider or outbound message.
    item.text="I observed 24.\n\nI observed 12.";
    draft.privacy="cloud";draft.checked="2025-01-01";draft.policySource="fictional";
    draft.permissions={polish:true,synthesize:true};provider="fictional mock";assistanceLevel="writing";
    function simulated(mode,output){
      pending={session:draft,requestID:"fictional",item,outline:snapshot(),text:item.text,
        mode,level:assistanceLevel,scope:"report",provider,language:draft.language,
        audience:"author",assessments:entries("author")};
      answer({requestID:"fictional",provider,output});
      return document.querySelector("dialog[open]");
    }
    d=simulated("polish","Observed 24.\n\nObserved 16.");
    assert(buttonNamed(d,"accept edited copy").disabled,"integrated guard present");
    choose(d.querySelectorAll("select")[1],"keep");
    assert(!buttonNamed(d,"accept edited copy").disabled,"integrated guard recomputed");
    buttonNamed(d,"accept edited copy").click();
    assert(item.text==="Observed 24.\n\nI observed 12."&&item.original==="I observed 24.\n\nI observed 12.","integrated acceptance and backup");
    d=simulated("synthesize","Combined results.\n\nOther discussion.");
    choose(d.querySelector("select"),"keep");
    if(d.querySelector("input[type=checkbox]"))tick(d);
    buttonNamed(d,"accept edited copy").click();
    assert(item.text==="Observed 24.\n\nOther discussion."&&item.operations.includes("polish")&&item.operations.includes("synthesize"),"blended disclosure");
    draft.notes[a].text="Newly added.";
    draw();buttonNamed(main,"review changes one by one").click();
    assert(!!dialog(),"review control connected");
    buttonNamed(dialog(),"cancel").click();
    item.text=compose();
    item.basedOn=snapshot();
    draft.notes[a].route="editor";
    d=open();
    assert(!d.textContent.includes("Newly added."),"editor wording omitted");
    tick(d);saveButton(d).click();
    assert(item.text===compose()&&!item.original&&events.at(-1).checkpoint,"protected removal omits preview of prior wording");
    assert(!events.some(e=>e.type==="request"||e.type==="export"),"no external actions");
    return "PASS · "+count+" report edit checks";
  }catch(error){return "FAIL after "+count+" · "+error+" · "+error.stack+" · "+byId("notice").textContent}
})();
