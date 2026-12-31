export const FoundationColumns = {
  mounted() {
    this.key = `staff-columns:${this.el.dataset.staffId || document.querySelector('[data-staff-id]')?.dataset.staffId || 'anonymous'}:${this.el.dataset.listId}`;
    this.minOne = this.el.dataset.minOne === 'true';
    this.readInputs();
    this.fixed = new Set(this.checkboxes.filter(input => input.disabled).map(input => input.dataset.column));
    this.defaults = this.checkboxes.filter(input => input.checked).map(input => input.dataset.column);
    let stored;
    try { stored = JSON.parse(localStorage.getItem(this.key) || 'null'); } catch (_) { stored = null; }
    const keys = new Set(this.checkboxes.map(input => input.dataset.column));
    let visible;
    if (Array.isArray(stored)) {
      const saved = stored.filter(key => typeof key === 'string' && keys.has(key));
      visible = new Set(this.minOne ? [...this.defaults, ...saved] : saved);
    } else if (this.minOne && stored?.version === 2 && Array.isArray(stored.visible)) {
      const saved = stored.visible.filter(key => typeof key === 'string' && keys.has(key));
      if (saved.length > 0) visible = new Set(saved);
    }
    if (visible) {
      this.checkboxes.forEach(input => { input.checked = this.fixed.has(input.dataset.column) || visible.has(input.dataset.column); });
    }
    this.lastVisible = this.checkedKeys();
    this.onChange = () => {
      this.readInputs();
      if (this.minOne && this.checkedKeys().length === 0) {
        const restore = this.lastVisible[0] || this.defaults[0] || this.checkboxes[0]?.dataset.column;
        const input = this.checkboxes.find(item => item.dataset.column === restore);
        if (input) input.checked = true;
      }
      this.apply();
      this.lastVisible = this.checkedKeys();
      const saved = this.minOne ? {version: 2, visible: this.lastVisible} : this.lastVisible;
      try { localStorage.setItem(this.key, JSON.stringify(saved)); } catch (_) { /* Browsers can disable storage. */ }
    };
    this.el.addEventListener('change', this.onChange);
    this.observer = new MutationObserver(() => this.apply());
    this.observer.observe(document.body, { childList: true, subtree: true });
    this.apply();
  },
  updated() { this.readInputs(); this.apply(); },
  destroyed() { this.el.removeEventListener('change', this.onChange); this.observer?.disconnect(); },
  readInputs() { this.checkboxes = [...this.el.querySelectorAll('input[data-column]')]; },
  checkedKeys() { return this.checkboxes.filter(input => input.checked).map(input => input.dataset.column); },
  apply() {
    this.readInputs();
    if (this.minOne) {
      const last = this.checkedKeys().length === 1;
      this.checkboxes.forEach(input => {
        input.disabled = this.fixed.has(input.dataset.column) || (last && input.checked);
      });
    }
    const table = document.getElementById(this.el.dataset.tableId);
    if (!table) return;
    for (const input of this.checkboxes) {
      for (const cell of table.querySelectorAll(`[data-column="${CSS.escape(input.dataset.column)}"]`)) {
        cell.classList.toggle('foundation-column-hidden', !input.checked);
        cell.classList.toggle('foundation-column-visible', input.checked);
      }
    }
  },
};
