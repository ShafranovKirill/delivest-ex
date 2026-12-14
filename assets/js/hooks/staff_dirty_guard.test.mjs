import test from 'node:test';
import assert from 'node:assert/strict';
import {StaffDirtyGuard} from './staff_dirty_guard.js';

function setup() {
  const handlers = new Map();
  const add = (prefix) => (name, fn) => handlers.set(`${prefix}:${name}`, fn);
  const remove = (prefix) => (name) => handlers.delete(`${prefix}:${name}`);
  const form = {id: 'settings-form', fields: [['name', 'Original']], isConnected: true, closest: () => null, querySelector: () => null};
  const button = {dataset: {staffSave: 'edit'}, form, disabled: false};
  globalThis.File = class File {};
  globalThis.FormData = class FormData { constructor(target) { this.fields = target.fields; } [Symbol.iterator]() { return this.fields[Symbol.iterator](); } };
  globalThis.MutationObserver = class MutationObserver { observe() {} disconnect() {} };
  const location = {href: 'http://localhost/staff/b/main/loyalty', origin: 'http://localhost', pathname: '/staff/b/main/loyalty', search: '', hash: '', assign(to) {this.assigned = to;}};
  globalThis.window = {location, addEventListener: add('window'), removeEventListener: remove('window')};
  globalThis.document = {body: {}, querySelectorAll: (selector) => selector === 'button[data-staff-save]' ? [button] : selector === 'form[data-staff-dirty]' ? [form] : [], getElementById: () => form, addEventListener: add('document'), removeEventListener: remove('document'), dispatchEvent: (event) => handlers.get(`document:${event.type}`)?.(event)};
  globalThis.history = {pushState: (_state, _title, to) => {location.pathname = to;}};
  const dialog = {open: false, showModal() {this.open = true;}, close() {this.open = false;}};
  const stay = {addEventListener: add('stay'), removeEventListener: remove('stay')};
  const leave = {addEventListener: add('leave'), removeEventListener: remove('leave')};
  const saveLeave = {hidden: true, addEventListener: add('saveLeave'), removeEventListener: remove('saveLeave')};
  const hook = {el: {querySelector: (selector) => ({'#staff-unsaved-dialog': dialog, '#staff-unsaved-save': saveLeave, '#staff-unsaved-stay': stay, '#staff-unsaved-leave': leave})[selector]}, ...StaffDirtyGuard};
  hook.mounted();
  return {hook, handlers, form, button, dialog, location, saveLeave};
}

function linkEvent() {
  const link = {href: 'http://localhost/staff/settings', target: '', hasAttribute: () => false, matches: () => false};
  return {button: 0, target: {closest: () => link}, prevented: false, preventDefault() {this.prevented = true;}, stopImmediatePropagation() {}};
}

test('dirty staff form blocks scope navigation until confirmed', () => {
  const {hook, handlers, form, dialog, location} = setup();
  form.fields = [['name', 'Changed']];
  const event = linkEvent();
  handlers.get('document:click')(event);
  assert.equal(event.prevented, true);
  assert.equal(dialog.open, true);
  handlers.get('stay:click')();
  assert.equal(dialog.open, false);
  assert.equal(location.assigned, undefined);
  handlers.get('document:click')(linkEvent());
  handlers.get('leave:click')();
  assert.equal(location.assigned, '/staff/settings');
  hook.destroyed();
});

test('opt-in save button follows dirty, pending, failed and saved states', () => {
  const {hook, handlers, form, button} = setup();
  assert.equal(button.disabled, true);
  form.fields = [['name', 'Changed']];
  handlers.get('document:input')({target: {closest: () => form}});
  assert.equal(button.disabled, false);
  handlers.get('document:submit')({target: form});
  assert.equal(button.disabled, true);
  handlers.get('window:phx:page-loading-stop')();
  assert.equal(button.disabled, false);
  handlers.get('window:phx:staff:form-saved')({detail: {id: form.id}});
  assert.equal(button.disabled, true);
  hook.destroyed();
});

test('Phoenix patches refresh save button after programmatic field changes', () => {
  const {hook, handlers, form, button} = setup();
  assert.equal(button.disabled, true);

  form.fields = [['name', 'Moved by map']];
  assert.equal(button.disabled, true);
  document.dispatchEvent({type: 'phx:update'});
  assert.equal(button.disabled, false);

  form.fields = [['name', 'Original']];
  document.dispatchEvent({type: 'phx:update'});
  assert.equal(button.disabled, true);

  hook.destroyed();
  assert.equal(handlers.has('document:phx:update'), false);
});

