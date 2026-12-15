import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import vm from 'node:vm';
import { webcrypto } from 'node:crypto';

const html = fs.readFileSync(new URL('../Index Tools/Source/reviewer_helper.html', import.meta.url), 'utf8');
const [, script] = html.match(/<script>([\s\S]*?)<\/script>/);
const spec = [
    ...html.matchAll(/<(textarea|input|select)[^>]*data-field="([^"]+)"[^>]*>/g),
].map(([tag, , field]) => [field, /type="checkbox"/.test(tag) ? 'checkbox' : 'text']);
const key = 'peer-review-workbook:v1:general';

class Node {
    listeners = {};
    hidden = true;
    children = [];
    value = '';
    checked = false;
    textContent = '';
    dataset = {};
    focus() { this.focused = true; }
    scrollIntoView() { this.scrolled = true; }
    setAttribute(name, value) { this[name] = value; }
    dispatchEvent(event) { this.listeners[event.type]?.(event); }
    insertBefore(item) { this.append(item); }
    addEventListener(name, handler) { this.listeners[name] = handler; }
    append(...items) { for (const item of items) item.parentElement = this; this.children.push(...items); }
    replaceChildren(...items) { this.children = items; }
    click() { return this.listeners.click?.(); }
    remove() {}
}

function workbook(initial = null, settings = {}) {
    const ids = new Map();
    const fields = new Map(spec.map(([name, type]) => [name, Object.assign(new Node(), { type, dataset: { field: name } })]));
    for (const [name, field] of fields) {
        const label = new Node();
        label.textContent = name;
        field.tagName = name === "study_design" ? "SELECT" : "TEXTAREA";
        label.append(field);
        new Node().append(label);
    }
    const storage = settings.storage ?? new Map(initial === null ? [] : [[key, initial]]);
    const downloads = [];
    const clipboard = [];
    const printed = [];
    const objects = new Map();
    let nextBlob = 0;
    const byId = id => {
        if (!ids.has(id)) ids.set(id, new Node());
        return ids.get(id);
    };
    const document = {
        getElementById: byId,
        querySelectorAll: selector => selector === '[data-field]' ? [...fields.values()] : [],
        createElement: tag => {
            const el = new Node();
            if (tag === 'a') el.click = () => downloads.push([el.download, objects.get(el.href)]);
            return el;
        },
        body: new Node(),
    };
    const browserStorage = {
        getItem(name) { if (settings.readBlocked) throw Error('blocked read'); return storage.get(name) ?? null; },
        setItem(name, value) { if (settings.writeBlocked) throw Error('blocked write'); storage.set(name, value); },
        removeItem(name) { if (settings.writeBlocked) throw Error('blocked removal'); storage.delete(name); },
    };
    const windowEvents = new Node();
    const context = vm.createContext({
        document, Blob, Event, TextEncoder, TextDecoder, crypto: settings.noCrypto ? undefined : webcrypto,
        location: { hash: settings.hash || '' }, confirm: settings.confirm ?? (() => true),
        navigator: { clipboard: { async writeText(text) { clipboard.push(text); } } },
        window: {
            addEventListener: windowEvents.addEventListener.bind(windowEvents),
            open(url) {
                assert.equal(url, 'about:blank');
                if (settings.popupBlocked) return null;
                const page = { head: new Node(), body: new Node(), documentElement: {}, createElement: document.createElement };
                return {
                    document: page,
                    focus() {},
                    print() { printed.push({title: page.title, text: page.body.children.map(node => node.textContent).join('\n')}); },
                    close() {},
                };
            },
            print() { assert.fail('workbook must not invoke printing on its own page'); },
        },
        setTimeout: callback => callback(),
        URL: {
            createObjectURL(blob) { const url = `blob:${nextBlob++}`; objects.set(url, blob); return url; },
            revokeObjectURL(url) { objects.delete(url); },
        },
        localStorage: browserStorage,
    });
    vm.runInContext(script, context);
    return {
        field: name => fields.get(name),
        tools: name => fields.get(name).parentElement.parentElement.children[1].children, controls: byId, clipboard, printed, downloads,
        notifyStorage(name = key) { windowEvents.listeners.storage({ key: name, storageArea: browserStorage }); },
        selectAudience(audience) {
            const control = byId('submission-audience');
            control.value = audience;
            control.listeners.change();
        },
        set(field, value) { const el = fields.get(field); el.value = value; el.listeners.input(); },
        status: () => byId('save-status').textContent,
        stored: () => storage.get(key),
        contents: () => vm.runInContext('JSON.stringify(state)', context),
        visible: field => fields.get(field).value,
        add: () => byId('add-observation').click(),
        export: async (id = 'export-json') => {
            byId(id).click();
            const [name, blob] = downloads.at(-1);
            return [name, await blob.text()];
        },
        import: async (content, name = 'backup.json') => {
            const file = Object.assign(new Blob([content]), {name});
            byId('import-file').files = [file];
            await byId('import-file').listeners.change();
        },
    };
}

