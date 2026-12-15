import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';

const script = readFileSync(new URL('../Index Tools/Mac App/workspace.js', import.meta.url), 'utf8');

function fixture() {
  const elements = [], messages = [];
  class Element {
    constructor() { this.style = {}; elements.push(this); }
    children = [];
    append(...items) {this.children.push(...items)}
    replaceChildren(...items) {this.children=items}
    querySelector(tag) {return this.children.find(e=>e.tag===tag)}
    add() {}
    handlers={};
    addEventListener(type,fn) {(this.handlers[type] ||= []).push(fn)}
    dispatchEvent(e) {this["on"+e.type]?.();for (const fn of this.handlers[e.type]||[]) fn()}
    setAttribute(name,value) {this[name]=value}
    showModal() {}
    close() {}
    remove() {}
  }
  const ids = {};
  const document = {body:new Element(), createElement:tag=>Object.assign(new Element(),{tag}),
    getElementById:id=>ids[id] ||= new Element()};
  const window = {addEventListener(){}, scrollTo(){},
    webkit:{messageHandlers:{review:{postMessage:m=>messages.push(m)}}}};
  const ctx = vm.createContext({window,document,Option:Element,Event});
  const run = text=>vm.runInContext(text,ctx);
  run(readFileSync(new URL('../Index Tools/Mac App/methods.js',import.meta.url),'utf8'));
  run(readFileSync(new URL('../Index Tools/Mac App/review-plan.js',import.meta.url),'utf8'));
  run(script);
  run(`const render=draw;draw=()=>{};
    window.methods[0].questions=["a","b","c","d"].map(ask=>({ask}));
    draft={custom:{},designs:{},hidden:{},reports:{author:{},editor:{}},policy:"off",use:[],
    notes:{"core|a":{text:"author-test",route:"major"},"core|b":{text:"editor-test",route:"editor"},
           "core|c":{text:"private-test",route:"private"}}}`);
  const allow=()=>run(`provider="ollama · local endpoint · j-doe/lab-review";
    draft.privacy="local"; draft.policySource="fictional journal"; draft.checked="2026-01-01";
    draft.permissions={guide:true,translate:true,polish:true,"translate-only":true,synthesize:true}; draft.language="English"`);
  const click=label=>elements.findLast(e=>e.textContent===label).onclick();
  return {elements,messages,run,allow,click};
}

test('split the two report audiences and keep working notes private',()=>{
  const {run}=fixture();
  assert.equal(run('compose()'),'Major comments\n1. author-test');
  assert.equal(run('audience="editor";compose()'),'Confidential comments to the editor\n1. editor-test');
});

test('connection alone cannot authorize guidance and only checked questions are added',()=>{
  const {run,elements,messages,allow}=fixture();
  run('provider="fixture";ask("guide","all papers")');
  assert.ok(!messages.some(m=>m.type==='request'));
  allow();
  run('ask("guide","all papers")');
  const req=messages.find(m=>m.type==='request');
  assert.equal(req.text,'all papers');
  assert.doesNotMatch(JSON.stringify(req),/-test/);
  run(`answer({requestID:pending.requestID,output:JSON.stringify([{ask:"first",where:"Methods",find:"a"},
    {ask:"second",where:"Discussion",find:"b"}])})`);
  const options=elements.filter(e=>e.type==='checkbox');
  const accept=elements.find(e=>e.textContent==='add selected questions');
  assert.equal(options.length,2);
  assert.ok(accept.disabled);
  options[1].checked=true;
  options[1].onchange();
  assert.equal(accept.disabled,false);
  accept.onclick();
  assert.equal(run('draft.custom.core.map(q=>q.ask).join()'),'second');
  assert.match(run('draft.reports.author.generated'),/methodological guidance/);
  assert.doesNotMatch(run('draft.reports.author.generated'),/j-doe|ollama|lab-review/);
});

