export const StaffSectionTabs = {
  mounted() {
    this.activeKey = null;
    this.form = this.el.closest("form");
    this.resizeObserver = new ResizeObserver(() => this.sync());
    this.resizeObserver.observe(this.el);
    this.invalidHandled = false;
    this.onClick = (event) => {
      const tab = event.target.closest('[role="tab"]');
      if (tab && this.el.contains(tab)) this.select(tab.dataset.sectionKey, false);
    };
    this.onKeydown = (event) => {
      const tabs = this.tabs();
      const index = tabs.indexOf(event.target);
      if (index < 0) return;
      const vertical = this.el.querySelector('[role="tablist"]')?.getAttribute('aria-orientation') === 'vertical';
      let next;
      if (event.key === 'Home') next = 0;
      else if (event.key === 'End') next = tabs.length - 1;
      else if (event.key === (vertical ? 'ArrowDown' : 'ArrowRight')) next = (index + 1) % tabs.length;
      else if (event.key === (vertical ? 'ArrowUp' : 'ArrowLeft')) next = (index + tabs.length - 1) % tabs.length;
      else return;
      event.preventDefault();
      this.select(tabs[next].dataset.sectionKey, true);
    };
    this.onInvalid = (event) => {
      const panel = event.target.closest('[data-section-panel]');
      if (panel && this.el.contains(panel) && !this.invalidHandled) {
        this.invalidHandled = true;
        this.select(panel.dataset.sectionPanel, false);
        queueMicrotask(() => { this.invalidHandled = false; });
      }
    };
    this.onSubmit = () => { this.awaitingErrors = true; this.seenSubmitLoading = false; };
    this.submitObserver = new MutationObserver(() => {
      if (!this.awaitingErrors || !this.form) return;
      if (this.form.classList.contains('phx-submit-loading')) this.seenSubmitLoading = true;
      else if (this.seenSubmitLoading) {
        this.awaitingErrors = false;
        this.seenSubmitLoading = false;
        this.revealError();
      }
    });
    if (this.form) this.submitObserver.observe(this.form, {attributes: true, attributeFilter: ['class']});
    this.onSummaryLink = (event) => {
      const link = event.target.closest('a[href^="#"]');
      if (!link || !this.form?.contains(link)) return;
      const target = document.getElementById(decodeURIComponent(link.hash.slice(1)));
      const panel = target?.closest('[data-section-panel]');
      if (!panel || !this.el.contains(panel)) return;
      this.select(panel.dataset.sectionPanel, false);
      requestAnimationFrame(() => target.focus?.({preventScroll: true}));
    };
    this.el.addEventListener('click', this.onClick);
    this.el.addEventListener('keydown', this.onKeydown);
    this.el.addEventListener('invalid', this.onInvalid, true);
    this.form?.addEventListener('submit', this.onSubmit);
    this.form?.addEventListener('click', this.onSummaryLink);
    this.sync();
  },
  updated() {
    this.sync();
    if (this.awaitingErrors) { this.awaitingErrors = false; this.revealError(); }
  },
  destroyed() {
    this.resizeObserver.disconnect();
    this.submitObserver.disconnect();
    this.el.removeEventListener('click', this.onClick);
    this.el.removeEventListener('keydown', this.onKeydown);
    this.el.removeEventListener('invalid', this.onInvalid, true);
    this.form?.removeEventListener('submit', this.onSubmit);
    this.form?.removeEventListener('click', this.onSummaryLink);
  },
  tabs() { return [...this.el.querySelectorAll('[role="tab"]')]; },
  panels() { return [...this.el.querySelectorAll('[data-section-panel]')]; },
  sync() {
    const tabs = this.tabs();
    const panels = this.panels();
    const keys = panels.map((panel) => panel.dataset.sectionPanel);
    if (!keys.includes(this.activeKey)) this.activeKey = keys[0] || null;
    const list = this.el.querySelector('[role="tablist"]');
    if (list) list.setAttribute('aria-orientation', this.el.clientWidth >= 900 ? 'vertical' : 'horizontal');
    tabs.forEach((tab) => {
      const active = tab.dataset.sectionKey === this.activeKey;
      tab.setAttribute('aria-selected', String(active));
      tab.tabIndex = active ? 0 : -1;
      const panel = panels.find((item) => item.dataset.sectionPanel === tab.dataset.sectionKey);
      tab.dataset.hasErrors = String(tab.dataset.serverErrors === 'true' || !!panel?.querySelector('[aria-invalid="true"]'));
    });
    panels.forEach((panel) => { panel.hidden = panel.dataset.sectionPanel !== this.activeKey; });
    this.el.dataset.activeKey = this.activeKey || '';
  },
  select(key, focus) {
    this.activeKey = key;
    this.sync();
    if (focus) this.tabs().find((tab) => tab.dataset.sectionKey === key)?.focus();
    this.tabs().find((tab) => tab.dataset.sectionKey === key)?.scrollIntoView({block: 'nearest', inline: 'nearest'});
  },
  revealError() {
    const first = this.el.querySelector('[data-section-panel] [aria-invalid="true"], [data-section-panel] [data-slot="field-error"]');
    const panel = first?.closest('[data-section-panel]');
    if (panel) {
      this.select(panel.dataset.sectionPanel, false);
      const control = first.matches('[data-slot="field-error"]')
        ? (document.getElementById(first.id.replace(/-errors$/, '')) || first.closest('.staff-field')?.querySelector('input, select, textarea'))
        : first;
      requestAnimationFrame(() => requestAnimationFrame(() => {
        if (control?.isConnected && !control.disabled && !control.closest('[disabled]')) {
          control.focus({preventScroll: true});
        }
      }));
    }
  },
};
