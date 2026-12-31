export const CatalogScroll = {
  mounted() {
    this.savedScrollTop = this.el.scrollTop;
  },
  beforeUpdate() {
    this.wasExpanded = this.el.dataset.mobileCartExpanded === "true";
    if (!this.wasExpanded) this.savedScrollTop = this.el.scrollTop;
  },
  updated() {
    if (this.wasExpanded && this.el.dataset.mobileCartExpanded === "false") {
      requestAnimationFrame(() => {
        this.el.scrollTop = this.savedScrollTop;
      });
    }
  },
};
