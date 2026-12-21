import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";

// The renderer package's manifest (scripts/build-forms.mjs), read as an app
// reads it: from the static files the Worker serves.

const file = (path: string) => env.ASSETS.fetch(`https://facsimile.fyi${path}`);

type Manifest = {
  version: string;
  api: number;
  root: string;
  forms: { id: string; label: string; re: boolean; checks: { name: string; label: string }[] }[];
  templates: string[];
  files: Record<string, string>;
};

async function manifest(path = "/render/manifest.json"): Promise<Manifest> {
  const r = await file(path);
  expect(r.status, path).toBe(200);
  return (await r.json()) as Manifest;
}

async function sha256(data: ArrayBuffer): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", data));
  return `sha256-${[...digest].map((b) => b.toString(16).padStart(2, "0")).join("")}`;
}

/** Each element with data-check, in order, with its printed text. */
function templateChecks(html: string) {
  const template = html.match(/<template>([\s\S]*)<\/template>/)?.[1] ?? "";
  const checks = [...template.matchAll(/<(\w+)[^>]*\sdata-check="([^"]+)"[^>]*>([\s\S]*?)<\/\1>/g)].map((m) => ({
    name: m[2] ?? "",
    label: (m[3] ?? "")
      .replace(/<[^>]*>/g, "")
      .replace(/\s+/g, " ")
      .trim(),
  }));
  return { template, checks };
}

describe("the renderer manifest", () => {
  it("is served with no-cache at both paths, with the same content", async () => {
    for (const path of ["/render/manifest.json", "/render/api/1/manifest.json"]) {
      const r = await file(path);
      expect(r.status, path).toBe(200);
      expect(r.headers.get("cache-control"), path).toBe("no-cache");
      await r.arrayBuffer();
    }
    expect(await manifest("/render/api/1/manifest.json")).toEqual(await manifest());
  });

  it("names api 1, a 12-digit version and the site root", async () => {
    const m = await manifest();
    expect(m.api).toBe(1);
    expect(m.version).toMatch(/^[0-9a-f]{12}$/);
    expect(m.root).toBe("/");
  });

  it("offers the forms of forms.json, in its order", async () => {
    const m = await manifest();
    const list = (await (await file("/forms/forms.json")).json()) as {
      forms: { id: string; label: string; offered?: boolean }[];
    };
    const offered = list.forms.filter((f) => f.offered !== false);
    expect(m.forms.map((f) => [f.id, f.label])).toEqual(offered.map((f) => [f.id, f.label]));
    for (const id of list.forms.map((f) => f.id)) expect(m.templates).toContain(id);
  });

  it("gives each form the checks and RE line its template has", async () => {
    const m = await manifest();
    expect(m.forms.length).toBeGreaterThan(0);
    for (const form of m.forms) {
      const r = await file(`/forms/${form.id}.html`);
      expect(r.status, form.id).toBe(200);
      const { template, checks } = templateChecks(await r.text());
      expect(form.checks, form.id).toEqual(checks);
      expect(form.re, form.id).toBe(template.includes('data-slot="re"'));
    }
  });

  it("hashes every file as served, and carries no fonts", async () => {
    const m = await manifest();
    expect(Object.keys(m.files)).toContain("render/index.html");
    expect(Object.keys(m.files)).toContain("render/render.js");
    for (const [path, hash] of Object.entries(m.files)) {
      expect(path.startsWith("fonts/"), path).toBe(false);
      const r = await file(`/${path}`);
      expect(r.status, path).toBe(200);
      expect(await sha256(await r.arrayBuffer()), path).toBe(hash);
    }
  });

  it("lists every stylesheet the page links", async () => {
    const m = await manifest();
    const page = await (await file("/render/index.html")).text();
    for (const [, href = ""] of page.matchAll(/href="\.\.\/(forms\/[^"]+\.css)"/g)) {
      expect(m.files[href], href).toMatch(/^sha256-/);
    }
  });
});
