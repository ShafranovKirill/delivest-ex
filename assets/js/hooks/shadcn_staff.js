export const StaffCalendar = {
  mounted() {
    this.dialog = this.el.querySelector("dialog");
    this.button = this.el.querySelector("[data-calendar-trigger]");
    this.el.dataset.enhanced = "";
    this.onOpen = async () => {
      const fields = this.fields();
      if (!fields.length || fields.some((field) => !field || field.matches(":disabled") || field.readOnly)) return;

      try {
        const { mountCalendar } = await import(this.el.dataset.module);
        if (!this.el.isConnected || this.dialog.open) return;
        this.dialog.showModal();
        this.button.setAttribute("aria-expanded", "true");
        const generation = ++this.generation;
        const isCurrent = () => generation === this.generation;
        const unmount = await mountCalendar(
          this.el.querySelector("[data-calendar-root]"),
          {
            fields,
            russian: document.documentElement.lang === "ru",
            applyLabel: this.el.dataset.apply,
            commit: (dates) => this.commit(dates),
          },
          isCurrent,
        );
        if (isCurrent()) this.unmount = unmount;
        else unmount?.();
      } catch {
        delete this.el.dataset.enhanced;
        if (this.dialog.open) this.dialog.close();
        fields[0].focus();
        try { fields[0].showPicker?.(); } catch { /* Keyboard entry remains available. */ }
      }
    };
    this.onClose = () => {
      this.generation++;
      this.unmount?.();
      this.unmount = null;
      this.button.setAttribute("aria-expanded", "false");
    };
    this.generation = 0;
    this.button.addEventListener("click", this.onOpen);
    this.dialog.addEventListener("close", this.onClose);
    this.onBackdrop = (event) => {
      if (event.target === this.dialog || event.target.closest("[data-calendar-close]")) {
        this.dialog.close();
      }
    };
    this.dialog.addEventListener("click", this.onBackdrop);
  },

  fields() {
    const input = this.el.parentElement.querySelector(":scope > input[data-calendar-input]");
    if (input) return [input];
    const form = this.el.closest("form");
    return JSON.parse(this.el.dataset.fields).map((name) => form?.elements.namedItem(name));
  },

  commit(dates) {
    const fields = this.fields();
    let changed;
    fields.forEach((field, index) => {
      const time = field.type === "datetime-local" ? field.value.slice(10) || "T00:00" : "";
      const value = dates[index] + time;
      if (field.value !== value) {
        field.value = value;
        changed = field;
      }
    });
    this.dialog.close();
    changed?.dispatchEvent(new Event("input", { bubbles: true }));
  },

  destroyed() {
    this.onClose();
    this.button.removeEventListener("click", this.onOpen);
    this.dialog.removeEventListener("close", this.onClose);
    this.dialog.removeEventListener("click", this.onBackdrop);
  },
};

export const StaffToast = {
  mounted() {
    this.shown = new Map();
    this.sync();
  },

  updated() {
    this.sync();
  },

  async sync() {
    const notices = [...this.el.querySelectorAll("[data-flash-kind]")];
    const present = new Set(notices.map((notice) => notice.dataset.flashKind));
    for (const kind of this.shown.keys()) {
      if (!present.has(kind)) this.shown.delete(kind);
    }
    if (!notices.length) return;

    try {
      this.loading ||= import(this.el.dataset.module).then(({ mountToaster }) =>
        mountToaster(this.el.querySelector("[data-toast-root]")));
      const toaster = await this.loading;
      if (!this.el.isConnected) return;
      this.toaster = toaster;
    } catch {
      return;
    }
    if (!this.toaster || !this.el.isConnected) return;

    for (const notice of notices) {
      if (!notice.isConnected) continue;
      const { flashKind: kind, flashMessage: message } = notice.dataset;
      notice.hidden = true;
      if (this.shown.get(kind)?.message === message) continue;
      const occurrence = { message };
      this.shown.set(kind, occurrence);
      this.toaster.add({
        title: message,
        type: kind,
        timeout: kind === "error" ? 0 : 6500,
        onClose: () => {
          if (notice.isConnected && this.shown.get(kind) === occurrence &&
              notice.dataset.flashMessage === message) {
            notice.querySelector("button")?.click();
          }
        },
      });
    }
  },

  destroyed() {
    this.loading?.then((toaster) => toaster?.unmount()).catch(() => {});
  },
};