test('reassignment blocks stale export, editing and restoring an earlier author report',()=>{
  const {run,elements,messages,allow,click}=fixture();
  allow();
  run('draft.notes["core|d"]={text:"safe finding",route:"minor"};draw=report;report()');
  click('assemble from notes');
  click('polish in original language');
  assert.ok(!messages.some(m=>m.type==='request'));
  click('checked · continue');
  assert.equal(messages.at(-1).type,'request');
  run('answer({requestID:pending.requestID,output:"Edited finding"})');
  // Removing the numbered outline also removes two numerical tokens.
  const numbers=elements.findLast(e=>e.type==='checkbox');
  assert.ok(elements.some(e=>e.textContent==='check changed numbers'));
  numbers.checked=true;numbers.onchange();
  click('accept edited copy');
  const restore=elements.findLast(e=>e.textContent==='restore pre-edit report');
  assert.ok(restore);
  run('draft.notes["core|a"].route="editor";draw()');
  restore.onclick();
  assert.equal(run('draft.reports.author.text'),'Edited finding');
  elements.length=0;
  run('draw()');
  click('docx');
  click('polish in original language');
  assert.ok(!elements.some(e=>e.textContent==='checked · continue'));
  assert.equal(messages.filter(m=>m.type==='request').length,1);
  assert.ok(!messages.some(m=>m.type==='export'));
  click('assemble from notes');
  click('replace');
  assert.ok(!elements.some(e=>e.textContent==='restore pre-edit report'));
  restore.onclick();
  click('docx');
  click('checked · continue');
  const out=messages.at(-1);
  assert.equal(out.type,'export');
  assert.equal(out.audience,'author');
  assert.match(out.text,/safe finding/);
  assert.doesNotMatch(out.text,/-test|ollama|j-doe|lab-review/);
});

test('new drafts have no translation target and reopened drafts keep their language',()=>{
  const {run}=fixture();
  run('start({draft:{},history:[],provider:"off",title:"A Trial",meta:"Demo"})');
  assert.equal(run("draft.language"),"");
  run('start({draft:{language:"Arabic"},history:[],provider:"off",title:"A Trial",meta:"Demo"})');
  assert.equal(run("draft.language"),"Arabic");
});

test('legacy disclosure credit cannot become a custom journal note',()=>{
  const {run}=fixture();
  const prior="Prepared by a human reviewer using Referee (https://github.com/example/referee). AI assistance was used for translation.";
  run('const old=draft.reports.author; old.operations=["translate-only"]');
  for (const [separator,custom] of [["",""],["\n","Journal-specific addition."],[" ","Same-line addition."]]) {
    run('old.disclosure='+JSON.stringify(prior+separator+custom)+';delete old.generated;neutralizeDisclosure(old)');
    assert.equal(run("old.disclosure"),custom);
    assert.equal(run("old.generated"),"Prepared by a human reviewer using Referee. AI assistance was used for translation.");
  }
});

test('legacy originals remain readable but cannot be restored, custom disclosures survive',()=>{
  const {run,elements}=fixture();
  run(`const old=draft.reports.author;
    Object.assign(old,{original:"old private wording",text:"clean",generated:"legacy (j-doe)",
      disclosure:"legacy (j-doe)",assistance:"translation into English (j-doe)",append:true});
    neutralizeDisclosure(old);report()`);
  assert.ok(elements.some(e=>e.textContent==='old private wording'));
  assert.ok(!elements.some(e=>e.textContent==='restore pre-edit report'));
  assert.doesNotMatch(run('old.disclosure'),/j-doe/);
  assert.match(run('old.generated'),/translation/);
  run('old.disclosure="Custom";neutralizeDisclosure(old)');
  assert.equal(run('old.disclosure'),'Custom');
});

