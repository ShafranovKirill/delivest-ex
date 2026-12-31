import test from 'node:test';
import assert from 'node:assert/strict';
import { FoundationColumns } from './foundation_columns.js';

function setup(store, staff, list, {minOne = false, secondary = false, blocked = false} = {}) {
  const cells = new Map(['name', 'status'].map((key) => [key, {hidden: false, visible: true, classList: {toggle(name, value) { cells.get(key)[name === 'foundation-column-hidden' ? 'hidden' : 'visible'] = value; }}}]));
  const inputs = ['name', 'status'].map((key) => ({dataset: {column: key}, checked: key === 'name' || !secondary, disabled: !minOne && key === 'name'}));
  const listeners = new Map();
  const selectors = [];
  const el = {dataset: {staffId: staff, listId: list, tableId: 'table', minOne: String(minOne)}, querySelectorAll: () => inputs, addEventListener: (name, fn) => listeners.set(name, fn), removeEventListener: (name) => listeners.delete(name)};
  const tableRoot = {};
  const table = {parentElement: tableRoot, querySelectorAll: (selector) => {
    selectors.push(selector);
    return [cells.get(selector.match(/"(.*?)"/)[1])];
  }};
  globalThis.CSS = {escape: (key) => key};
  globalThis.localStorage = {getItem: (key) => { if (blocked) throw new Error('blocked'); return store.get(key) ?? null; }, setItem: (key, value) => { if (blocked) throw new Error('blocked'); store.set(key, value); }};
  globalThis.document = {body: {}, getElementById: () => table};
  globalThis.MutationObserver = class {
    constructor(fn) { this.fn = fn; this.targets = []; }
    observe(target, options) { this.targets.push({target, options}); }
    disconnect() { this.disconnected = true; }
  };
  const hook = {el, ...FoundationColumns};
  hook.mounted();
  return {hook, cells, inputs, listeners, tableRoot, selectors};
}

test('observer watches only its table and reapplies streamed rows', () => {
  const state = setup(new Map(), 's1', 'clients', {minOne: true});
  assert.equal(state.hook.observer.targets[0].target, state.tableRoot);
  assert.deepEqual(state.hook.observer.targets[0].options, {childList: true, subtree: true});
  assert.ok(state.selectors.every(selector => selector.startsWith(':scope > thead > tr > [data-column=')));
  state.inputs[1].checked = false;
  state.listeners.get('change')({stopPropagation() {}});
  state.hook.observer.fn();
  assert.equal(state.cells.get('status').hidden, true);
  state.hook.destroyed();
  assert.equal(state.hook.observer.disconnected, true);
});

test('visible columns persist by staff and list, and reapply after a server patch', () => {
  const store = new Map();
  let state = setup(store, 's1', 'products');
  state.inputs[1].checked = false;
  state.listeners.get('change')();
  assert.deepEqual(JSON.parse(store.get('staff-columns:s1:products')), ['name']);
  assert.equal(state.cells.get('status').hidden, true);
  state.hook.updated();
  assert.equal(state.cells.get('status').hidden, true);
  state.hook.destroyed();
  state = setup(store, 's1', 'products');
  assert.equal(state.inputs[1].checked, false);
  state.hook.destroyed();
  state = setup(store, 's2', 'products');
  assert.equal(state.inputs[1].checked, true);
  state.hook.destroyed();
  state = setup(store, 's1', 'orders');
  assert.equal(state.inputs[1].checked, true);
  state.hook.destroyed();
});

test('blocked browser storage does not break column display', () => {
  const state = setup(new Map(), 's1', 'products', {blocked: true});
  state.inputs[1].checked = false;
  assert.doesNotThrow(() => state.listeners.get('change')());
  assert.equal(state.cells.get('status').hidden, true);
  state.hook.destroyed();
});

test('legacy optional-only and empty arrays retain default columns', () => {
  for (const saved of [[], ['status'], ['name', 'status']]) {
    const store = new Map([['staff-columns:s1:products', JSON.stringify(saved)]]);
    const state = setup(store, 's1', 'products', {minOne: true, secondary: true});
    assert.equal(state.inputs[0].checked, true);
    assert.equal(state.inputs[1].checked, saved.includes('status'));
    state.hook.destroyed();
  }
});

test('version two permits only an optional column and rejects empty or invalid selections', () => {
  const key = 'staff-columns:s1:products';
  const store = new Map([[key, JSON.stringify({version: 2, visible: ['status']})]]);
  let state = setup(store, 's1', 'products', {minOne: true, secondary: true});
  assert.equal(state.inputs[0].checked, false);
  assert.equal(state.inputs[1].checked, true);
  assert.equal(state.inputs[1].disabled, true);
  state.inputs[1].checked = false;
  state.listeners.get('change')();
  assert.equal(state.inputs[1].checked, true);
  state.inputs[0].checked = true;
  state.listeners.get('change')();
  assert.equal(state.inputs[1].disabled, false);
  state.inputs[1].checked = false;
  state.listeners.get('change')();
  assert.deepEqual(JSON.parse(store.get(key)), {version: 2, visible: ['name']});
  state.hook.destroyed();
  state = setup(store, 's1', 'products', {minOne: true, secondary: true});
  assert.equal(state.inputs[0].checked, true);
  assert.equal(state.inputs[1].checked, false);
  state.hook.destroyed();
  for (const bad of [{version: 2, visible: []}, {version: 2, visible: ['unknown']}, {version: 2, visible: 'status'}]) {
    store.set(key, JSON.stringify(bad));
    state = setup(store, 's1', 'products', {minOne: true, secondary: true});
    assert.equal(state.inputs[0].checked, true);
    state.hook.destroyed();
  }
});

test('version two keeps fixed columns and honors saved visibility without min-one', () => {
  const key = 'staff-columns:s1:zones';
  const store = new Map([[key, JSON.stringify({version: 2, visible: ['name']})]]);
  let state = setup(store, 's1', 'zones');
  assert.equal(state.inputs[0].checked, true);
  assert.equal(state.inputs[1].checked, false);
  state.hook.destroyed();
  store.set(key, JSON.stringify({version: 2, visible: ['status']}));
  state = setup(store, 's1', 'zones');
  assert.equal(state.inputs[0].checked, true);
  assert.equal(state.inputs[1].checked, true);
  state.hook.destroyed();
});