test('failed save rearms only the submitted dirty form without replacing its baseline', () => {
  const {hook, handlers, form, button} = setup();
  form.fields = [['name', 'Changed']];
  handlers.get('document:input')({target: {closest: () => form}});
  handlers.get('document:submit')({target: form});
  assert.equal(button.disabled, true);

  handlers.get('window:phx:staff:form-failed')({detail: {id: 'another-form'}});
  assert.equal(button.disabled, true);
  handlers.get('window:phx:staff:form-failed')({detail: {id: form.id}});
  assert.equal(button.disabled, false);
  assert.equal(hook.dirty(), true);

  hook.destroyed();
  assert.equal(handlers.has('window:phx:staff:form-failed'), false);
});

test('field error anchor and hash history do not trigger unsaved dialog', () => {
  const {hook, handlers, form, dialog, location} = setup();
  form.fields = [['name', 'Changed']];
  const link = {href: 'http://localhost/staff/b/main/loyalty#settings_name', target: '', hasAttribute: () => false};
  const event = {button: 0, target: {closest: () => link}, preventDefault() {this.prevented = true;}, stopImmediatePropagation() {}};
  handlers.get('document:click')(event);
  assert.equal(event.prevented, undefined);
  assert.equal(dialog.open, false);
  location.hash = '#settings_name';
  handlers.get('window:popstate')({stopImmediatePropagation() {throw new Error('hash-only navigation was blocked');}});
  assert.equal(dialog.open, false);
  hook.destroyed();
});

test('branch settings preserve an offline draft and retry without clearing it on rejection', () => {
  const {hook, handlers, form, dialog} = setup();
  const name = 'branch_form[name]';
  const original = [[name, 'Original']];
  const count = {textContent: '0'};
  const offline = {hidden: true};
  const save = {disabled: false};
  const panel = {
    hidden: true,
    querySelector: selector => selector === '[data-staff-settings-count]' ? count : offline,
    querySelectorAll: () => [save],
  };
  let focused = false;
  form.dataset = {staffSettings: 'branch_form'};
  form.querySelector = selector => selector === '[data-staff-settings-panel]' ? panel : null;
  form.querySelectorAll = () => [{
    closest: () => null,
    focus() { focused = true; },
    scrollIntoView() {},
  }];
  form.reset = () => { form.fields = original; };
  form.fields = original;
  globalThis.requestAnimationFrame = callback => callback();
  hook.baselines.delete(form);
  hook.updated();

  form.fields = [[name, 'Draft']];
  handlers.get('document:input')({target: {closest: () => form}});
  assert.equal(count.textContent, '1');
  assert.equal(panel.hidden, false);

  hook.disconnected();
  let blocked = false;
  handlers.get('document:submit')({target: form, preventDefault() { blocked = true; }, stopImmediatePropagation() {}});
  assert.equal(blocked, true);
  assert.equal(save.disabled, true);
  assert.equal(offline.hidden, false);
  assert.equal(hook.dirty(), true);
  handlers.get('document:click')(linkEvent());
  assert.equal(dialog.open, true);
  handlers.get('stay:click')();

  hook.reconnected();
  assert.equal(save.disabled, false);
  handlers.get('document:submit')({target: form});
  assert.equal(save.disabled, true);
  handlers.get('window:phx:staff:form-saved')({detail: {}});
  assert.equal(save.disabled, true);
  assert.equal(hook.dirty(), true);
  handlers.get('window:phx:staff:form-failed')({detail: {id: form.id}});
  assert.equal(focused, true);
  assert.equal(save.disabled, false);
  assert.deepEqual(form.fields, [[name, 'Draft']]);
  assert.equal(hook.dirty(), true);

  handlers.get('window:phx:staff:settings-reset')({detail: {id: form.id}});
  assert.equal(panel.hidden, true);
  assert.equal(count.textContent, '0');
  assert.deepEqual(form.fields, original);
  hook.destroyed();
  delete globalThis.requestAnimationFrame;
});

