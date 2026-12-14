const productField = 'timing[product_minutes][';

export const isSettingsForm = form => form.dataset?.staffSettings !== undefined;

export function settingsValues(form) {
  const prefix = form.dataset.staffSettings + '[';
  return new Map([...new FormData(form)].filter(([name]) =>
    name.startsWith(prefix) && !name.endsWith('[_persistent_id]') && name !== 'timing[new_product_id]'
  ));
}

export function changedSettings(form, baseline) {
  const draft = settingsValues(form);
  const defaults = JSON.parse(form.dataset.staffSettingsDefaults || '{}');
  const names = new Set(draft.keys());

  if (form.querySelector('[data-staff-settings-products]')) {
    for (const name of [...baseline.keys(), ...Object.keys(defaults)]) {
      if (name.startsWith(productField)) names.add(name);
    }
  }

  return [...names].filter(name =>
    (draft.get(name) ?? '') !== (baseline.get(name) ?? defaults[name] ?? '')
  ).length;
}

export function updateSettingsPanel(form, count, {pending, offline}) {
  const panel = form.querySelector('[data-staff-settings-panel]');
  if (!panel) return;

  const badge = panel.querySelector('[data-staff-settings-count]');
  if (badge.textContent !== String(count)) badge.textContent = String(count);
  panel.hidden = count === 0;
  panel.querySelector('[data-staff-settings-offline]').hidden = !offline;
  panel.querySelectorAll('button').forEach(button => { button.disabled = pending || offline; });

  const viewport = window.visualViewport;
  if (viewport) {
    const inset = Math.max(0, window.innerHeight - viewport.height - viewport.offsetTop);
    panel.style.setProperty('--staff-settings-viewport-inset', `${inset}px`);
  }
}

export function focusSettingsError(form) {
  requestAnimationFrame(() => {
    const field = [...form.querySelectorAll('input[aria-invalid="true"], select[aria-invalid="true"], textarea[aria-invalid="true"]')]
      .find(control => control.type !== 'hidden' && !control.disabled);
    if (!field) return;

    const details = field.closest('details');
    if (details) details.open = true;
    field.focus({preventScroll: true});
    field.scrollIntoView({block: 'center', inline: 'nearest'});
  });
}