test('one-use anonymity checks cover the full report, disclosure and evidence locations',()=>{
  const {run,elements,messages,click}=fixture();
  run(`draft.notes["core|a"].location="file:///Users/jdoe/notes";draft.notes["core|a"].text="Signed Dr. Jane Doe, Example University";
    Object.assign(draft.reports.author,{text:compose(),basedOn:snapshot(),append:true,
    disclosure:"example@example.org https://example.org editor-test"});report()`);
  for(const format of ['docx','pdf','txt','copy']){
    const count=()=>messages.filter(m=>m.type==='export').length;
    const before=count();
    click(format);
    const warning=elements.findLast(e=>e.textContent?.startsWith('check these possible matches'));
    for (const flag of ['local path','possible name','signature','affiliation','email','link','evidence location','other-audience'])
      assert.ok(warning.textContent.includes(flag),flag);
    click('return to edit');
    assert.equal(count(),before);
    click(format);
    click('checked · continue');
    click('checked · continue');
    assert.equal(count(),before+1);
    assert.equal(messages.at(-1).format,format);
  }
  click('pdf');
  run('draft.notes["core|a"].route="private"');
  click('checked · continue');
  assert.equal(messages.filter(m=>m.type==='export').length,4);
});

test('a late edit cannot be applied after its notes were reassigned',()=>{
  const {run,allow,click,elements}=fixture();
  allow();
  run('draw=report;report()');
  click('assemble from notes');
  click('translate and polish');
  click('checked · continue');
  run('draft.notes["core|a"].route="private";answer({requestID:pending.requestID,output:"obsolete translation"})');
  assert.ok(!elements.some(e=>e.textContent==='obsolete translation'||e.textContent==='accept edited copy'));
  assert.notEqual(run('draft.reports.author.text'),'obsolete translation');
  assert.equal(run('stale(draft.reports.author)'),true);
});

test('policy, provider and each permitted action are independently required before transmission',()=>{
  const {run,allow,messages,elements,click}=fixture();
  for (const mode of ['guide','polish','translate','translate-only','synthesize']) {
    for(const override of [
      'delete draft.policySource','draft.policySource="   "','draft.checked="2026-02-29"',
      'draft.checked="9999-12-01"','draft.checked="invalid"','delete draft.checked',
      'draft.privacy="strict"','draft.privacy="cloud"','provider="openai · fixture"',
      'provider="off"', 'draft.permissions["'+mode+'"]=false', 'delete draft.permissions["'+mode+'"]'
    ]){
      allow();
      run('draft.reports.author.text="fictional";'+override+';ask("'+mode+'","fictional")');
      assert.ok(!messages.some(m=>m.type==='request'),mode+' '+override);
      assert.ok(!elements.some(e=>e.textContent==='checked · continue'),mode+' '+override);
    }
  }
  allow();
  run('ask("polish","fictional");draft.permissions.polish=false');
  click('checked · continue');
  assert.ok(!messages.some(m=>m.type==='request'));
  run('draft.privacy="cloud";provider="openai · fixture";ask("guide","all papers")');
  assert.equal(messages.at(-1).type,'request');
  assert.equal(messages.at(-1).policy,'guide');
  assert.equal(messages.at(-1).privacy,'cloud');
  assert.doesNotMatch(JSON.stringify(messages.at(-1)),/fictional/);
});


test('opening and restoring clear AI permission and external access in the rendered settings',()=>{
  const {run,click,messages}=fixture();
  run(`draw=render;
    const loadSample=()=>start({draft:{privacy:"cloud",policy:"guide",permissions:{guide:true},external:true,
      policySource:"example policy",checked:"2026-01-01"},title:"Sample",meta:"Example journal",history:[],provider:"openai · test"});
    loadSample();openPage("settings")`);
  assert.equal(run("draft.privacy"),"strict");
  assert.equal(run("policyReady('guide')"),false);
  assert.equal(run("draft.external"),false);
  click("allow external links and system previews…");
  assert.equal(messages.at(-1).type,"external");
  assert.equal(run("draft.external"),false);
  run(`externalChanged(true);
    const picker=main.children[0].querySelector("select");
    picker.value="cloud";picker.onchange();draft.permissions.guide=true;`);
  assert.equal(run("policyReady('guide')"),true);
  run("loadSample()");
  assert.equal(run("policyReady('guide')"),false);
  assert.equal(run("draft.external"),false);
  assert.equal(run("draft.policySource"),"example policy");
});

