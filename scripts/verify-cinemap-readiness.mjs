import assert from "node:assert/strict";
import fs from "node:fs";
import vm from "node:vm";

const source = fs.readFileSync(new URL("../Sources/ClipSlotsKit/Resources/CinemapOriginal/host-bridge.js", import.meta.url), "utf8");
const checks = [];
for (const alreadyMounted of [false, true]) {
  const notifications = [], events = new Map(), observers = [], frames = [];
  const html = {dataset: alreadyMounted ? {homeReady: "1"} : {}};
  class MutationObserver {
    constructor(callback) { this.callback = callback; observers.push(this); }
    observe(target, options) { this.options = options; this.connected = true; }
    disconnect() { this.connected = false; }
  }
  class CanvasRenderingContext2D {}
  CanvasRenderingContext2D.prototype.drawImage = () => {};
  const window = {
    webkit: {messageHandlers: {cinemap: {postMessage: body => notifications.push(body)}}},
    addEventListener: (name, callback) => events.set(name, callback),
    dispatchEvent() {}
  };
  vm.runInNewContext(source, {
    window, document: {documentElement: html}, CanvasRenderingContext2D, MutationObserver,
    HTMLVideoElement: class {}, HTMLMediaElement: {},
    CustomEvent: class {}, requestAnimationFrame: callback => frames.push(callback)
  });
  events.get("DOMContentLoaded")();
  assert.deepEqual(notifications.map(row => row.action), ["bridgeReady"]);
  checks.push({name: `DOMContentLoaded is transport readiness only (preexisting marker ${alreadyMounted})`, passed: true});
  if (!alreadyMounted) {
    const observer = observers.find(row => row.options.attributeFilter.includes("data-home-ready"));
    observer.callback();
    assert.equal(frames.length, 0, "Unrelated mutations cannot reveal the page");
    html.dataset.homeReady = "1";
    observer.callback();
    assert.equal(observer.connected, false);
  }
  assert.equal(frames.length, 1);
  frames.shift()();
  assert.deepEqual(notifications.map(row => row.action), ["bridgeReady"]);
  frames.shift()();
  assert.deepEqual(notifications.map(row => row.action), ["bridgeReady", "ready"]);
  assert.equal(frames.length, 0);
  checks.push({name: `Original home readiness reveals after two frames (preexisting marker ${alreadyMounted})`, passed: true});
}
console.log(JSON.stringify({completed: true, failed: 0, checks}, null, 2));
