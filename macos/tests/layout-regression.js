(()=>{
  let checks=0;
  try {
    const assert=(test,why)=>{if(!test)throw Error(why);checks++};
    const get=label=>[...document.querySelectorAll("button")].find(b=>b.textContent===label);
    const click=label=>{const b=get(label);assert(b&&!b.disabled,"missing or disabled: "+label);b.click()};
    start({title:"synthetic review",meta:"synthetic",draft:{},history:[],provider:"off"});
    assert(innerWidth<=330,"narrow pane");
    openPage("report");click("import a report");click("choose report…");
    const id=events.at(-1).request;
    reportImportResult({request:id,file:"fictional long report.pdf",items:Array.from({length:60},(_,i)=>({
      id:String(i),title:"Finding "+i,text:"Fictional paragraph",canAuthor:i<55,route:i<55?"major":"editor"
    }))});
    const heading=byId("report-import-heading"),header=document.querySelector("header");
    assert(document.activeElement===heading,"focus enters the import preview");
    assert(heading.getBoundingClientRect().top>=header.getBoundingClientRect().bottom-1,"sticky title does not cover import heading");
    assert(document.documentElement.scrollWidth===document.documentElement.clientWidth,"no horizontal scroll");
    const footer=main.querySelector(".import-actions"),bounds=footer.getBoundingClientRect();
    assert(getComputedStyle(footer).position==="sticky"&&bounds.top>=0&&bounds.bottom<=innerHeight+1,"actions reachable without scrolling through 60 paragraphs");
    click("discard import");click("hide import");
    draft.reports.author.text="Test word ".repeat(3500);
    draw();
    assert(main.textContent.includes("about 7013 words"),"long-report count");
    assert(!events.some(e=>e.type==="request"||e.type==="export"),"navigation and draft counts send nothing outside");
    return "PASS · "+checks+" narrow layout checks";
  }catch(e){return "FAIL after "+checks+": "+e+" / "+e.stack;}
})()