test('clean up and undo dispatch input events and refresh the final copy',()=>{
  const {run,elements,click,messages}=fixture();
  run('draw=report;report()');
  click('assemble from notes');
  const edits=elements.filter(e=>e.tag==='textarea' || e.tag==='input' && e.type!=='checkbox');
  const controls=elements.filter(e=>e.textContent==='clean up');
  assert.equal(controls.length,edits.length);
  const hide=elements.filter(e=>e.textContent==="hide text box").at(-3);
  hide.onclick();
  assert.equal(hide.textContent,"restore text box");
  assert.match(run('draft.reports.author.text'),/author-test/);
  hide.onclick();
  assert.equal(hide.textContent,"hide text box");
  const reportClear=controls.at(-3);
  reportClear.onclick();
  assert.equal(run('draft.reports.author.text'),'');
  assert.equal(messages.at(-1).type,'save');
  assert.equal(reportClear.textContent,'undo clean up');
  assert.doesNotMatch(elements.findLast(e=>e.className==='result flow').textContent,/author-test/);
  reportClear.onclick();
  assert.match(elements.findLast(e=>e.className==='result flow').textContent,/author-test/);
  click('txt');click('checked · continue');
  assert.match(messages.at(-1).text,/Prepared by a human reviewer using Referee\.$/);
  assert.doesNotMatch(messages.at(-1).text,/github\.com/);
  assert.doesNotMatch(messages.at(-1).text,/AI assistance/);
});

test('remove and restore a question, then reset and swap plans without overwriting reports',()=>{
  const {run,elements,click}=fixture();
  run('draw=report;report()');
  click('assemble from notes');
  const before=run('draft.reports.author.text');
  run('draw=review;review()');
  elements.find(e=>e.textContent==='remove question').onclick();
  assert.equal(run('compose()'),'');
  assert.equal(run('stale(draft.reports.author)'),true);
  click('restore question');
  assert.equal(run('stale(draft.reports.author)'),false);
  click('reset review plan');
  assert.equal(run('compose()'),before);
  click('confirm reset');
  assert.equal(run('compose()'),'');
  assert.equal(run('draft.reports.author.text'),before);
  assert.equal(run('stale(draft.reports.author)'),true);
  click('swap with previous plan');
  assert.equal(run('compose()'),before);
  assert.equal(run('stale(draft.reports.author)'),false);
});

test('single assessment editing is scoped, previewed, reversible and guarded against late results',()=>{
  const {run,elements,allow,click,messages}=fixture();
  allow();
  run('draw=review;review()');
  elements.find(e=>e.textContent==='translate only').onclick();
  click('checked · continue');
  const req=messages.at(-1);
  assert.equal(req.scope,'assessment');
  assert.equal(req.mode,'translate-only');
  assert.equal(req.question,'a');
  assert.equal(req.text,'author-test');
  assert.doesNotMatch(JSON.stringify(req),/editor-test|private-test|reports/);
  run('answer({requestID:"wrong",output:"misdirected"})');
  assert.equal(run('busy'),true);
  run('answer({requestID:pending.requestID,output:"translated"})');
  assert.equal(run('draft.notes["core|a"].text'),'author-test');
  click('accept edited copy');
  assert.equal(run('draft.notes["core|a"].text'),'translated');
  assert.equal(run('noteOperations("author").join()'),'translate-only');
  click('restore assessment');
  assert.equal(run('draft.notes["core|a"].text'),'author-test');
  run('ask("translate","private-test","core|c")');
  click('checked · continue');
  assert.equal(messages.at(-1).audience,'private');
  assert.doesNotMatch(JSON.stringify(messages.at(-1)),/author-test|editor-test/);
  run('draft.notes["core|c"].route="editor";answer({requestID:pending.requestID,output:"wrong"})');
  assert.ok(!elements.some(e=>e.textContent==='wrong'));
  assert.equal(run('draft.notes["core|c"].text'),'private-test');
});