test('successful save clears dirty state and back navigation is guarded before save', () => {
  const {hook, handlers, form, dialog, location} = setup();
  form.fields = [['name', 'Changed']];
  location.pathname = '/staff/b/main/orders';
  handlers.get('window:popstate')({stopImmediatePropagation() {}});
  assert.equal(dialog.open, true);
  handlers.get('stay:click')();
  handlers.get('document:submit')({target: form});
  handlers.get('window:phx:page-loading-stop')();
  const stillDirty = linkEvent();
  handlers.get('document:click')(stillDirty);
  assert.equal(stillDirty.prevented, true);
  handlers.get('stay:click')();
  handlers.get('window:phx:staff:form-saved')({detail: {}});
  const click = linkEvent();
  handlers.get('document:click')(click);
  assert.equal(click.prevented, false);
  form.fields = [['name', 'Changed again']];
  const rearmed = linkEvent();
  handlers.get('document:click')(rearmed);
  assert.equal(rearmed.prevented, true);
  hook.destroyed();
});

test('closing a sheet with a dirty form waits for confirmation and can be cancelled', () => {
  const {hook, handlers, form, dialog} = setup();
  let closes = 0;
  const request = (contains) => {
    const event = {
      type: 'staff:request-close',
      detail: {container: {contains}, close: () => { closes += 1; }},
      preventDefault() { this.prevented = true; },
    };
    document.dispatchEvent(event);
    return event.prevented;
  };
  form.fields = [['name', 'Changed']];

  assert.equal(request(() => false), undefined);
  assert.equal(request((candidate) => candidate === form), true);
  assert.equal(dialog.open, true);
  handlers.get('stay:click')();
  assert.equal(closes, 0);
  assert.equal(request(() => true), true);
  handlers.get('leave:click')();
  assert.equal(closes, 1);
  assert.equal(dialog.open, false);
  hook.destroyed();
});

test('confirmed stage-four sheet patch replays the original link', () => {
  const {hook, handlers, form, dialog, location} = setup();
  form.fields = [['name', 'Changed']];
  document.querySelector = () => ({});
  let clicks = 0;
  const link = {
    href: 'http://localhost/staff/roles',
    target: '',
    hasAttribute: () => false,
    matches: (selector) => selector === '.staff-stage-four [data-phx-link="patch"]',
    click() { clicks++; handlers.get('document:click')(patchEvent()); },
  };
  const patchEvent = () => ({
    button: 0,
    target: {closest: () => link},
    preventDefault() {},
    stopImmediatePropagation() {},
  });

  handlers.get('document:click')(patchEvent());
  assert.equal(dialog.open, true);
  handlers.get('stay:click')();
  assert.equal(clicks, 0);
  handlers.get('document:click')(patchEvent());
  handlers.get('leave:click')();
  assert.equal(clicks, 1);
  assert.equal(dialog.open, false);
  assert.equal(location.assigned, undefined);
  hook.destroyed();
});

test('pending batch changes guard navigation even when the edited row has been removed', () => {
  const {hook, handlers, dialog} = setup();
  const query = document.querySelectorAll;
  const batch = {};
  document.querySelectorAll = selector => selector === '[data-staff-pending="true"]' ? [batch] : query(selector);
  assert.equal(hook.dirty({contains: () => false}), false);
  handlers.get('document:click')(linkEvent());
  assert.equal(dialog.open, true);
  handlers.get('stay:click')();
  document.querySelectorAll = query;
  assert.equal(hook.dirty(), false);
  hook.destroyed();
});

test('saving a batch resets only the forms in that batch', () => {
  const {hook, handlers, form} = setup();
  form.fields = [['name', 'Changed']];
  const batch = {contains: () => false};
  document.getElementById = () => batch;
  const saved = () => handlers.get('window:phx:staff:form-saved')({detail: {group: 'products'}});
  saved();
  assert.equal(hook.dirty(), true);
  batch.contains = candidate => candidate === form;
  saved();
  assert.equal(hook.dirty(), false);
  hook.destroyed();
});

