import test from 'node:test';
import assert from 'node:assert/strict';
import {changedSettings, settingsValues} from './staff_settings_form.js';

globalThis.FormData = class FormData {
  constructor(form) { this.fields = form.fields; }
  [Symbol.iterator]() { return this.fields[Symbol.iterator](); }
};

test('settings count tracks unique edited fields and ignores helpers', () => {
  const enabled = 'branch_form[fulfillment][preorder_enabled]';
  const days = 'branch_form[fulfillment][preorder_days]';
  const form = {
    dataset: {staffSettings: 'branch_form', staffSettingsDefaults: JSON.stringify({[days]: '2'})},
    fields: [[enabled, 'false']],
    querySelector: () => null,
  };
  const saved = settingsValues(form);
  form.fields.push([enabled, 'true'], [days, '2'], ['branch_form[fulfillment][_persistent_id]', '7']);
  assert.equal(changedSettings(form, saved), 1);
  form.fields[2][1] = '30';
  assert.equal(changedSettings(form, saved), 2);
  form.fields[2][1] = '2';
  assert.equal(changedSettings(form, saved), 1);
  form.fields = [[enabled, 'false'], ['location_query', 'a search']];
  assert.equal(changedSettings(form, saved), 0);
});

test('count includes deleted product exceptions and closed advanced fields when applicable', () => {
  const packing = 'timing[packing_minutes]';
  const product = 'timing[product_minutes][pizza]';
  const mode = 'timing[mode]';
  let calculated = true;
  const form = {
    dataset: {staffSettings: 'timing'},
    fields: [[mode, 'calculated'], [packing, '0'], [product, '10']],
    querySelector: () => calculated,
  };
  const saved = settingsValues(form);
  form.fields = [[mode, 'calculated'], [packing, '5'], ['timing[new_product_id]', 'other']];
  assert.equal(changedSettings(form, saved), 2);
  form.fields.push([product, '10']);
  assert.equal(changedSettings(form, saved), 1);
  calculated = false;
  form.fields = [[mode, 'fixed']];
  assert.equal(changedSettings(form, saved), 1);
});

test('preorder draft fields count again when their settings are re-enabled', () => {
  const enabled = 'branch_form[fulfillment][preorder_enabled]';
  const days = 'branch_form[fulfillment][preorder_days]';
  const outsideHours = 'branch_form[fulfillment][preorder_when_closed]';
  const form = {
    dataset: {staffSettings: 'branch_form'},
    fields: [[enabled, 'true'], [days, '2'], [outsideHours, 'true']],
    querySelector: () => null,
  };
  const saved = settingsValues(form);
  form.fields = [
    [enabled, 'false'],
    ['preorder_draft[preorder_days]', '30'],
    ['preorder_draft[preorder_when_closed]', 'false'],
  ];
  assert.equal(changedSettings(form, saved), 1);
  form.fields = [[enabled, 'true'], [days, '30'], [outsideHours, 'false']];
  assert.equal(changedSettings(form, saved), 2);
});