const a = workbook();
a.set('report', 'fictional human notes é');
const [normalName, normalBody] = await a.export();
assert.equal(normalName, 'review-workbook-general.json');
assert.equal(normalBody, a.stored());
const b = workbook();
await b.import(normalBody);
assert.equal(b.visible('report'), 'fictional human notes é');
assert.equal(JSON.parse(b.stored()).fields.report, 'fictional human notes é');
console.log('normal save, export and import round trip passed');

const prior = b.stored();
const long = 'x'.repeat(100001);
b.set('report', long);
assert.match(b.status(), /100,000-character limit.+edits are still in this tab/);
assert.equal(b.stored(), prior);
assert.equal(b.visible('report'), long);
const [singleName, singleBody] = await b.export();
assert.match(singleName, /recovery\.json$/);
assert.equal(JSON.parse(singleBody).fields.report, long);
await b.import(singleBody);
assert.match(b.status(), /import rejected.+100,000-character limit/);
assert.equal(b.visible('report'), long);
console.log('oversized field preserved in memory and named recovery copy');

const c = workbook();
const wide = '€'.repeat(99999);
for (const field of ['scope', 'question', 'strengths']) c.set(field, wide);
const good = c.stored();
assert.ok(Buffer.byteLength(good) < 1_000_000);
c.set('report', wide);
assert.match(c.status(), /1 mb limit/);
assert.equal(c.stored(), good);
const [wideName, wideBody] = await c.export();
assert.match(wideName, /recovery\.json$/);
assert.ok(Buffer.byteLength(wideBody) > 1_000_000);
assert.equal(JSON.parse(wideBody).fields.report, wide);
await c.import(wideBody);
assert.equal(c.visible('report'), wide);
assert.equal(c.stored(), good);
console.log('aggregate utf-8 size limit preserves prior storage and pending notes');

const base = { version: 1, review_key: 'general', fields: {}, observations: [] };
const d = workbook(JSON.stringify({ ...base, observations: Array.from({ length: 100 }, () => ({ type: 'reporting' })) }));
d.add();
assert.match(d.status(), /already has 100 observations/);
assert.equal(JSON.parse(d.contents()).observations.length, 100);
const [fullName, fullBody] = await d.export();
assert.equal(fullName, normalName);
await b.import(fullBody);
assert.equal(JSON.parse(b.contents()).observations.length, 100);
console.log('observation cap prevents editor-only drafts');

const oldWide = JSON.stringify({ ...base, fields: { report: wide, scope: wide, question: wide, strengths: wide } });
const e = workbook(oldWide);
assert.match(e.status(), /you can read this draft/);
assert.equal(e.visible('report'), wide);
assert.equal(e.stored(), oldWide);
const [legacyName, legacyBody] = await e.export();
assert.match(legacyName, /recovery\.json$/);
assert.equal(JSON.parse(legacyBody).fields.report, wide);
console.log('oversized legacy draft is still readable and exportable');

