export const KitchenUndo = {
  mounted() {
    const bounds = this.el.getBoundingClientRect();
    if (bounds.top < 0 || bounds.bottom > window.innerHeight) {
      this.el.scrollIntoView({ block: "nearest" });
    }
  },
};
