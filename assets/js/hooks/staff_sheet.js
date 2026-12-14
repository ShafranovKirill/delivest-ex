export const StaffSheet = {
  mounted() {
    this.dialog = this.el.closest("dialog");
    this.closeAction = () => this.el.querySelector("[data-sheet-close]").click();
    this.cancel = (event) => {
      if (event.target !== this.dialog) return;
      event.preventDefault();
      this.closeAction();
    };
    this.guardDismiss = (event) => {
      const control = event.target.closest("[data-sheet-close], [data-sheet-overlay]");
      if (!control || control.closest("dialog") !== this.dialog) return;
      const request = new CustomEvent("staff:request-close", {
        cancelable: true, detail: {container: this.el, close: this.closeAction},
      });
      if (!document.dispatchEvent(request)) {
        event.preventDefault();
        event.stopImmediatePropagation();
      }
    };
    this.handle = this.el.querySelector('[data-slot="drawer-handle"]');
    this.startDrag = (event) => {
      if (event.pointerType === "mouse" || !event.isPrimary) return;
      this.dragStart = event.clientY;
      this.handle.setPointerCapture(event.pointerId);
    };
    this.endDrag = (event) => {
      if (this.dragStart != null && event.clientY - this.dragStart > 55) this.closeAction();
      this.dragStart = null;
    };
    this.cancelDrag = () => { this.dragStart = null; };
    this.handle?.addEventListener("pointerdown", this.startDrag);
    this.handle?.addEventListener("pointerup", this.endDrag);
    this.handle?.addEventListener("pointercancel", this.cancelDrag);
    this.dialog.addEventListener("cancel", this.cancel);
    this.dialog.addEventListener("click", this.guardDismiss, true);
    this.syncSheet();
  },
  updated() {
    this.syncSheet();
  },
  destroyed() {
    this.closeSheet();
    this.dialog.removeEventListener("cancel", this.cancel);
    this.dialog.removeEventListener("click", this.guardDismiss, true);
    this.handle?.removeEventListener("pointerdown", this.startDrag);
    this.handle?.removeEventListener("pointerup", this.endDrag);
    this.handle?.removeEventListener("pointercancel", this.cancelDrag);
  },
  syncSheet() {
    if (this.el.dataset.open !== "true") {
      this.closeSheet();
    } else if (!this.dialog.open) {
      this.returnFocusId = this.el.returnFocusTriggerId || this.el.dataset.returnFocusId;
      this.dialog.showModal();
    }
  },
  closeSheet() {
    if (!this.dialog.open) return;
    this.dialog.close();
    const id = this.returnFocusId;
    delete this.el.returnFocusTriggerId;
    if (id) requestAnimationFrame(() => {
      if (!this.dialog.open && !document.querySelector("dialog:modal")) {
        document.getElementById(id)?.focus({ preventScroll: true });
      }
    });
  },
};