const broken = '{bad json';
const f = workbook(broken);
f.set('report', 'new notes kept in this tab');
assert.match(f.status(), /autosave is blocked to protect/);
assert.equal(f.stored(), broken);
const [brokenName, brokenBody] = await f.export('recover');
assert.match(brokenName, /recovery\.txt$/);
assert.equal(brokenBody, broken);
const [, sessionBody] = await f.export();
assert.equal(JSON.parse(sessionBody).fields.report, 'new notes kept in this tab');
const g = workbook(null, { readBlocked: true });
g.set('report', 'new notes when browser storage is unavailable');
assert.match(g.status(), /browser storage could not be read/);
assert.equal(g.stored(), undefined);
const [, blockedBody] = await g.export();
assert.equal(JSON.parse(blockedBody).fields.report, 'new notes when browser storage is unavailable');
console.log('corruption and unavailable storage preserve raw recovery and current edits');


const submission = workbook();
const authors = 'Fictional feedback with É, 字 and <literal tags>.\nWith an emoji 🚀 and a\ttab.';
const editor = 'Fictional confidential comments.';
const canaries = ['PRIVATE DRAFT METHODS', 'PRIVATE DISCLOSURE'];
submission.set('report', authors);
submission.set('editor_note', editor);
submission.set('methods', canaries[0]);
submission.set('disclosure', canaries[1]);
const savedSubmission = submission.stored();

for (const [audience, text, excluded, filename] of [
    ['authors', authors, editor, 'review-comments-to-authors.docx'],
    ['editor', editor, authors, 'review-confidential-comments-to-editor.docx'],
]) {
    submission.selectAudience(audience);
    const credited = text + '\n\nPrepared by a human reviewer using Referee.';
    assert.equal(submission.controls('submission-text').textContent, credited);
    await submission.controls('copy-submission').click();
    submission.controls('print-submission').click();
    assert.equal(submission.clipboard.at(-1), credited);
    const printed = submission.printed.at(-1);
    assert.equal(printed.text, printed.title + '\n' + credited);
    assert.equal(printed.title, audience === 'authors' ? 'Comments to the Authors' : 'Confidential Comments to the Editor');
    submission.controls('export-docx').click();
    const [downloadName, blob] = submission.downloads.at(-1);
    assert.equal(downloadName, filename);
    assert.equal(blob.type, 'application/vnd.openxmlformats-officedocument.wordprocessingml.document');
    const checked = spawnSync('python3', ['-B', '-c', String.raw`
import io, sys, zipfile
from xml.etree import ElementTree as ET
with zipfile.ZipFile(io.BytesIO(sys.stdin.buffer.read())) as archive:
    assert archive.testzip() is None
    for name in archive.namelist():
        ET.fromstring(archive.read(name))
    root = ET.fromstring(archive.read('word/document.xml'))
    ns = {'w': 'http://schemas.openxmlformats.org/wordprocessingml/2006/main'}
    names = archive.namelist()
    assert not any(name.startswith('docProps/') for name in names)
    assert not any(b'TargetMode="External"' in archive.read(name) for name in names)
    paragraphs = []
    for paragraph in root.findall('.//w:p', ns):
        runs = []
        prefix = '{' + ns['w'] + '}'
        for node in paragraph.iter():
            if node.tag == prefix + 't':
                runs.append(node.text or '')
            elif node.tag == prefix + 'br':
                runs.append('\n')
            elif node.tag == prefix + 'tab':
                runs.append('\t')
        paragraphs.append(''.join(runs))
    print('\n'.join(paragraphs))
`], { input: Buffer.from(await blob.arrayBuffer()), encoding: 'utf8', timeout: 5000 });
    assert.equal(checked.status, 0, checked.stderr);
    assert.ok(checked.stdout.includes(text));
    assert.ok(checked.stdout.includes('Prepared by a human reviewer using Referee.'));
    for (const privateText of [excluded, ...canaries]) assert.ok(!checked.stdout.includes(privateText));
}
assert.equal(submission.stored(), savedSubmission);
const previousCredit = workbook();
previousCredit.set('report','My feedback.\n\nReview prepared via Referee (GitHub: https://github.com/example/referee).');
previousCredit.selectAudience('authors');
assert.equal(previousCredit.controls('submission-text').textContent,'My feedback.\n\nPrepared by a human reviewer using Referee.');
submission.set('editor_note', '  ');
assert.ok(submission.controls('export-docx').disabled);
assert.ok(submission.controls('submission-document').hidden);
console.log('submission preview, clipboard, Word and print expose only the selected audience');


