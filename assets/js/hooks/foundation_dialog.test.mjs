import test from 'node:test';
import assert from 'node:assert/strict';
import { FoundationDialog } from './foundation_dialog.js';

function setup({pending = false, open = true, dismiss = true} = {}) {
  const events = [];
  const listeners = new Map();
  const opener = {isConnected: true, closest: () => null, focus() { document.activeElement = this; }};
  globalThis.document = {activeElement: opener, body: {}, getElementById: () => null, querySelector: () => null};
  globalThis.requestAnimationFrame = (callback) => callback();
  const button = {click: () => events.push('dismiss')};
  const dialog = {
    dataset: {pending: String(pending), open: String(open), dismissEvent: 'cancel'},
    open: false,
    matches: () => true,
    hasAttribute: () => false,
    querySelector: () => dismiss ? button : null,
    addEventListener(name, callback) { listeners.set(name, callback); },
    removeEventListener(name) { listeners.delete(name); },
    showModal() { this.open = true; events.push('open'); },
    close() { this.open = false; events.push('close'); },
  };
  const hook = {...FoundationDialog, el: dialog, pushEvent: name => events.push(name)};
  hook.mounted();
  function cancel(target = dialog) {
    const event = {target, prevented: false, preventDefault() { this.prevented = true; }};
    listeners.get('cancel')(event);
    return event;
  }
  return {hook, dialog, events, listeners, opener, cancel};
}

test('mount opens once and Escape invokes the server-bound dismiss button', () => {
  const {hook, events, cancel} = setup();
  hook.updated();
  assert.ok(cancel().prevented);
  assert.deepEqual(events, ['open', 'dismiss']);
});

test('server-open state controls modal across repeated LiveView patches', () => {
  const {hook, dialog, events} = setup({open: false});
  assert.equal(dialog.open, false);
  dialog.dataset.open = 'true';
  hook.updated();
  hook.updated();
  dialog.dataset.open = 'false';
  hook.updated();
  assert.deepEqual(events, ['open', 'close']);
});

test('pending confirmation and a nested native cancel cannot close the parent', () => {
  const {events, cancel} = setup({pending: true});
  assert.ok(cancel().prevented);
  assert.equal(cancel({}).prevented, false);
  assert.deepEqual(events, ['open']);
});

test('server-only dismiss events and cleanup preserve the original focus', () => {
  const {hook, events, opener, listeners, cancel} = setup({dismiss: false});
  cancel();
  document.activeElement = document.body;
  hook.destroyed();
  assert.deepEqual(events, ['open', 'cancel', 'close']);
  assert.equal(document.activeElement, opener);
  assert.equal(listeners.size, 0);
});
