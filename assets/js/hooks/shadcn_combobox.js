export const ShadcnCombobox = {
  async mounted() {
    const element = this.el;
    const { mountCombobox } = await import(element.dataset.module);
    if (!element.isConnected) return;
    this.react = mountCombobox(element, (value) => {
      this.pushEvent("shadcn_combobox_select", { value });
    }, element.dataset.selection || null);
  },

  updated() {
    this.react?.render(this.el.dataset.selection || null);
  },

  destroyed() {
    this.react?.unmount();
  },
};

export const StaffSelectCombobox = {
  async mounted() {
    const { mountStaffCombobox } = await import(this.el.dataset.module).catch(() => ({}));
    if (!mountStaffCombobox || !this.el.isConnected) return;

    this.mountPicker = mountStaffCombobox;
    this.syncPicker();
  },

  updated() {
    if (this.mountPicker) this.syncPicker();
  },

  destroyed() {
    this.react?.unmount();
  },

  syncPicker() {
    const select = document.getElementById(this.el.dataset.select);
    if (!select) return;

    const items = [...select.options]
      .filter((option) => Boolean(option.value) && !option.disabled)
      .map((option) => ({ id: option.value, label: option.label }));

    const props = {
      items,
      label: this.el.dataset.label,
      empty: this.el.dataset.empty,
      value: items.find((item) => item.id === select.value) || null,
      onSelect: ({ id }) => {
        select.value = id;
        select.dispatchEvent(new Event("change", { bubbles: true }));
      },
    };

    if (this.react) this.react.render(props);
    else this.react = this.mountPicker(this.el, props);
  },
};
