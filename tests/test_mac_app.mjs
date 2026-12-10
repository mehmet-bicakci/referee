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
    setAttribute() {}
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
  const {run,allow,click}=fixture();
  allow();
  run('draw=report;report()');
  click('assemble from notes');
  click('translate and polish');
  click('checked · continue');
  run('draft.notes["core|a"].route="private";answer({requestID:pending.requestID,output:"obsolete translation"})');
  click('accept edited copy');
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
  assert.match(messages.at(-1).text,/human reviewer using Referee .*github.com\/mehmet-bicakci\/referee/);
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
  click('accept edited copy');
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
