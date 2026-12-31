import { kiosk } from "./kiosk";

const screen = kiosk({
  start: "[data-kitchen-start]",
  startOutside: true,
  fullscreenSelf: true,
  greeting: [440],
  sounds: { "kitchen:new": [880, 1175, 880, 1175] },
});

export const KitchenScreen = {
  ...screen,
  mounted() {
    screen.mounted.call(this);
    this.rememberReady = (event) => {
      const button = event.target.closest('[phx-click="ready"][phx-value-id]');
      if (button) this.el.readyForUndo = button.getAttribute("phx-value-id");
    };
    this.el.addEventListener("click", this.rememberReady, true);
  },
  destroyed() {
    this.el.removeEventListener("click", this.rememberReady, true);
    screen.destroyed.call(this);
  },
};