test('overlapping saves acknowledge only the corresponding form and preserve unsaved input', () => {
  const {hook, handlers, form: branch, button: branchSave} = setup();
  const common = {id: 'common-bonuses-form', fields: [['rate', '10']]};
  const commonSave = {dataset: {staffSave: 'edit'}, form: common};
  document.querySelectorAll = selector => {
    if (selector === 'form[data-staff-dirty]') return [branch, common];
    if (selector === 'button[data-staff-save]') return [branchSave, commonSave];
    return [];
  };
  hook.capture();
  branch.fields = [['name', 'Updated']];
  common.fields = [['rate', '0']];
  handlers.get('document:submit')({target: branch});
  handlers.get('document:submit')({target: common});
  assert.equal(branchSave.disabled, true);
  assert.equal(commonSave.disabled, true);
  handlers.get('window:phx:page-loading-stop')({detail: {kind: 'element', target: branch}});
  assert.equal(commonSave.disabled, true);
  handlers.get('window:phx:staff:form-saved')({detail: {id: branch.id}});
  assert.equal(commonSave.disabled, true);
  handlers.get('window:phx:staff:form-failed')({detail: {id: common.id}});
  assert.equal(branchSave.disabled, true);
  assert.equal(commonSave.disabled, false);
  assert.equal(hook.dirty({contains: candidate => candidate === common}), true);
  assert.equal(hook.dirty({contains: candidate => candidate === branch}), false);
  hook.destroyed();
});

function editableForm() {
  const state = setup();
  const {form, button, handlers} = state;
  form.dataset = {staffDirty: 'save'};
  Object.assign(button, {type: 'submit', getClientRects: () => [{}]});
  Object.assign(form, {elements: [button], reportValidity: () => true,
    requestSubmit(submitter) {
      assert.equal(submitter, button);
      handlers.get('document:submit')({target: form});
    }
  });
  form.fields = [['name', 'Changed']];
  handlers.get('document:input')({target: {closest: () => form}});
  return state;
}

test('save and leave follows the original destination only after the form confirms success', () => {
  const {hook, handlers, form, dialog, location, saveLeave} = editableForm();
  handlers.get('document:click')(linkEvent());
  assert.equal(saveLeave.hidden, false);
  handlers.get('saveLeave:click')();
  assert.equal(dialog.open, false);
  assert.equal(location.assigned, undefined);
  handlers.get('window:phx:staff:form-saved')({detail: {id: 'other-form'}});
  assert.equal(location.assigned, undefined);
  handlers.get('window:phx:staff:form-saved')({detail: {id: form.id}});
  assert.equal(location.assigned, '/staff/settings');
  hook.destroyed();
});

test('failed or invalid save keeps the draft and cancels queued navigation', () => {
  const {hook, handlers, form, location} = editableForm();
  handlers.get('document:click')(linkEvent());
  handlers.get('saveLeave:click')();
  handlers.get('window:phx:staff:form-failed')({detail: {id: form.id}});
  assert.equal(location.assigned, undefined);
  assert.equal(hook.dirty(), true);
  form.reportValidity = () => false;
  handlers.get('document:click')(linkEvent());
  handlers.get('saveLeave:click')();
  assert.equal(hook.dirty(), true);
  handlers.get('window:phx:staff:form-saved')({detail: {id: form.id}});
  assert.equal(location.assigned, undefined);
  hook.destroyed();
});

test('save and leave is absent for ambiguous drafts and unavailable actions', () => {
  const {hook, handlers, form, button, saveLeave} = editableForm();
  const assertHidden = () => {
    handlers.get('document:click')(linkEvent());
    assert.equal(saveLeave.hidden, true);
    handlers.get('stay:click')();
  };
  form.dataset.staffDirty = '';
  assertHidden();
  form.dataset.staffDirty = 'save';
  button.disabled = true;
  assertHidden();
  button.disabled = false;
  const query = document.querySelectorAll;
  const second = {fields: [], dataset: {}};
  document.querySelectorAll = selector => selector === 'form[data-staff-dirty]' ? [form, second] : query(selector);
  hook.capture();
  second.fields = [['another', 'new']];
  assertHidden();
  hook.destroyed();
});

test('a completed LiveView validation reply without a success event keeps the draft', async () => {
  const {hook, handlers, form, button, location} = editableForm();
  handlers.get('document:click')(linkEvent());
  handlers.get('saveLeave:click')();
  handlers.get('document:phx:push')({target: form, detail: {eventType: 'submit', loadingComplete: Promise.resolve()}});
  await Promise.resolve();
  assert.equal(button.disabled, false);
  assert.equal(hook.dirty(), true);
  handlers.get('window:phx:staff:form-saved')({detail: {id: form.id}});
  assert.equal(location.assigned, undefined);
  hook.destroyed();
});
