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
