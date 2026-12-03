const urlHere = () => window.location.pathname + window.location.search + window.location.hash;
const staffUrl = (href) => {
  const url = new URL(href, window.location.href);
  return url.origin === window.location.origin && url.pathname.startsWith('/staff')
    ? url.pathname + url.search + url.hash : null;
};
const sameDocument = (left, right) => left.split('#')[0] === right.split('#')[0];
const values = (form) => JSON.stringify([...new FormData(form)].map(([key, value]) =>
  [key, value instanceof File ? [value.name, value.size] : value]));

export const StaffDirtyGuard = {
  mounted() {
    this.dialog = this.el.querySelector('#staff-unsaved-dialog');
    this.baselines = new WeakMap();
    this.pending = null;
    this.saving = new WeakSet();
    this.lastSubmittedForm = null;
    this.bypass = false;
    this.currentUrl = urlHere();
    this.forms = () => [...document.querySelectorAll('form[data-staff-dirty]')];
    this.refreshSaveButtons = () => document.querySelectorAll('button[data-staff-save]').forEach((button) => {
      if (button.dataset.staffSave === 'create') return;
      const form = button.form || (button.getAttribute('form') && document.getElementById(button.getAttribute('form')));
      if (!form || !this.baselines.has(form)) return;
      button.disabled = this.saving.has(form) || values(form) === this.baselines.get(form);
    });
    this.capture = () => this.forms().forEach((form) => {
      if (!this.baselines.has(form)) this.baselines.set(form, values(form));
    });
    this.dirty = (container = null) => [...document.querySelectorAll('[data-staff-pending="true"]')].some(
      (element) => !container || container.contains(element)
    ) || this.forms().some((form) => {
      if (container && !container.contains(form)) return false;
      if (!this.baselines.has(form)) return false;
      return values(form) !== this.baselines.get(form);
    });
    this.capture();
    this.refreshSaveButtons();
    this.observer = new MutationObserver(() => { this.capture(); this.refreshSaveButtons(); });
    this.observer.observe(document.body, {childList: true, subtree: true});
    this.onInput = (event) => {
      const form = event.target.closest?.('form[data-staff-dirty]');
      if (form && !this.baselines.has(form)) this.baselines.set(form, values(form));
      this.refreshSaveButtons();
    };
    this.onSubmit = (event) => {
      if (this.forms().includes(event.target)) {
        this.saving.add(event.target);
        this.lastSubmittedForm = event.target;
        this.refreshSaveButtons();
      }
    };
    this.onSaved = (event) => {
      if (event.detail?.group) {
        const container = document.getElementById(event.detail.group);
        for (const form of this.forms().filter((candidate) => container?.contains(candidate))) {
          this.baselines.set(form, values(form));
          this.saving.delete(form);
          if (this.lastSubmittedForm === form) this.lastSubmittedForm = null;
        }
        this.refreshSaveButtons();
        return;
      }
      const id = event.detail?.id;
      const form = id ? this.forms().find((candidate) => candidate.id === id) : this.lastSubmittedForm;
      if (form) {
        this.saving.delete(form);
        if (this.lastSubmittedForm === form) this.lastSubmittedForm = null;
        this.baselines.set(form, values(form));
      }
      this.refreshSaveButtons();
    };
    this.onFailed = (event) => {
      const form = this.forms().find((candidate) => candidate.id === event.detail?.id);
      if (form) this.saving.delete(form);
      if (form && this.lastSubmittedForm === form) this.lastSubmittedForm = null;
      this.refreshSaveButtons();
    };
    this.onPageLoaded = (event) => {
      this.currentUrl = urlHere();
      if (event?.detail?.kind === 'element') {
        const target = event.detail.target;
        this.saving.delete(target?.form || target);
      } else {
        this.saving = new WeakSet();
      }
      this.capture();
      this.refreshSaveButtons();
    };
    this.onPatch = () => { this.capture(); this.refreshSaveButtons(); };
    this.onClick = (event) => {
      if (this.bypass || !this.dirty() || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      const link = event.target.closest?.('a[href]');
      if (!link || link.hasAttribute('download') || link.target === '_blank') return;
      const to = staffUrl(link.href);
      if (!to || sameDocument(to, this.currentUrl)) return;
      event.preventDefault();
      event.stopImmediatePropagation();
      const sheetPatch = link.matches('.staff-stage-four [data-phx-link="patch"]') &&
        document.querySelector('.staff-stage-four [data-slot="sheet-content"][data-open="true"]');
      this.pending = sheetPatch ? () => link.click() : to;
      this.dialog.showModal();
    };
    this.onPopState = (event) => {
      if (this.bypass || !this.dirty()) return;
      const to = urlHere();
      if (to === this.currentUrl) return;
      if (sameDocument(to, this.currentUrl)) { this.currentUrl = to; return; }
      event.stopImmediatePropagation();
      history.pushState(null, '', this.currentUrl);
      this.pending = to;
      this.dialog.showModal();
    };
    this.onRequestClose = (event) => {
      const {container, close} = event.detail;
      if (this.bypass || !this.dirty(container)) return;
      event.preventDefault();
      this.pending = close;
      if (!this.dialog.open) this.dialog.showModal();
    };
    this.onUnload = (event) => {
      if (!this.dirty() || this.bypass) return;
      event.preventDefault();
      event.returnValue = '';
    };
    this.onStay = () => { this.pending = null; this.dialog.close(); };
    this.onLeave = () => {
      const to = this.pending;
      this.pending = null;
      this.bypass = true;
      this.dialog.close();
      if (typeof to === "function") {
        to();
        this.bypass = false;
      } else if (to) {
        window.location.assign(to);
      }
    };
    document.addEventListener('input', this.onInput, true);
    document.addEventListener('change', this.onInput, true);
    document.addEventListener('submit', this.onSubmit, true);
    document.addEventListener('click', this.onClick, true);
    document.addEventListener('phx:update', this.onPatch);
    document.addEventListener('staff:request-close', this.onRequestClose);
    window.addEventListener('popstate', this.onPopState, true);
    window.addEventListener('beforeunload', this.onUnload);
    window.addEventListener('phx:page-loading-stop', this.onPageLoaded);
    window.addEventListener('phx:staff:form-saved', this.onSaved);
    window.addEventListener('phx:staff:form-failed', this.onFailed);
    this.el.querySelector('#staff-unsaved-stay').addEventListener('click', this.onStay);
    this.el.querySelector('#staff-unsaved-leave').addEventListener('click', this.onLeave);
  },
  updated() { this.currentUrl = urlHere(); this.capture(); this.refreshSaveButtons(); },
  destroyed() {
    this.observer.disconnect();
    document.removeEventListener('input', this.onInput, true);
    document.removeEventListener('change', this.onInput, true);
    document.removeEventListener('submit', this.onSubmit, true);
    document.removeEventListener('click', this.onClick, true);
    document.removeEventListener('phx:update', this.onPatch);
    document.removeEventListener('staff:request-close', this.onRequestClose);
    window.removeEventListener('popstate', this.onPopState, true);
    window.removeEventListener('beforeunload', this.onUnload);
    window.removeEventListener('phx:page-loading-stop', this.onPageLoaded);
    window.removeEventListener('phx:staff:form-saved', this.onSaved);
    window.removeEventListener('phx:staff:form-failed', this.onFailed);
    this.el.querySelector('#staff-unsaved-stay').removeEventListener('click', this.onStay);
    this.el.querySelector('#staff-unsaved-leave').removeEventListener('click', this.onLeave);
  },
};
