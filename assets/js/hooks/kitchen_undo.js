export const KitchenUndo = {
  mounted() {
    const screen = this.el.closest("#kitchen-screen");
    const orderId = this.el.getAttribute("phx-value-id");
    if (!screen || screen.readyForUndo !== orderId) return;
    screen.readyForUndo = null;

    this.reveal = () => {
      if (this.el.isConnected) this.el.scrollIntoView({ block: "nearest", inline: "nearest" });
    };
    this.frame = requestAnimationFrame(() => {
      this.frame = requestAnimationFrame(() => {
        this.reveal();
        this.timer = setTimeout(this.reveal, 120);
      });
    });
  },
  destroyed() {
    cancelAnimationFrame(this.frame);
    clearTimeout(this.timer);
  },
};
