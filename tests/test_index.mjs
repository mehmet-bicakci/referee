import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const html = fs.readFileSync(new URL('../Index Tools/Source/index.html', import.meta.url), 'utf8');
const [, script] = html.match(/<script>([\s\S]*?)<\/script>/);
const displayKey = 'peer-review-index:lowercase-metadata';
const title = 'An Étude on DNA';
const venue = 'Journal of DNA Methods';
const id = 'MS-EXAMPLE-001';
const path = 'New Reviews/Fictional Case/Review #1.PDF';
const record = {
    key: 'example', year: null, title, venue, id, kind: 'Journal', status: 'Assigned',
    sources: [{ path }], dates: [], notes: [], recommendations: [],
    workflow: { state: 'open', due_date: '2027-01-19', timezone: 'UTC', review_key: 'Fictional-Key' },
};
const undated = {
    ...record, key: 'undated', title: '', id: 'MS-EXAMPLE-002',
    workflow: { state: 'open' }, sources: [],
};

class Node {
    children = [];
    attributes = {};
    listeners = {};
    textContent = '';
    className = '';
    value = '';
    checked = false;
    hidden = false;

    append(...items) { this.children.push(...items); }
    replaceChildren(...items) { this.children = items; }
    setAttribute(name, value) { this.attributes[name] = value; }
    addEventListener(name, handler) { this.listeners[name] = handler; }
    dispatch(name) { this.listeners[name](); }
}

function index({ storage = new Map(), storageBlocked = false } = {}) {
    const ids = new Map([...html.matchAll(/\bid="([^"]+)"/g)].map(([, id]) => [id, new Node()]));
    const data = JSON.stringify({ rows: [record, undated], shared: [], updated: '2026-12-03T00:00:00Z' });
    ids.get('index-data').textContent = data;
    const classes = new Set();
    const document = {
        getElementById: id => ids.get(id),
        createElement: () => new Node(),
        documentElement: { classList: {
            toggle(name, enabled) { enabled ? classes.add(name) : classes.delete(name); },
        } },
    };
    const sandbox = { document };
    Object.defineProperty(sandbox, 'localStorage', {
        get() {
            if (storageBlocked) throw Error('unavailable storage');
            return {
                getItem: key => storage.get(key) ?? null,
                setItem: (key, value) => storage.set(key, value),
            };
        },
    });
    vm.runInNewContext(script, sandbox);
    const preference = ids.get('lowercase-metadata');
    const records = ids.get('records');
    const search = ids.get('search');
    return {
        ids, classes, data, preference, records, search,
        setLowercase(value) {
            preference.checked = value;
            preference.dispatch('change');
        },
        filter(value) {
            search.value = value;
            search.dispatch('input');
        },
    };
}

test('lowercase affects only title and venue display in the table and both open lists', () => {
    const page = index();
    assert.match(html, /\.lowercase-metadata\s+\.metadata-text\s*\{\s*text-transform\s*:\s*lowercase\s*\}/);
    assert.equal(page.preference.checked, false);
    assert.equal(page.classes.has('lowercase-metadata'), false);

    const [entry] = page.records.children;
    const [, paper, publication] = entry.children;
    const dated = page.ids.get('open-reviews').children[0];
    const undated = page.ids.get('open-undated').children[0];
    const values = [paper.children[0], publication.children[0], dated.children[0], dated.children[2], undated.children[2]];
    page.setLowercase(true);
    assert.equal(page.classes.has('lowercase-metadata'), true);
    assert.ok(values.every(node => node.className.split(' ').includes('metadata-text')));
    assert.deepEqual(values.map(node => node.textContent), [title, venue, title, venue, venue]);
    assert.equal(paper.children[1].textContent, id);
    assert.equal(undated.children[0].textContent, 'MS-EXAMPLE-002');
    for (const identifier of [paper.children[1], undated.children[0]]) {
        assert.ok(!identifier.className.includes('metadata-text'));
    }
    assert.equal(page.ids.get('index-data').textContent, page.data);
    page.setLowercase(false);
    assert.equal(page.classes.has('lowercase-metadata'), false);
});

test('toggling preserves active search, expanded evidence, and exact file and workbook links', () => {
    const page = index();
    page.filter('ETUDE ms-example-001 JOURNAL filethatdoesnotexist');
    assert.equal(page.records.children.length, 0);
    page.filter('ETUDE ms-example-001 JOURNAL');
    assert.equal(page.records.children.length, 2);
    const [entry, detail] = page.records.children;
    const [evidenceButton, workbookLink] = entry.children[5].children;
    const fileLink = detail.children[0].children[0].children[0].children[0];
    evidenceButton.dispatch('click');
    page.setLowercase(true);
    assert.equal(page.search.value, 'ETUDE ms-example-001 JOURNAL');
    assert.equal(page.records.children[1], detail);
    assert.equal(detail.hidden, false);
    assert.equal(evidenceButton.attributes['aria-expanded'], 'true');
    assert.equal(evidenceButton.attributes['aria-label'], 'evidence for ' + title);
    assert.equal(fileLink.textContent, 'Review #1.PDF');
    assert.equal(fileLink.title, path);
    assert.equal(fileLink.href, 'New%20Reviews/Fictional%20Case/Review%20%231.PDF');
    assert.equal(workbookLink.href, 'Index%20Tools/Source/reviewer_helper.html#Fictional-Key');
});

test('only the preference value is persisted and it is restored on reload', () => {
    const storage = new Map();
    index({ storage }).setLowercase(true);
    assert.deepEqual([...storage], [[displayKey, '1']]);
    const reloaded = index({ storage });
    assert.equal(reloaded.preference.checked, true);
    assert.ok(reloaded.classes.has('lowercase-metadata'));
    reloaded.setLowercase(false);
    assert.equal(index({ storage }).preference.checked, false);
});

test('the preference still works when browser storage is blocked', () => {
    const page = index({ storageBlocked: true });
    assert.equal(page.preference.checked, false);
    page.setLowercase(true);
    assert.ok(page.classes.has('lowercase-metadata'));
    page.setLowercase(false);
    assert.ok(!page.classes.has('lowercase-metadata'));
});