const blockedPrint = workbook(null, { popupBlocked: true });
blockedPrint.set('report', 'Fictional comment');
blockedPrint.controls('print-submission').click();
assert.equal(blockedPrint.printed.length, 0);
assert.match(blockedPrint.controls('submission-status').textContent, /blocked the print tab/);
assert.match(html, /@media print\{[^}]*body[^}]*\}\s*main\{display:none\}/);

const shared = new Map();
const firstTab = workbook(null, { storage: shared });
const staleTab = workbook(null, { storage: shared });
firstTab.set('report', 'First tab saved author comments.');
const firstWrite = firstTab.stored();
staleTab.notifyStorage('unrelated-key');
assert.doesNotMatch(staleTab.status(), /another tab/);
staleTab.notifyStorage();
assert.match(staleTab.status(), /another tab changed/);
staleTab.set('editor_note', 'Second tab unsaved editor comments.');
assert.equal(staleTab.stored(), firstWrite);
await staleTab.import(firstWrite);
assert.equal(staleTab.visible('editor_note'), 'Second tab unsaved editor comments.');
staleTab.controls('clear').click();
assert.equal(staleTab.stored(), firstWrite);
const [, staleBackup] = await staleTab.export();
assert.equal(JSON.parse(staleBackup).fields.editor_note, 'Second tab unsaved editor comments.');
const reloaded = workbook(null, { storage: shared });
assert.equal(reloaded.visible('report'), 'First tab saved author comments.');
reloaded.set('editor_note', 'Reloaded tab editor comments.');
assert.equal(JSON.parse(reloaded.stored()).fields.editor_note, 'Reloaded tab editor comments.');
assert.equal(JSON.parse(reloaded.stored()).fields.report, 'First tab saved author comments.');
console.log('blocked print falls back and a stale tab preserves both saved and in-memory drafts');


const warnings = [];
const guarded = workbook(null, {confirm: message => { warnings.push(message); return false; }});
guarded.set('editor_note', 'Confidential editor canary');
guarded.set('report', 'Dr. Fictional Reviewer\nUniversity of Example\nreview@example.invalid\n/home/example/file\nhttps://example.invalid\nConfidential editor canary');
const findings = guarded.controls('blind-findings').textContent;
for (const hint of ['signature', 'affiliation', 'email', 'local path', 'link', 'editor text']) assert.ok(findings.includes(hint));
for (const id of ['copy-submission', 'print-submission', 'export-docx', 'export-json', 'export-md']) await guarded.controls(id).click();
assert.match(warnings[0], /clipboard history/);
assert.match(warnings[1], /headers and footers/);
assert.match(warnings[2], /file properties/);
assert.match(warnings[3], /unencrypted/);
assert.match(warnings[4], /unencrypted/);
assert.equal(guarded.downloads.length + guarded.printed.length + guarded.clipboard.length, 0);
guarded.selectAudience('editor');
assert.doesNotMatch(guarded.controls('blind-findings').textContent, /email|local path/);
staleTab.selectAudience('editor');
for (const id of ['copy-submission', 'print-submission', 'export-docx']) await staleTab.controls(id).click();
assert.equal(staleTab.downloads.length, 1); // only the earlier private recovery download
assert.equal(staleTab.printed.length + staleTab.clipboard.length, 0);
assert.match(staleTab.controls('submission-status').textContent, /cannot verify/);
console.log('double-blind warnings, audience-specific checks, cancellation and stale submission guard passed');

