export const CatalogScroll = {
  mounted() {
    this.savedScrollTop = this.el.scrollTop;
    this.catalog = this.el.closest(".order-catalog");
    this.rememberOnExpand = (event) => {
      if (
        this.catalog?.dataset.cartExpanded === "false" &&
        event.target.closest('[phx-click="toggle_mobile_cart"]')
      ) {
        this.savedScrollTop = this.el.scrollTop;
      }
    };
    this.catalog?.addEventListener("click", this.rememberOnExpand, true);
  },
  beforeUpdate() {
    this.wasExpanded = this.el.dataset.mobileCartExpanded === "true";
  },
  updated() {
    if (this.wasExpanded && this.el.dataset.mobileCartExpanded === "false") {
      requestAnimationFrame(() => {
        this.el.scrollTop = this.savedScrollTop;
      });
    }
  },
  destroyed() {
    this.catalog?.removeEventListener("click", this.rememberOnExpand, true);
  },
};
