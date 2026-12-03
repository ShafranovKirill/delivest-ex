// The form's select remains the source for LiveView patches and native submission.
export const StaffSelect = {
  mounted() {
    this.select = this.el.querySelector("select");
    this.host = this.el.querySelector("[data-select-root]");
    if (!this.select || this.select.multiple || this.select.size > 1 ||
        !this.el.closest(".foundation-shell") || this.el.closest(".staff-combobox-field")) return;
    this.onFocus = () => this.host.querySelector("button")?.focus();
    this.onChange = () => this.widget?.render();
    this.onReset = () => queueMicrotask(this.onChange);
    this.select.addEventListener("focus", this.onFocus);
    this.select.addEventListener("change", this.onChange);
    this.form = this.select.form;
    this.form?.addEventListener("reset", this.onReset);
    this.observer = new IntersectionObserver(async ([entry]) => {
      if (!entry.isIntersecting) return;
      this.observer.disconnect();
      try {
        const { mountSelect } = await import(this.el.dataset.module);
        if (!this.disposed && this.host.isConnected) this.widget = mountSelect(this.host, this.select);
      } catch {
        // The native control stays available if the optional module fails to load.
      }
    });
    this.observer.observe(this.select);
  },
  updated() {
    this.widget?.render();
  },
  destroyed() {
    this.disposed = true;
    this.observer?.disconnect();
    this.select?.removeEventListener("focus", this.onFocus);
    this.select?.removeEventListener("change", this.onChange);
    this.form?.removeEventListener("reset", this.onReset);
    this.widget?.unmount();
  },
};