const password = 'fictional unique passphrase';
function enter(w, pass = password, repeat = '') {
    w.controls('backup-password').value = pass;
    w.controls('backup-repeat').value = repeat;
}
const source = workbook();
source.set('report', 'Fictional feedback 🚀');
source.set('editor_note', 'Hidden editor details');
enter(source, password, 'incorrect repeat');
await source.controls('export-encrypted').click();
assert.equal(source.downloads.length, 0);
for (let i=0; i<2; ++i) {
    enter(source, password, password);
    await source.controls('export-encrypted').click();
    assert.equal(source.controls('backup-password').value, '');
    assert.equal(source.controls('backup-repeat').value, '');
}
assert.doesNotMatch(source.stored(), /passphrase/);
const [sealedName, sealed] = source.downloads[0];
assert.equal(sealedName, 'review-workbook.referee');
const bytes = new Uint8Array(await sealed.arrayBuffer());
assert.doesNotMatch(await sealed.text(), /Fictional feedback|Hidden editor details|review_key|passphrase/);
assert.notDeepEqual(bytes, new Uint8Array(await source.downloads[1][1].arrayBuffer()));
const target = workbook();
target.set('report', 'keep existing report');
const original = target.stored();
enter(target, 'incorrect passphrase');
await target.import(sealed, sealedName);
assert.equal(target.stored(), original);
assert.match(target.status(), /incorrect passphrase/);
bytes[bytes.length - 1] ^= 1;
enter(target);
await target.import(bytes, sealedName);
assert.equal(target.stored(), original);
assert.match(target.status(), /damaged encrypted backup/);
await target.import(normalBody, sealedName);
assert.equal(target.stored(), original);
assert.match(target.status(), /invalid encrypted backup/);
const wrongReview = workbook(null, {hash:'#pr-'+'f'.repeat(24)});
enter(wrongReview);
await wrongReview.import(sealed, sealedName);
assert.match(wrongReview.status(), /wrong workbook version, review key or structure/);
enter(target);
const pendingImport = target.import(sealed, sealedName);
target.set('report', 'new edit since import started');
await pendingImport;
assert.match(target.status(), /draft changed during import/);
assert.equal(target.visible('report'), 'new edit since import started');
enter(target);
await target.import(sealed, sealedName);
assert.equal(target.visible('report'), source.visible('report'));
assert.equal(target.visible('editor_note'), source.visible('editor_note'));
assert.equal(target.controls('backup-password').value, '');
const unsupported = workbook(null, {noCrypto:true});
enter(unsupported, password, password);
await unsupported.controls('export-encrypted').click();
assert.equal(unsupported.downloads.length, 0);
assert.match(unsupported.status(), /cannot use encrypted backups/);
console.log('encrypted backup round trip, integrity, key binding, concurrent edits and fail-closed handling passed');

const temporary = workbook(normalBody);
const toggle = temporary.controls('session-only');
toggle.checked = true;
toggle.listeners.change();
temporary.set('report', 'session-only private draft');
assert.equal(temporary.stored(), normalBody);
assert.match(temporary.status(), /autosave paused/);
enter(temporary);
await temporary.import(sealed, sealedName);
assert.equal(temporary.visible('report'), source.visible('report'));
assert.equal(temporary.stored(), normalBody);
temporary.controls('clear').click();
assert.equal(temporary.visible('report'), '');
assert.equal(temporary.stored(), normalBody);
temporary.set('report', 'new review text');
toggle.checked = false;
toggle.listeners.change();
assert.equal(JSON.parse(temporary.stored()).fields.report, 'new review text');
const freshTemporary = workbook();
freshTemporary.controls('session-only').checked = true;
freshTemporary.controls('session-only').listeners.change();
freshTemporary.set('report', 'do not save');
assert.equal(freshTemporary.stored(), undefined);
console.log('session-only edits, encrypted import and clearing preserve earlier browser drafts');

