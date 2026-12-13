import { SELF } from "cloudflare:test";

let counter = 0;
// A fresh 555 number for each call, so tests do not depend on storage isolation.
export function number(): string {
  counter += 1;
  return `+1${String(Math.floor(Math.random() * 800) + 200)}555${String(counter).padStart(4, "0")}`;
}

// The code vitest.config.ts sets as VERIFY_DEV_CODE.
export const DEV_CODE = "000000";

// A fresh client address, so the per-address hourly limit is per test.
export function address(): string {
  return `10.${Math.floor(Math.random() * 256)}.${Math.floor(Math.random() * 256)}.${Math.floor(Math.random() * 256)}`;
}

export async function requestCode(num: string, ip = address()): Promise<Response> {
  return call("/api/v1/verifications", { method: "POST", body: { number: num }, headers: { "cf-connecting-ip": ip } });
}

export async function call(
  path: string,
  opts: { method?: string; token?: string; body?: unknown; headers?: Record<string, string> } = {},
): Promise<Response> {
  const headers: Record<string, string> = { ...opts.headers };
  if (opts.token) headers.authorization = `Bearer ${opts.token}`;
  let body: BodyInit | undefined;
  if (opts.body instanceof Uint8Array) body = opts.body;
  else if (opts.body !== undefined) {
    body = JSON.stringify(opts.body);
    headers["content-type"] ??= "application/json";
  }
  return SELF.fetch(`https://facsimile.test${path}`, { method: opts.method ?? "GET", headers, body });
}

export interface Machine {
  id: string;
  token: string;
  number: string;
  handle: string;
}

// Claims with the dev code, or with `token` (and no code) when given.
export async function claim(name: string, num = number(), token?: string): Promise<Machine> {
  const r = await call("/api/v1/machines", {
    method: "POST",
    token,
    body: { name, number: num, kind: "phone", width: 384, ...(token ? {} : { code: DEV_CODE }) },
  });
  if (r.status !== 201) throw new Error(`claim ${r.status} ${await r.text()}`);
  return (await r.json()) as Machine;
}

export async function send(
  from: Pick<Machine, "token">,
  to: string[],
  html: string,
  photos: string[] = [],
  id = crypto.randomUUID(),
) {
  const r = await call("/api/v1/faxes", { method: "POST", token: from.token, body: { id, to, html, photos } });
  return { status: r.status, id, body: (await r.json()) as Record<string, unknown> };
}

export async function poll(s: Machine, wait = 0): Promise<Response> {
  return call(`/v1/machines/${s.id}/poll?wait=${wait}`, { token: s.token });
}