test('synthesis includes only active questions and evidence for the selected audience',()=>{
  const {run,allow,click,messages}=fixture();
  allow();
  run(`draft.notes["core|a"].location="page 2";draft.notes["core|d"]={route:"minor",text:"hidden-test"};
    draft.hidden["core|d"]=true;
    const inactive=window.methods[1];draft.notes[inactive.id+"|"+inactive.questions[0].ask]={text:"inactive-test",route:"major"};
    draft.reports.author.disclosure="Custom requirement";draw=report;report()`);
  click('draft report from assessments');click('checked · continue');
  const req=messages.at(-1);
  assert.equal(req.scope,'report');
  assert.equal(req.mode,'synthesize');
  assert.equal(req.assessments.length,1);
  assert.equal(req.assessments[0].question,'a');
  assert.equal(req.assessments[0].location,'page 2');
  assert.doesNotMatch(JSON.stringify(req),/editor-test|private-test|hidden-test|inactive-test|Custom/);
  run('answer({requestID:pending.requestID,output:"A connected paragraph."})');
  click('accept edited copy');
  click('pdf');click('checked · continue');
  assert.match(messages.at(-1).text,/A connected paragraph./);
  assert.match(messages.at(-1).text,/drafting from reviewer assessments/);
  assert.match(messages.at(-1).text,/Custom requirement/);
  assert.doesNotMatch(messages.at(-1).text,/j-doe|lab-review/);
  run('draft.notes["core|d"]=draft.notes["core|a"];draft.hidden["core|d"]=false;draft.hidden["core|a"]=true');
  assert.equal(run('stale(draft.reports.author)'),true);
});

test('focus across designs edits one assessment and keeps private flags through reset and reopen',()=>{
  const {run,click,messages,elements}=fixture();
  run('draw=render; review()');
  click('focus on one question');
  assert.equal(run('reviewPlan.focused()'),'core|a');
  click('flag for later');
  assert.ok(run('draft.notes["core|a"].flagged'));
  click('next unanswered');
  assert.equal(run('reviewPlan.focused()'),'core|d');
  const status=elements.findLast(e=>e['aria-label']==='review progress');
  status.value='na';status.onchange();
  assert.ok(elements.findLast(e=>e['aria-label']==='use assessment as').disabled);
  assert.ok(elements.findLast(e=>e.textContent==='next unanswered').disabled);
  click('next flagged');
  assert.equal(run('reviewPlan.focused()'),'core|a');
  const editor=elements.findLast(e=>e.tag==='textarea');
  editor.value='Updated allocation finding';editor.oninput();
  assert.match(run('compose()'),/Updated allocation finding/);
  assert.ok(!run('compose()').includes('flag'));
  run('changePlan(false)');
  assert.equal(messages.at(-1).checkpoint,true);
  run('changePlan(true);start({title:"Sample",meta:"Example",draft:JSON.parse(JSON.stringify(draft)),history:[],provider:"off"})');
  click('resume last question');
  assert.equal(run('reviewPlan.focused()'),'core|a');
  assert.equal(run('draft.notes["core|d"].reviewState'),'na');
  assert.equal(run('entries("author").length'),1);
  assert.equal(run('draft.notes["core|a"].text'),'Updated allocation finding');
  assert.ok(!messages.some(m=>['request','export'].includes(m.type)));
});