const editable = workbook();
for (const [name, type] of spec) {
    if (type === 'checkbox' || name === 'study_design') continue;
    editable.set(name, 'test ' + name);
    const [clean, undo, toggle] = editable.tools(name);
    clean.click();
    assert.equal(editable.visible(name), '');
    undo.click();
    assert.equal(editable.visible(name), 'test ' + name);
    toggle.click();
    assert.match(toggle.textContent, /restore/);
    toggle.click();
    assert.equal(editable.visible(name), 'test ' + name);
}
editable.add();
const observation = editable.controls('observations').children[0];
for (const wrapper of [observation.children[1].children[0], ...observation.children.slice(2, -1)]) {
    const field = wrapper.children[0].children[0];
    const [clean, undo, toggle] = wrapper.children[1].children;
    field.value = 'fictional passage.';
    field.listeners.input();
    clean.click();
    assert.equal(field.value, '');
    undo.click();
    assert.equal(field.value, 'fictional passage.');
    toggle.click();
    assert.equal(wrapper.children[0].hidden, true);
    toggle.click();
    assert.equal(wrapper.children[0].hidden, false);
}
observation.children.at(-1).children[0].click();
const assembled = editable.visible('report');
assert.match(assembled, /^test report\n\nfictional passage\./);
assert.equal(editable.visible('editor_note'), 'test editor_note');
editable.controls('reset-plan').click();
assert.equal(editable.visible('methods'), '');
assert.equal(editable.visible('report'), assembled);
assert.equal(editable.visible('editor_note'), 'test editor_note');
assert.equal(editable.visible('disclosure'), 'test disclosure');
assert.equal(JSON.parse(editable.stored()).observations.length, 0);
const reopened = workbook(editable.stored());
reopened.set('methods', 'new notes');
reopened.controls('restore-plan').click();
assert.equal(reopened.visible('methods'), 'test methods');
assert.equal(JSON.parse(reopened.stored()).observations[0].locator, 'fictional passage.');
reopened.controls('restore-plan').click();
assert.equal(reopened.visible('methods'), 'new notes');
for (const settings of [{writeBlocked:true}, {confirm:()=>false}]) {
    const blocked = workbook(editable.stored(), settings);
    const priorPlan = blocked.contents();
    blocked.controls('restore-plan').click();
    assert.equal(blocked.contents(), priorPlan);
}
console.log('field cleanup, visibility, observations, author assembly and reversible plan reset passed');

function choose(control, value) {
    control.value = value;
    control.listeners.change();
}
const focusBook = workbook();
const mark = (book, name, status) => choose(book.tools(name)[3], status);
const jump = focusBook.controls('prompt-jump');
assert.equal(focusBook.controls('prompt-meter').value, 0);
focusBook.controls('prompt-open').click();
assert.equal(jump.value, 'question');
assert.equal(focusBook.field('question').focused, true);
assert.equal(focusBook.field('design').parentElement.parentElement.hidden, true);
assert.equal(focusBook.controls('methods').hidden, true);
assert.equal(focusBook.stored(), undefined); // Changing the view alone never writes a draft.
focusBook.set('question', 'A fictional private sample description.');
mark(focusBook, 'design', 'clear');
mark(focusBook, 'strengths', 'flag');
mark(focusBook, 'uncertainties', 'na');
assert.equal(focusBook.controls('prompt-count').textContent, '3 of 6 reviewed · 1 flagged');
focusBook.controls('prompt-open').click();
assert.equal(jump.value, 'methods');
assert.equal(focusBook.controls('methods').hidden, false);
focusBook.controls('prompt-flag').click();
assert.equal(jump.value, 'strengths');
focusBook.set('strengths', 'Check this finding against the diagram.');
assert.equal(focusBook.tools('strengths')[3].value, 'flag');
let prevented = false;
const keyEvent = {altKey:true, shiftKey:true, key:'ArrowRight', preventDefault() { prevented = true; }};
focusBook.controls('reading').listeners.keydown({...keyEvent, isComposing:true});
focusBook.controls('reading').listeners.keydown({...keyEvent, target:focusBook.field('strengths')});
assert.equal(prevented, false);
assert.equal(jump.value, 'strengths');
focusBook.controls('reading').listeners.keydown(keyEvent);
assert.ok(prevented);
assert.equal(jump.value, 'uncertainties');
focusBook.set('uncertainties', 'Follow up with a specific example.');
assert.equal(focusBook.tools('uncertainties')[3].value, '');
focusBook.controls('prompt-previous').click();
focusBook.tools('strengths')[0].click();
focusBook.controls('prompt-next').click();
choose(jump, '');
assert.equal(focusBook.controls('reading').hidden, false);
assert.equal(focusBook.controls('methods').hidden, false);
assert.equal(focusBook.field('design').parentElement.parentElement.hidden, false);
focusBook.tools('strengths')[1].click();
assert.equal(focusBook.visible('strengths'), 'Check this finding against the diagram.');
assert.equal(focusBook.tools('strengths')[3].value, 'flag');
const savedMarks = workbook(focusBook.stored());
savedMarks.controls('prompt-resume').click();
assert.equal(savedMarks.controls('prompt-jump').value, 'strengths');
assert.equal(savedMarks.tools('design')[3].value, 'clear');
savedMarks.set('methods', 'Review the model.');
mark(savedMarks, 'ethics', 'na');
assert.equal(savedMarks.controls('prompt-open').disabled, true);
assert.equal(savedMarks.controls('prompt-flag').disabled, false);
mark(savedMarks, 'strengths', '');
assert.equal(savedMarks.controls('prompt-meter').value, 6);
assert.equal(savedMarks.controls('prompt-flag').disabled, true);
console.log('focused prompts preserve shared notes, keyboard navigation, undo and private progress');

