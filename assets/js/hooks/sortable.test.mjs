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

for (const [name, event] of [["SortableCategories", "reorder_category"], ["SortableStocks", "reorder_stock"], ["SortableProducts", "reorder_product"]]) {
  test(`${name} retains neighbor payload and releases the old instance`, () => {
    const hook = sortableHooks(FakeSortable)[name];
    const events = [];
    const state = { el: {}, pushEvent: (...args) => events.push(args) };
    hook.mounted.call(state);
    const previous = state.sortable;
    hook.destroyed.call(state);
    assert.equal(previous.destroyed, true);
    hook.mounted.call(state);
    state.sortable.options.onEnd({ item: { dataset: { id: "2" }, previousElementSibling: null, nextElementSibling: { dataset: { order: "4.5" } } } });
    state.sortable.options.onEnd({ item: { dataset: { id: "2" }, previousElementSibling: { dataset: { order: "3" } }, nextElementSibling: null } });
    assert.deepEqual(events, [[event, { id: "2", above_order: null, below_order: 4.5 }], [event, { id: "2", above_order: 3, below_order: null }]]);
    hook.destroyed.call(state);
  });
}

test("zones retain the ordered array after remount", () => {
  const hook = sortableHooks(FakeSortable).SortableZones;
  const events = [];
  const state = { el: { querySelectorAll: () => [{ dataset: { id: "3" } }, { dataset: { id: "1" } }] }, pushEvent: (...args) => events.push(args) };
  hook.mounted.call(state);
  const previous = state.sortable;
  hook.destroyed.call(state);
  hook.mounted.call(state);
  state.sortable.options.onEnd();
  assert.equal(previous.destroyed, true);
  assert.deepEqual(events, [["reorder_zones", { ids: ["3", "1"] }]]);
  hook.destroyed.call(state);
});
