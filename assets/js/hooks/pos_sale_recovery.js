export const PosSaleRecovery = {
  mounted() {
    this.workspace = this.el.closest("#pos");
    this.key = "delivest:pos-sale:" + this.el.dataset.scope;
    this.remember = (event) => {
      const confirm = event.target.closest("#pos-confirm");
      if (confirm && !confirm.disabled) {
        sessionStorage.setItem(this.key, confirm.getAttribute("phx-value-cart"));
      }
    };
    this.workspace.addEventListener("click", this.remember, true);
    this.recover();
  },

  updated() {
    if (this.el.dataset.done === "true") sessionStorage.removeItem(this.key);
  },

  reconnected() {
    this.recover();
  },

  recover() {
    const cart = sessionStorage.getItem(this.key);
    if (!cart) return;
    this.pushEvent("recover_sale", { cart }, () => {
      if (sessionStorage.getItem(this.key) === cart) sessionStorage.removeItem(this.key);
    });
  },

  destroyed() {
    this.workspace.removeEventListener("click", this.remember, true);
  },
};
