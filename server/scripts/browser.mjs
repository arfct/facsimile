// A headless Chrome for the checks that need the renderer page drawn, driven
// over the DevTools protocol with Node's own WebSocket, so it needs no package.
import { spawn } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { delimiter, join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";

/** The Chrome to use: $CHROME, the Mac app, or one on the PATH. Null when there is none. */
export function findChrome() {
  if (process.env.CHROME) return process.env.CHROME;
  const names = ["google-chrome", "google-chrome-stable", "chromium", "chromium-browser"];
  const onPath = (process.env.PATH ?? "").split(delimiter).flatMap((dir) => names.map((n) => join(dir, n)));
  const mac = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
  return [mac, ...onPath].find((p) => existsSync(p)) ?? null;
}

/** Opens `url` and calls `use` with `{ evaluate, shoot }`; Chrome ends with it. */
export async function withPage(chrome, url, use) {
  const profile = mkdtempSync(join(tmpdir(), "facsimile-check-"));
  const args = ["--headless=new", "--remote-debugging-port=0", `--user-data-dir=${profile}`, "--no-first-run"];
  args.push("--no-default-browser-check", "--hide-scrollbars", "--force-device-scale-factor=1");
  args.push("--password-store=basic", "--use-mock-keychain", "about:blank");
  // Chrome on a Mac makes its default data folder in the home folder even when
  // it is given another, and crashes where it cannot, as in CI's account. Its
  // home is the profile folder here.
  const env = { ...process.env, HOME: profile, CFFIXED_USER_HOME: profile };
  const proc = spawn(chrome, args, { stdio: ["ignore", "ignore", "pipe"], env });
  // What Chrome says, for the error when it does not start.
  let said = "";
  proc.stderr.on("data", (d) => {
    said = (said + d).slice(-4000);
  });
  const ended = new Promise((resolve) => proc.once("exit", resolve));
  let ws = null;
  try {
    const portFile = join(profile, "DevToolsActivePort");
    for (let i = 0; !existsSync(portFile) || !readFileSync(portFile, "utf8").includes("\n"); i++) {
      const end = proc.exitCode ?? proc.signalCode;
      if (i > 300 || end !== null) {
        const why = end === null ? "still running after 30 s" : `ended with ${end}`;
        throw new Error(`Chrome did not open its DevTools port (${why})\n${said}`);
      }
      await sleep(100);
    }
    const port = readFileSync(portFile, "utf8").split("\n")[0];
    const pages = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
    ws = new WebSocket(pages.find((p) => p.type === "page").webSocketDebuggerUrl);
    await new Promise((resolve, reject) => {
      ws.onopen = resolve;
      ws.onerror = () => reject(new Error("no DevTools connection"));
    });
    const waiting = new Map();
    ws.onmessage = (e) => {
      const m = JSON.parse(e.data);
      waiting.get(m.id)?.(m);
      waiting.delete(m.id);
    };
    let id = 0;
    const call = async (method, params = {}) => {
      id += 1;
      const answer = new Promise((resolve) => waiting.set(id, resolve));
      ws.send(JSON.stringify({ id, method, params }));
      const timeout = sleep(30000, { error: { message: "no answer in 30 s" } }, { ref: false });
      const m = await Promise.race([answer, timeout]);
      if (m.error) throw new Error(`${method}: ${m.error.message}`);
      return m.result;
    };
    const evaluate = async (expression) => {
      const r = await call("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
      if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text);
      return r.result.value;
    };
    // A PNG in base64, one pixel per dot. Chrome writes the same pixels as
    // the same bytes, so two can be compared as they are.
    const shoot = async ({ width, height, top = 0, rows = height }) => {
      await call("Emulation.setDeviceMetricsOverride", { width, height, deviceScaleFactor: 1, mobile: false });
      const clip = { x: 0, y: top, width, height: rows, scale: 1 };
      return (await call("Page.captureScreenshot", { format: "png", captureBeyondViewport: true, clip })).data;
    };
    await call("Page.navigate", { url });
    for (let i = 0; !(await evaluate("document.readyState === 'complete' && !!window.facsimile")); i++) {
      if (i > 300) throw new Error(`${url} did not load`);
      await sleep(100);
    }
    return await use({ evaluate, shoot });
  } finally {
    ws?.close();
    proc.kill();
    await ended;
    rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
  }
}
