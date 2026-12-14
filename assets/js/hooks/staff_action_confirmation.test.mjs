import test from "node:test";
import assert from "node:assert/strict";
import { bindStaffActionConfirmation } from "./staff_action_confirmation.js";

import { FoundationDialog } from "./foundation_dialog.js";

function fixture({ nested = false } = {}) {
  globalThis.window = new EventTarget();
  globalThis.document = new EventTarget();
  globalThis.location = { href: "https://example.test/staff/orders" };
  globalThis.MouseEvent = class extends Event {
    constructor(type, init) {
      super(type, init);
      this.ctrlKey = init.ctrlKey;
    }
  };
  document.body = {};
  document.querySelector = () => null;
  document.getElementById = () => null;
  const scope = Object.assign(new EventTarget(), { contains: () => true });
  const cancel = new EventTarget();
  const confirm = new EventTarget();
  const attrs = new Map(Object.entries({
    "data-confirm": "Continue?", "data-method": "delete", "phx-target": "3", "phx-value-id": "record",
  }));
  const control = {
    isConnected: true, closest: selector => selector === "dialog:modal" && nested ? {} : null, matches: () => false,
    focus: () => { document.activeElement = control; },
    getAttributeNames: () => [...attrs.keys()],
    getAttribute: name => attrs.get(name), hasAttribute: name => attrs.has(name),
    removeAttribute: name => attrs.delete(name), setAttribute: (name, value) => attrs.set(name, value),
    dispatchEvent: event => events.push([Object.fromEntries(attrs), event.ctrlKey]),
  };
  const events = [];
  const message = {};
  let resolveModule;
  let loads = 0;
  const modulePromise = new Promise(resolve => { resolveModule = resolve; });
  const reactCancel = new EventTarget();
  reactCancel.addEventListener("click", () => cancel.dispatchEvent(new Event("click")));
  const hook = {
    ...FoundationDialog,
    el: { closest: () => scope, dataset: {} },
    dialog: {
      querySelector: key => key === "p" ? message : confirm,
      open: false,
      showModal() { this.open = true; document.activeElement = cancel; },
      close() { this.open = false; document.activeElement = document.body; },
    },
    dismissButton: () => cancel,
    loadConfirmModule() { loads++; return modulePromise; },
  };
  const release = bindStaffActionConfirmation(hook);
  const click = () => {
    const event = new Event("click", { cancelable: true });
    const target = { closest: () => control };
    Object.defineProperties(event, {
      target: { value: target }, button: { value: 0 }, ctrlKey: { value: true },
    });
    document.dispatchEvent(event);
    return event.defaultPrevented;
  };
  const intent = type => {
    const event = new Event(type);
    Object.defineProperty(event, "target", { value: { closest: () => control } });
    scope.dispatchEvent(event);
  };
  const load = async () => {
    resolveModule({ mountConfirmation() {
      document.activeElement = reactCancel;
      return { unmount() { document.activeElement = document.body; } };
    } });
    await modulePromise;
  };
  return { attrs, events, click, message, cancel, confirm, release, control, hook, reactCancel,
    intent, load, loads: () => loads };
}

test("cancel aborts and confirm executes exactly once preserving method, target, ID and modifier", () => {
  const ui = fixture();
  assert.ok(ui.click());
  assert.equal(ui.message.textContent, "Continue?");
  ui.cancel.dispatchEvent(new Event("click"));
  assert.deepEqual(ui.events, []);
  ui.click();
  ui.confirm.dispatchEvent(new Event("click"));
  ui.confirm.dispatchEvent(new Event("click"));
  assert.deepEqual(ui.events, [[{ "data-method": "delete", "phx-target": "3", "phx-value-id": "record" }, true]]);
  assert.equal(ui.attrs.get("data-confirm"), "Continue?");
  ui.release();
});

test("rerendered, disabled and navigated actions are invalidated", () => {
  for (const change of [
    ui => ui.attrs.set("phx-value-id", "different"),
    ui => { ui.control.isConnected = false; },
    ui => { ui.control.matches = () => true; },
    () => { location.href += "?filter=new"; },
  ]) {
    const ui = fixture();
    ui.click();
    change(ui);
    ui.confirm.dispatchEvent(new Event("click"));
    assert.deepEqual(ui.events, []);
    ui.release();
  }
});

test("a cold prompt keeps its native cancel button focused after loading; the next uses React", async () => {
  const ui = fixture();
  ui.click();
  const native = ui.hook.dialog;
  assert.equal(native.open, true);
  assert.equal(document.activeElement, ui.cancel);
  await ui.load();
  assert.equal(native.open, true);
  assert.equal(document.activeElement, ui.cancel);
  ui.cancel.dispatchEvent(new Event("click"));
  assert.equal(document.activeElement, ui.control);
  ui.click();
  assert.equal(native.open, false);
  assert.equal(document.activeElement, ui.reactCancel);
  ui.confirm.dispatchEvent(new Event("click"));
  assert.equal(ui.events.length, 1);
  assert.equal(document.activeElement, ui.control);
  ui.release();
});

for (const intent of ["pointerover", "focusin"]) {
  test(intent + " prepares the prompt once and React cancellation returns focus", async () => {
    const ui = fixture();
    ui.intent(intent);
    ui.intent(intent);
    assert.equal(ui.loads(), 1);
    await ui.load();
    ui.click();
    assert.equal(document.activeElement, ui.reactCancel);
    assert.equal(ui.hook.dialog.open, false);
    ui.reactCancel.dispatchEvent(new Event("click"));
    assert.equal(document.activeElement, ui.control);
    assert.equal(ui.events.length, 0);
    ui.release();
  });
}

test("a prepared confirmation inside a native parent keeps using the top layer", async () => {
  const ui = fixture({ nested: true });
  ui.intent("focusin");
  await ui.load();
  ui.click();
  assert.equal(ui.hook.dialog.open, true);
  assert.equal(document.activeElement, ui.cancel);
  ui.confirm.dispatchEvent(new Event("click"));
  assert.equal(ui.events.length, 1);
  assert.equal(document.activeElement, ui.control);
  ui.release();
});