test('bookmarks survive a backup, stay out of prose and requests, and reject changed or missing context',()=>{
  const {run,click,allow,messages}=fixture();
  allow();
  run('draw=render;reviewPlan.go("core|a")');
  const capture=(hash,page)=>{
    click('bookmark current page');
    const req=messages.at(-1);
    assert.equal(req.type,'bookmark');
    run('bookmarkResult('+JSON.stringify({id:req.id,mark:{label:'confidential-file.pdf',sha256:hash,page}})+')');
  };
  capture('a'.repeat(64),3);capture('a'.repeat(64),3);
  capture('b'.repeat(64),3);capture('invalid',1);
  assert.equal(run('draft.notes["core|a"].bookmarks.length'),2);
  assert.doesNotMatch(run('compose()'),/confidential-file/);
  run('openPage("report")');click('confidential-file.pdf · p. 3');
  assert.equal(messages.at(-1).type,'open-bookmark');
  assert.equal(messages.at(-1).mark.sha256,'b'.repeat(64));
  click('draft report from assessments');click('checked · continue');
  assert.equal(messages.at(-1).type,'request');
  assert.doesNotMatch(JSON.stringify(messages.at(-1)),/confidential-file|bookmarks|sha256/);
  run('answer({requestID:pending.requestID,error:"test cancelled"});validateImport(JSON.parse(JSON.stringify(draft)))');
  assert.equal(messages.at(-1).type,'validated');
  const count=messages.length;
  for(const field of [{page:false},{label:'../untrusted'},{page:0},{page:1.5},{sha256:'invalid'},{text:'injected'}]){
    run('{const copy=JSON.parse(JSON.stringify(draft));Object.assign(copy.notes["core|a"].bookmarks[0],'+JSON.stringify(field)+');validateImport(copy)}');
    assert.equal(messages.length,count);
  }
  run('openPage("review")');click('bookmark current page');
  const id=messages.at(-1).id;
  run('changePlan(false);bookmarkResult({id:"'+id+'",mark:{label:"other.pdf",sha256:"c".repeat(64),page:1}})');
  assert.equal(run('Object.keys(draft.notes).length'),0);
});

test('a report preview warns about opposite-audience and recovered wording without repeating the source',()=>{
  const {run}=fixture();
  run('draft.reports.editor.text="Confidential allocation concerns.";changePlan(false)');
  for(const phrase of ['EDITOR TEST','Private-test','Confidential ALLOCATION concerns!']){
    assert.ok(run('identityWarnings('+JSON.stringify(phrase)+',"author").includes("possible private or other-audience wording")'));
  }
  assert.ok(!run('audienceWarning("Please explain the analysis.","author")'));
});

test('changed numbers and signs require a fresh, explicit check before acceptance',()=>{
  const {run,click,allow,elements,messages}=fixture();
  allow();
  run('draft.notes["core|a"].text="n = 72, p < .05";ask("translate-only","n = 72, p < .05","core|a")');
  click('checked · continue');
  run('answer({requestID:pending.requestID,output:"n = 27, p > .05"})');
  const accept=elements.findLast(e=>e.textContent==='accept edited copy');
  assert.equal(accept.disabled,true);
  accept.onclick();
  assert.equal(run('draft.notes["core|a"].text'),'n = 72, p < .05');
  const check=elements.findLast(e=>e.type==='checkbox');
  check.checked=true;check.onchange();assert.equal(accept.disabled,false);
  accept.onclick();
  assert.equal(run('draft.notes["core|a"].original'),'n = 72, p < .05');
  assert.equal(messages.at(-1).checkpoint,true);
  assert.equal(run('numericDifferences("−0.5 and 10%","10% and -0.5").less.length'),0);
  assert.equal(run('numericDifferences("p < .05","p > .05").more[0]'),'>.05');
});

test('a delayed response after a policy change is never rendered or saved',()=>{
  const {run,allow,click,elements}=fixture();
  allow();
  run('ask("translate-only","author-test","core|a")');
  click('checked · continue');
  run('draft.policySource="replacement policy";answer({requestID:pending.requestID,output:"confidential stale suggestion"})');
  assert.ok(!elements.some(e=>e.textContent==='confidential stale suggestion'));
  assert.equal(run('draft.use.length'),0);
  assert.equal(run('draft.notes["core|a"].text'),'author-test');
});

test('a withdrawn assessment is counted but not printed in the changes summary',()=>{
  const {run,elements}=fixture();
  run('const before={basedOn:snapshot()};draft.notes["core|a"].route="editor";outlineChanges(main,before,entries("author"))');
  assert.ok(elements.some(e=>e.textContent?.includes('1 removed')));
  assert.ok(!elements.some(e=>e.textContent?.includes('author-test')));
});
