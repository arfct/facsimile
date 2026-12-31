import { env, SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";

// The product site in ../site, served beside the API. See "The site" in the README.

// The five pages reach the Worker first (run_worker_first in wrangler.jsonc).
const get = (path: string, host = "facsimile.fyi") => SELF.fetch(`https://${host}${path}`, { redirect: "manual" });
// Every other static path is answered without the Worker. SELF.fetch calls the
// Worker whatever the path, so these ask the static files directly.
const file = (path: string) => env.ASSETS.fetch(`https://facsimile.fyi${path}`, { redirect: "manual" });

describe("the site", () => {
  it.each([
    ["/", "<h1>Fax your friends on the go.</h1>"],
    ["/privacy", "<h1>Privacy</h1>"],
    ["/terms", "<h1>Terms</h1>"],
    ["/support", "<h1>Support</h1>"],
    ["/printers", "<h1>Get a printer</h1>"],
  ])("serves %s with the response headers", async (path, text) => {
    const r = await get(path);
    expect(r.status).toBe(200);
    expect(r.headers.get("content-type")).toContain("text/html");
    const html = await r.text();
    expect(html).toContain(text);
    // Opened over the app, the printers page has no header.
    if (path !== "/printers") {
      expect(html).toContain('<a class="eyebrow" href="https://artifact.com/" aria-label="Artifact"><svg ');
    }
    const csp = r.headers.get("content-security-policy") ?? "";
    expect(csp).toContain("default-src 'none'");
    expect(csp).not.toContain("unsafe");
    expect(csp).not.toContain("http");
    expect(r.headers.get("referrer-policy")).toBe("strict-origin-when-cross-origin");
    expect(r.headers.get("x-content-type-options")).toBe("nosniff");
    expect(r.headers.get("permissions-policy")).toContain("camera=()");
  });

  it("lets only the home page run its own script and play its own sound", async () => {
    const home = (await get("/")).headers.get("content-security-policy") ?? "";
    expect(home).toContain("script-src 'self'");
    expect(home).toContain("media-src 'self'");
    for (const path of ["/privacy", "/terms", "/support", "/printers"]) {
      const csp = (await get(path)).headers.get("content-security-policy") ?? "";
      expect(csp, path).not.toContain("script-src");
      expect(csp, path).not.toContain("media-src");
    }
  });

  it("lists the same printers on /printers as on the home page", async () => {
    const table = async (path: string) =>
      /<div class="table">[\s\S]*?<\/div>/.exec(await (await get(path)).text())?.[0];
    const home = await table("/");
    expect(home).toContain("<tbody>");
    expect(await table("/printers")).toBe(home);
  });

  it("answers an unknown path with the 404 page", async () => {
    const r = await file("/no-such-page");
    expect(r.status).toBe(404);
    const html = await r.text();
    expect(html).toContain("<h1>Not found</h1>");
    expect(html).toContain('href="/"');
    expect(r.headers.get("content-security-policy")).toContain("default-src 'none'");
  });

  it("sends the .html paths to the bare ones", async () => {
    const r = await file("/privacy.html");
    expect(r.status).toBe(307);
    expect(r.headers.get("location")).toBe("/privacy");
  });

  it("does not serve the pages on the print host", async () => {
    for (const path of ["/", "/privacy", "/terms", "/support", "/printers"]) {
      const r = await get(path, "print.facsimile.fyi");
      expect(r.status).toBe(404);
      expect(await r.json()).toEqual({ error: "not-found" });
    }
  });

  it("still serves the fonts, the forms and the renderer", async () => {
    for (const path of ["/fonts/RobotoFlex.woff2", "/forms/standard.css", "/render/base.css", "/render/"]) {
      const r = await file(path);
      expect(r.status, path).toBe(200);
      await r.arrayBuffer();
    }
    // The renderer runs scripts under its own policy, so the site's is not laid over it.
    const render = await file("/render/");
    expect(render.headers.get("content-security-policy")).toBeNull();
    expect(render.headers.get("x-content-type-options")).toBe("nosniff");
    await render.arrayBuffer();
  });

  it("serves the fax line sound demo under its own policy", async () => {
    for (const path of ["/fax-line/", "/fax-line/fax.js"]) {
      const r = await file(path);
      expect(r.status, path).toBe(200);
      expect(r.headers.get("content-security-policy")).toBeNull();
      await r.arrayBuffer();
    }
  });

  it("leaves the API as it was", async () => {
    const r = await get("/api/v1/nothing");
    expect(r.status).toBe(404);
    expect(await r.json()).toEqual({ error: "not-found" });
  });
});
