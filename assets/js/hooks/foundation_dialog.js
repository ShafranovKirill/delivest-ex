import { bindStaffActionConfirmation } from "./staff_action_confirmation.js";

export const FoundationDialog = {
  mounted() {
    this.dialog = this.el.matches("dialog") ? this.el : this.el.querySelector("dialog");
    this.cancel = (event) => {
      if (event.target !== this.dialog) return;
      event.preventDefault();
      if (this.el.dataset.pending === "true") return;
      const button = this.dismissButton();
      if (button) button.click();
      else if (this.el.dataset.dismissEvent) this.pushEvent(this.el.dataset.dismissEvent);
    };
    this.dialog.addEventListener("cancel", this.cancel);
    if (this.el.hasAttribute("data-local-prompt")) {
      this.releasePrompt = bindStaffActionConfirmation(this);
      return;
    }
    this.syncDialog();

    // A native parent owns the browser top layer. Keep its confirmation in that layer.
    if (this.el.dataset.confirmModule && !this.parentModal) this.enhanceConfirm();
  },

  dismissButton() {
    return this.dialog.querySelector("[data-dialog-dismiss]");
  },

  syncDialog(mountConfirmation) {
    if (this.confirmation) {
      this.confirmation.render();
    } else if (this.el.dataset.open === "false") {
      if (this.dialog.open) this.dialog.close();
    } else if (!this.dialog.open) {
      const active = document.activeElement;
      const trigger = this.promptRequest?.control || active;
      this.parentModal = trigger?.closest("dialog:modal") || document.querySelector("dialog:modal");
      this.returnId = this.el.dataset.focusReturnId || trigger?.id;
      this.opener = (this.returnId && document.getElementById(this.returnId)) || trigger;
      if (mountConfirmation && !this.parentModal) {
        try {
          this.confirmation = mountConfirmation(this.el, this.dialog, this.opener);
          return;
        } catch { /* Use the native confirmation when the widget cannot mount. */ }
      }
      this.dialog.showModal();
    }
  },

  loadConfirmModule() {
    return import(this.el.dataset.confirmModule);
  },

  async enhanceConfirm() {
    const request = this.promptRequest;
    let mountConfirmation;
    try {
      ({ mountConfirmation } = await this.loadConfirmModule());
    } catch {
      return; // The server-rendered confirmation already handles both actions.
    }
    if (this.disposed || request !== this.promptRequest || this.confirmation || !this.el.isConnected || !this.dialog.open ||
      !this.dialog.contains(document.activeElement)) return;
    this.dialog.close();
    try {
      this.confirmation = mountConfirmation(this.el, this.dialog, this.opener);
    } catch {
      this.dialog.showModal();
    }
  },

  updated() {
    if (!this.releasePrompt) this.syncDialog();
  },

  destroyed() {
    this.disposed = true;
    this.releasePrompt?.();
    this.dialog.removeEventListener("cancel", this.cancel);
    this.confirmation?.unmount();
    if (this.dialog.open) this.dialog.close();
    if (this.opener) requestAnimationFrame(() => {
      const target = (this.returnId && document.getElementById(this.returnId)) || this.opener;
      const active = document.activeElement;
      if (target?.isConnected && (active === document.body || !active?.isConnected)) {
        target.focus({ preventScroll: true });
      }
    });
  },
};
