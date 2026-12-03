import { ring } from "./alarm.js";

export const kiosk = ({ start, greeting, sounds, startOutside = false, fullscreenSelf = false }) => ({
  mounted() {
    this.started = false;
    this.fullscreen = false;
    this.wakeRequest = null;
    this.onStart = (event) => {
      if (event.target.closest(start)) this.start();
    };
    this.onStop = (event) => {
      if (event.target.closest("[data-kitchen-stop]")) document.exitFullscreen?.().catch(() => {});
    };
    (startOutside ? document : this.el).addEventListener("click", this.onStart);
    this.el.addEventListener("click", this.onStop);
    this.onVisible = () => {
      if (document.visibilityState === "visible") this.keepAwake();
      else this.releaseWakeLock();
    };
    this.onFullscreen = () => {
      const active = document.fullscreenElement === (fullscreenSelf ? this.el : document.documentElement);
      if (fullscreenSelf && this.fullscreen && !active) {
        this.started = false;
        this.releaseWakeLock();
      }
      this.fullscreen = active;
      this.el.toggleAttribute("data-fullscreen", active);
    };
    document.addEventListener("visibilitychange", this.onVisible);
    document.addEventListener("fullscreenchange", this.onFullscreen);
    Object.entries(sounds).forEach(([event, tones]) => this.handleEvent(event, () => ring(tones)));
  },
  destroyed() {
    (startOutside ? document : this.el).removeEventListener("click", this.onStart);
    this.el.removeEventListener("click", this.onStop);
    document.removeEventListener("visibilitychange", this.onVisible);
    document.removeEventListener("fullscreenchange", this.onFullscreen);
    this.started = false;
    this.releaseWakeLock();
  },
  async start() {
    this.started = true;
    ring(greeting);
    try {
      await (fullscreenSelf ? this.el : document.documentElement).requestFullscreen?.();
    } catch (_error) {}
    await this.keepAwake();
  },
  releaseWakeLock() {
    const lock = this.wakeRequest?.lock;
    this.wakeRequest = null;
    lock?.release().catch(() => {});
  },
  async keepAwake() {
    if (!this.started || document.visibilityState !== "visible" || !navigator.wakeLock) return;
    if (this.wakeRequest && !this.wakeRequest.lock?.released) return;

    const request = {};
    this.wakeRequest = request;
    try {
      const lock = await navigator.wakeLock.request("screen");
      if (this.wakeRequest === request) request.lock = lock;
      else await lock.release();
    } catch (_error) {
      if (this.wakeRequest === request) this.wakeRequest = null;
    }
  },
});
