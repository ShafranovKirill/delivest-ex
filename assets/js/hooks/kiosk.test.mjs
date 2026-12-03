import assert from "node:assert/strict";
import test from "node:test";
import { kiosk } from "./kiosk.js";

function setup({ kitchen = true, fullscreen = true } = {}) {
  const page = Object.assign(new EventTarget(), {
    visibilityState: "visible", fullscreenElement: null, documentElement: {},
  });
  const el = Object.assign(new EventTarget(), { toggleAttribute() {} });
  const target = kitchen ? el : page.documentElement;
  const setFullscreen = (element) => {
    page.fullscreenElement = element;
    page.dispatchEvent(new Event("fullscreenchange"));
  };
  if (fullscreen) target.requestFullscreen = async () => setFullscreen(target);
  page.exitFullscreen = async () => setFullscreen(null);
  globalThis.document = page;
  globalThis.localStorage = { getItem: () => "off" };
  const requests = [];
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: {
    wakeLock: { request: () => new Promise(resolve => requests.push(resolve)) },
  } });
  const hook = { el, ...kiosk({ start: "[data-start]", fullscreenSelf: kitchen, greeting: [], sounds: {} }) };
  hook.mounted();
  const visibility = (state) => {
    page.visibilityState = state;
    page.dispatchEvent(new Event("visibilitychange"));
  };
  const grant = (index) => {
    const lock = { released: false, async release() { this.released = true; } };
    requests[index](lock);
    return lock;
  };
  return { hook, page, requests, visibility, grant };
}

for (const exit of ["button", "Escape"]) {
  test('kitchen releases its screen wake lock on fullscreen exit via ' + exit, async () => {
    const { hook, page, requests, visibility, grant } = setup();
    const starting = hook.start();
    await Promise.resolve();
    await hook.start();
    assert.equal(requests.length, 1);
    const lock = grant(0);
    await starting;
    if (exit === "button") hook.onStop({ target: { closest: () => true } });
    else await page.exitFullscreen();
    assert.equal(lock.released, true);
    visibility("hidden");
    visibility("visible");
    assert.equal(requests.length, 1);
    hook.destroyed();
  });
}

test("late wake locks from an earlier kitchen session or destroyed hook are released", async () => {
  const { hook, page, requests, grant } = setup();
  const first = hook.start();
  await Promise.resolve();
  await page.exitFullscreen();
  const second = hook.start();
  await Promise.resolve();
  assert.equal(requests.length, 2);
  const old = grant(0);
  await first;
  assert.equal(old.released, true);
  hook.destroyed();
  const late = grant(1);
  await second;
  assert.equal(late.released, true);
});

for (const options of [{ kitchen: false }, { fullscreen: false }]) {
  test('a started display reacquires its lock on visibility change ' + JSON.stringify(options), async () => {
    const { hook, page, requests, visibility, grant } = setup(options);
    const started = hook.start();
    await Promise.resolve();
    const original = grant(0);
    await started;
    await page.exitFullscreen();
    assert.equal(original.released, false);
    visibility("hidden");
    assert.equal(original.released, true);
    visibility("visible");
    visibility("visible");
    assert.equal(requests.length, 2);
    const replacement = grant(1);
    await Promise.resolve();
    hook.destroyed();
    assert.equal(replacement.released, true);
  });
}
