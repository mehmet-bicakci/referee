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
    addEventListener() {}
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
  const ctx = vm.createContext({window,document,Option:Element});
  const run = text=>vm.runInContext(text,ctx);
  run(readFileSync(new URL('../Index Tools/Mac App/methods.js',import.meta.url),'utf8'));
  run(script);
  run(`const render=draw;draw=()=>{};draft={custom:{},reports:{author:{},editor:{}},policy:"off",use:[],
    notes:{a:{text:"author-test",route:"major"},b:{text:"editor-test",route:"editor"},
           c:{text:"private-test",route:"private"}}}`);
  const allow=()=>run(`provider="ollama · local endpoint · j-doe/lab-review";
    draft.privacy="local"; draft.policySource="fictional journal"; draft.checked="2026-01-01";
    draft.permissions={guide:true,translate:true,polish:true}; draft.language="English"`);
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
  run(`answer({output:JSON.stringify([{ask:"first",where:"Methods",find:"a"},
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
  assert.match(run('draft.reports.author.disclosure'),/methodological guidance/);
  assert.doesNotMatch(run('draft.reports.author.disclosure'),/j-doe|ollama|lab-review/);
});

test('reassignment blocks stale export, editing and restoring an earlier author report',()=>{
  const {run,elements,messages,allow,click}=fixture();
  allow();
  run('draft.notes.d={text:"safe finding",route:"minor"};draw=report;report()');
  click('assemble from notes');
  click('polish in original language');
  assert.ok(!messages.some(m=>m.type==='request'));
  click('checked · continue');
  assert.equal(messages.at(-1).type,'request');
  run('answer({output:"Edited finding"})');
  click('accept edited copy');
  const restore=elements.findLast(e=>e.textContent==='restore pre-edit report');
  assert.ok(restore);
  run('draft.notes.a.route="editor";draw()');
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
  assert.match(run('old.disclosure'),/translation/);
  run('old.disclosure="Custom";neutralizeDisclosure(old)');
  assert.equal(run('old.disclosure'),'Custom');
});

test('one-use anonymity checks cover the full report, disclosure and evidence locations',()=>{
  const {run,elements,messages,click}=fixture();
  run(`draft.notes.a.location="file:///Users/jdoe/notes";draft.notes.a.text="Signed Dr. Jane Doe, Example University";
    Object.assign(draft.reports.author,{text:compose(),basedOn:compose(),append:true,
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
  run('draft.notes.a.route="private"');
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
  run('draft.notes.a.route="private";answer({output:"obsolete translation"})');
  click('accept edited copy');
  assert.notEqual(run('draft.reports.author.text'),'obsolete translation');
  assert.equal(run('stale(draft.reports.author)'),true);
});

test('policy, provider and each permitted action are independently required before transmission',()=>{
  const {run,allow,messages,elements,click}=fixture();
  for (const mode of ['guide','polish','translate']) {
    for(const override of [
      'delete draft.policySource','draft.policySource="   "','draft.checked="2026-02-29"',
      'draft.checked="9999-12-01"','draft.checked="invalid"','delete draft.checked',
      'draft.privacy="strict"','draft.privacy="cloud"','provider="openai · fixture"',
      'provider="off"', 'draft.permissions.'+mode+'=false', 'delete draft.permissions.'+mode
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