const tracker = workbook();
mark(tracker, 'question', 'na');
tracker.controls('reset-plan').click();
assert.equal(tracker.controls('prompt-meter').value, 0);
assert.equal(JSON.parse(tracker.stored()).previous_plan.review_marks.question, 'na');
tracker.controls('restore-plan').click();
assert.equal(tracker.tools('question')[3].value, 'na');
tracker.set('report', 'Author-facing feedback on the research question.');
tracker.set('editor_note', 'Editor-only feedback on the research question.');
tracker.set('ethics', 'A private fictional note on study consent.');
mark(tracker, 'ethics', 'flag');
tracker.controls('reset-plan').click();
enter(tracker, password, password);
await tracker.controls('export-encrypted').click();
const restoredTracker = workbook();
enter(restoredTracker);
const [trackerFile, trackerBlob] = tracker.downloads[0];
await restoredTracker.import(trackerBlob, trackerFile);
restoredTracker.controls('restore-plan').click();
assert.equal(restoredTracker.tools('ethics')[3].value, 'flag');
assert.equal(restoredTracker.visible('ethics'), 'A private fictional note on study consent.');
restoredTracker.controls('prompt-resume').click();
assert.equal(restoredTracker.controls('prompt-jump').value, 'ethics');
for (const audience of ['authors', 'editor']) {
    restoredTracker.selectAudience(audience);
    await restoredTracker.controls('copy-submission').click();
    assert.doesNotMatch(restoredTracker.clipboard.at(-1), /private fictional note|flagged|not applicable|review_marks/);
    assert.doesNotMatch(restoredTracker.clipboard.at(-1), audience === 'authors' ? /Editor-only/ : /Author-facing/);
}
restoredTracker.controls('reset-plan').click();
restoredTracker.selectAudience('authors');
restoredTracker.set('report', 'Copied A PRIVATE fictional note on study consent.');
assert.match(restoredTracker.controls('blind-findings').textContent, /possible private/);
assert.doesNotMatch(restoredTracker.controls('blind-findings').textContent, /study consent/);
console.log('private marks survive plan swaps and encrypted backups while report audiences remain separate');

const guardedMarks = workbook();
guardedMarks.set('report', 'Keep the earlier draft');
const priorMarks = guardedMarks.stored();
for (const bad of [{last_prompt:'report'}, {review_marks:[]}, {review_marks:{question:true}},
    {review_marks:{ethics:'unknown'}}, {review_marks:{editor_note:'flag'}},
    {previous_plan:{fields:{}, observations:[], review_marks:{design:'__proto__'}}}]) {
    await guardedMarks.import(JSON.stringify({...base, ...bad}));
    assert.match(guardedMarks.status(), /import rejected/);
    assert.equal(guardedMarks.stored(), priorMarks);
}
guardedMarks.controls('session-only').checked = true;
guardedMarks.controls('session-only').listeners.change();
mark(guardedMarks, 'design', 'clear');
assert.equal(guardedMarks.stored(), priorMarks);
assert.equal(JSON.parse(guardedMarks.contents()).review_marks.design, 'clear');
console.log('invalid progress metadata fails closed and private review marks respect session-only mode');
