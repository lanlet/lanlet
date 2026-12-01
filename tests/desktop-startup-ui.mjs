import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";

const source = readFileSync(new URL("../desktop/app.js", import.meta.url), "utf8");
const events = { addEventListener() {} };
const browser = vm.createContext({
  window: events,
  location: { hash: "" },
  sessionStorage: { getItem: () => null },
  matchMedia: () => events,
  setInterval() {},
  // The ordinary startup request remains pending while we exercise the renderer.
  fetch: () => new Promise(() => {}),
});
vm.runInContext(source, browser);

test("Settings offers removal only for an owned startup entry needing cleanup", () => {
  for (const [status, expected] of [
    [{ registered: true, available: false, enabled: true }, "cleanup"],
    [{ registered: true, available: false, enabled: false }, "cleanup"],
    [{ registered: true, available: true, enabled: false }, "cleanup"],
    [{ registered: true, available: true, enabled: true }, "switch"],
    [{ registered: false, available: true, enabled: false }, "switch"],
    [{ registered: false, available: false, enabled: false }, "unavailable"],
  ]) {
    browser.fixture = status;
    const html = vm.runInContext("state = {}; startupStatus = fixture; settings()", browser);
    assert.equal(html.includes('data-action="cleanup-startup"'), expected === "cleanup");
    assert.equal(html.includes('data-action="toggle-startup"'), expected === "switch");
  }
});
