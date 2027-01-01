import assert from "node:assert/strict";
import test from "node:test";
import { sortableHooks } from "./sortable.js";

class FakeSortable {
  static instances = [];
  constructor(el, options) {
    this.el = el;
    this.options = options;
    this.destroyed = false;
    FakeSortable.instances.push(this);
  }
  destroy() { this.destroyed = true; }
}

function element() {
  const listeners = new Map();
  return {
    listeners,
    addEventListener: (name, listener) => listeners.set(name, listener),
    removeEventListener: (name, listener) => {
      if (listeners.get(name) === listener) listeners.delete(name);
    },
  };
}

for (const [name, event] of [["SortableCategories", "reorder_category"], ["SortableStocks", "reorder_stock"], ["SortableProducts", "reorder_product"]]) {
  test(`${name} retains neighbor payload and releases the old instance`, () => {
    const hook = sortableHooks(FakeSortable)[name];
    const events = [];
    const state = { el: element(), pushEvent: (...args) => events.push(args) };
    hook.mounted.call(state);
    const previous = state.sortable;
    hook.destroyed.call(state);
    assert.equal(previous.destroyed, true);
    hook.mounted.call(state);
    state.sortable.options.onEnd({ item: { dataset: { id: "2" }, previousElementSibling: null, nextElementSibling: { dataset: { id: "4", order: "4.5" } } } });
    state.sortable.options.onEnd({ item: { dataset: { id: "2" }, previousElementSibling: { dataset: { id: "3", order: "3" } }, nextElementSibling: null } });
    assert.deepEqual(events, [[event, { id: "2", above_id: null, below_id: "4", above_order: null, below_order: 4.5 }], [event, { id: "2", above_id: "3", below_id: null, above_order: 3, below_order: null }]]);
    hook.destroyed.call(state);
    assert.equal(state.el.listeners.size, 0);
  });
}

test("zones retain the ordered array after remount", () => {
  const hook = sortableHooks(FakeSortable).SortableZones;
  const events = [];
  const el = element();
  el.querySelectorAll = () => [{ dataset: { id: "3" } }, { dataset: { id: "1" } }];
  const state = { el, pushEvent: (...args) => events.push(args) };
  hook.mounted.call(state);
  const previous = state.sortable;
  hook.destroyed.call(state);
  hook.mounted.call(state);
  state.sortable.options.onEnd();
  assert.equal(previous.destroyed, true);
  assert.deepEqual(events, [["reorder_zones", { ids: ["3", "1"] }]]);
  hook.destroyed.call(state);
});

function mount(kind, moveEvent) {
  const events = [];
  const el = element();
  const row = { dataset: { id: "42" }, parentElement: el };
  const handle = {
    dataset: { moveEvent },
    closest: (selector) => selector === "tr[data-id]" ? row : handle,
  };
  el.querySelectorAll = () => [row];
  el.contains = (node) => node === handle;
  const hook = { el, pushEvent: (name, payload) => events.push([name, payload]) };
  const hooks = sortableHooks(FakeSortable);
  hooks[kind].mounted.call(hook);
  return { hook, hooks, listeners: el.listeners, events, handle, el };
}

for (const [kind, event] of [["SortableCategories", "move_category"], ["SortableStocks", "move_stock"], ["SortableProducts", "move_product"], ["SortableZones", "move_zone"], ["SortablePopular", "move"]]) {
  test(`${kind} moves rows by keyboard and removes its listener`, () => {
    const mounted = mount(kind, event);
    for (const [key, direction] of [["ArrowUp", "up"], ["ArrowDown", "down"]]) {
      let prevented = false;
      mounted.listeners.get("keydown")({
        key, target: mounted.handle, preventDefault: () => { prevented = true; },
      });
      assert.equal(prevented, true);
      const payload = { id: "42", direction };
      if (kind === "SortablePopular") payload.expected = ["42"];
      assert.deepEqual(mounted.events.at(-1), [event, payload]);
    }
    mounted.listeners.get("keydown")({ key: "Enter", target: mounted.handle });
    assert.equal(mounted.events.length, 2);
    mounted.hooks[kind].destroyed.call(mounted.hook);
    assert.equal(mounted.listeners.size, 0);
    assert.equal(mounted.hook.sortable, null);
  });
}

test("ordered array hooks restore DOM before sending full ids", () => {
  for (const [kind, event] of [["SortableZones", "reorder_zones"], ["SortablePopular", "reorder_popular"]]) {
    const el = element();
    const children = ["3", "1", "2"].map((id) => ({ dataset: { id }, parentElement: el }));
    el.children = children;
    el.querySelectorAll = () => children;
    el.removeChild = (item) => children.splice(children.indexOf(item), 1);
    el.insertBefore = (item, before) => children.splice(before ? children.indexOf(before) : children.length, 0, item);
    const events = [];
    const hook = { el, pushEvent: (...args) => events.push(args) };
    const sortable = sortableHooks(FakeSortable)[kind];
    sortable.mounted.call(hook);
    hook.sortable.options.onEnd({ item: children[0], oldIndex: 1 });
    assert.deepEqual(events, [[event, { ids: ["3", "1", "2"] }]]);
    assert.deepEqual(children.map((item) => item.dataset.id), ["1", "3", "2"]);
    sortable.destroyed.call(hook);
  }
});

test("only Popular sends the order captured before the touch fallback clone appears", () => {
  for (const [kind, event] of [["SortablePopular", "reorder_popular"], ["SortableZones", "reorder_zones"]]) {
    const { el, hook, hooks, events } = mount(kind, "move");
    const rows = ["1", "2", "3"].map((id) => ({ dataset: { id } }));
    el.querySelectorAll = () => rows;
    hook.sortable.options.onChoose();
    const clone = { dataset: { ...rows[0].dataset } };
    rows.push(clone);
    hook.sortable.options.onStart?.();
    rows.splice(2, 0, rows.shift());
    rows.pop();
    hook.sortable.options.onEnd({ oldIndex: 0, newIndex: 2 });
    const ids = ["2", "3", "1"];
    const payload = kind === "SortablePopular" ? { ids, expected: ["1", "2", "3"] } : { ids };
    assert.deepEqual(events, [[event, payload]]);
    hooks[kind].destroyed.call(hook);
  }
});
