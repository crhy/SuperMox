// Drive headless Chrome at a real phone/tablet viewport via CDP and save the
// page's CHECK results plus a screenshot. Used by scripts/android-emulator-test.sh
// headless mode: --window-size alone does not change innerWidth in Chrome 159,
// so Emulation.setDeviceMetricsOverride sets the viewport per size.
// usage: node android-emulator-cdp.mjs URL WIDTH HEIGHT OUTPREFIX
const [url, w, h, prefix] = process.argv.slice(2);
const port = process.env.CDP_PORT || 9223;
if (!url || !w || !h || !prefix) {
  console.error("usage: android-emulator-cdp.mjs URL WIDTH HEIGHT OUTPREFIX");
  process.exit(2);
}
const res = await fetch(`http://127.0.0.1:${port}/json/new?${encodeURIComponent(url)}`, { method: "PUT" });
if (!res.ok) {
  console.error(`CDP json/new failed: ${res.status}`);
  process.exit(1);
}
const target = await res.json();
const ws = new WebSocket(target.webSocketDebuggerUrl);
let nextId = 0;
const pending = new Map();
function send(method, params) {
  return new Promise((resolve, reject) => {
    const id = ++nextId;
    pending.set(id, { method, resolve, reject });
    ws.send(JSON.stringify({ id, method, params }));
  });
}
ws.onmessage = (ev) => {
  const msg = JSON.parse(ev.data);
  if (msg.id && pending.has(msg.id)) {
    const p = pending.get(msg.id);
    pending.delete(msg.id);
    if (msg.error) p.reject(new Error(`${p.method}: ${msg.error.message}`));
    else if (msg.result && msg.result.exceptionDetails) p.reject(new Error(`${p.method}: ${msg.result.exceptionDetails.text}`));
    else p.resolve(msg.result);
  }
};
await new Promise((resolve, reject) => {
  ws.onopen = resolve;
  ws.onerror = () => reject(new Error("CDP websocket failed"));
});
await send("Page.enable", {});
await send("Emulation.setDeviceMetricsOverride", {
  width: Number(w),
  height: Number(h),
  deviceScaleFactor: 1,
  mobile: true,
});
await send("Page.navigate", { url });
await new Promise((resolve) => setTimeout(resolve, 2500));
const expr = `JSON.stringify({ results: (document.getElementById("results") || { textContent: "NO-RESULTS" }).textContent, innerWidth: window.innerWidth, scrollWidth: document.documentElement.scrollWidth })`;
const evaluated = await send("Runtime.evaluate", { expression: expr, returnByValue: true });
const shot = await send("Page.captureScreenshot", { format: "png" });
const { writeFileSync } = await import("node:fs");
writeFileSync(`${prefix}.dom`, `${evaluated.result.value}\n`);
writeFileSync(`${prefix}.png`, Buffer.from(shot.data, "base64"));
ws.close();