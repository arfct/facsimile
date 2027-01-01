// Email addresses as machines (hidden). The real path runs with a fake EMAIL
// binding that keeps what it was asked to send; no mail leaves the test.
import { createExecutionContext, env } from "cloudflare:test";
import { afterEach, describe, expect, it, vi } from "vitest";
import { putCode, takeCode } from "../src/codes";
import { addressKey, CODE_TTL_MS, cleanEmail, codeMail, MAX_WRONG, maskEmail, newCode } from "../src/email";
import worker, { mask } from "../src/index";
import { CODES_PER_NUMBER } from "../src/verify";
import { address, call, claim, DEV_CODE, number, poll, requestCode, send } from "./helpers";

const HTML = "<article><p>Hi</p></article>";

let counter = 0;
// A fresh address for each call, on the reserved example.com domain.
function email(local = "margot"): string {
  counter += 1;
  return `${local}.${counter}.${Math.floor(Math.random() * 1e9)}@example.com`;
}

interface Sent {
  to: string;
  from: { email: string; name: string };
  subject: string;
  text: string;
}

function fakeMail(fail = false) {
  const sent: Sent[] = [];
  const binding = {
    async send(m: Sent) {
      if (fail) throw new Error("send failed");
      sent.push(m);
      return { messageId: "test" };
    },
  };
  return { sent, binding: binding as unknown as SendEmail };
}

const codeIn = (m: Sent | undefined) => /YOUR CODE IS (\d{6})\./.exec(m?.text ?? "")?.[1] ?? "";

// The Worker with the dev code off: codes are made and mailed for real, to `mail`.
async function real(
  mail: SendEmail | undefined,
  path: string,
  body: unknown,
  opts: { ip?: string; extra?: Record<string, unknown> } = {},
): Promise<Response> {
  const req = new Request(`https://facsimile.test${path}`, {
    method: "POST",
    headers: { "content-type": "application/json", "cf-connecting-ip": opts.ip ?? address() },
    body: JSON.stringify(body),
  });
  return worker.fetch(
    req as Parameters<typeof worker.fetch>[0],
    {
      ...env,
      VERIFY_DEV_CODE: "",
      EMAIL: mail,
      ...opts.extra,
    } as typeof env,
    createExecutionContext(),
  );
}

const claimBody = (addr: string, code: string, name = "Margot") => ({
  name,
  number: addr,
  kind: "phone",
  width: 384,
  code,
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe("email addresses", () => {
  it("validates simply and lower-cases", () => {
    expect(cleanEmail(" Margot@Example.COM ")).toBe("margot@example.com");
    expect(cleanEmail("m.o+fax@mail.example.co.uk")).toBe("m.o+fax@mail.example.co.uk");
    for (const bad of ["@example.com", "margot@", "margot@example", "a b@example.com", "a@b@example.com", "m@-x.com"]) {
      expect(cleanEmail(bad)).toBeNull();
    }
    expect(cleanEmail(`${"a".repeat(65)}@example.com`)).toBeNull();
  });

  it("masks an address as one machine shows it to another", () => {
    expect(maskEmail("margot@example.com")).toBe("m***@example.com");
    expect(mask("margot@example.com")).toBe("m***@example.com");
    expect(mask("+15105550188")).toBe("+151****0188");
  });

  it("makes six-digit codes", () => {
    const codes = new Set(Array.from({ length: 200 }, newCode));
    for (const c of codes) expect(c).toMatch(/^\d{6}$/);
    expect(codes.size).toBeGreaterThan(190);
  });

  it("refuses a bad address with 400 bad-number", async () => {
    const r = await requestCode("margot@example");
    expect(r.status).toBe(400);
    expect(await r.json()).toEqual({ error: "bad-number" });
  });

  it("claims with the dev code, no mail, and stores the address lower-cased", async () => {
    const addr = email("Margot");
    const mail = fakeMail();
    // The dev code takes over with the binding present, as in `npm run dev`.
    const devEnv = { ...env, EMAIL: mail.binding } as typeof env;
    const ask = new Request("https://facsimile.test/api/v1/verifications", {
      method: "POST",
      headers: { "content-type": "application/json", "cf-connecting-ip": address() },
      body: JSON.stringify({ number: addr.toUpperCase() }),
    });
    expect(
      (await worker.fetch(ask as Parameters<typeof worker.fetch>[0], devEnv, createExecutionContext())).status,
    ).toBe(202);
    expect(mail.sent).toHaveLength(0);
    const r = await call("/api/v1/machines", { method: "POST", body: claimBody(addr.toUpperCase(), DEV_CODE) });
    expect(r.status).toBe(201);
    expect(((await r.json()) as { number: string }).number).toBe(addr.toLowerCase());
    const wrong = await call("/api/v1/machines", { method: "POST", body: claimBody(email(), "123456") });
    expect(wrong.status).toBe(403);
  });

  it("mails a code, claims with it once, and keeps neither the address nor the code", async () => {
    const addr = email();
    const mail = fakeMail();
    expect((await real(mail.binding, "/api/v1/verifications", { number: addr })).status).toBe(202);
    expect(mail.sent).toHaveLength(1);
    const m = mail.sent[0] as Sent;
    expect(m.to).toBe(addr);
    expect(m.from).toEqual({ email: "hello@facsimile.fyi", name: "FACSIMILE" });
    const code = codeIn(m);
    expect(code).toMatch(/^\d{6}$/);
    expect(m.subject).toBe(`FACSIMILE CODE ${code}`);
    expect(m.text).toBe(codeMail(code).text);
    expect(m.text).toBe(m.text.toUpperCase());

    const rows = await env.DB.prepare("SELECT * FROM email_codes").all();
    const dump = JSON.stringify(rows.results);
    expect(dump).not.toContain(addr);
    expect(dump).not.toContain(`"${code}"`);
    expect(dump).not.toContain(`:${code}`);

    const ok = await real(mail.binding, "/api/v1/machines", claimBody(addr, code));
    expect(ok.status).toBe(201);
    // Used once.
    const again = await real(mail.binding, "/api/v1/machines", claimBody(addr, code));
    expect(again.status).toBe(403);
    expect(await again.json()).toEqual({ error: "code-rejected" });
  });

  it("rejects a wrong code, and an expired one", async () => {
    const addr = email();
    const mail = fakeMail();
    await real(mail.binding, "/api/v1/verifications", { number: addr });
    const code = codeIn(mail.sent[0]);
    const wrong = code === "000001" ? "000002" : "000001";
    const r = await real(mail.binding, "/api/v1/machines", claimBody(addr, wrong));
    expect(r.status).toBe(403);
    expect(await r.json()).toEqual({ error: "code-rejected" });
    // Ten minutes on: the right code is no good.
    await env.DB.prepare("UPDATE email_codes SET expires = expires - ?").bind(CODE_TTL_MS).run();
    expect((await real(mail.binding, "/api/v1/machines", claimBody(addr, code))).status).toBe(403);
  });

  it(`takes ${MAX_WRONG - 1} wrong guesses, but not ${MAX_WRONG}`, async () => {
    const tryWith = async (wrongs: number) => {
      const addr = email();
      const mail = fakeMail();
      await real(mail.binding, "/api/v1/verifications", { number: addr });
      const code = codeIn(mail.sent[0]);
      const wrong = code === "999999" ? "999998" : "999999";
      for (let i = 0; i < wrongs; i++) {
        expect((await real(mail.binding, "/api/v1/machines", claimBody(addr, wrong))).status).toBe(403);
      }
      return (await real(mail.binding, "/api/v1/machines", claimBody(addr, code))).status;
    };
    expect(await tryWith(MAX_WRONG - 1)).toBe(201);
    expect(await tryWith(MAX_WRONG)).toBe(403);
  });

  it("counts guesses made at once, and takes the right code once", async () => {
    const key = await addressKey(email());
    const code = await putCode(env.DB, key);
    const wrong = code === "999999" ? "999998" : "999999";
    const guesses = [...Array<string>(20).fill(wrong), code];
    expect(await Promise.all(guesses.map((g) => takeCode(env.DB, key, g)))).not.toContain(true);

    const fresh = await putCode(env.DB, key);
    const claims = await Promise.all(Array.from({ length: 5 }, () => takeCode(env.DB, key, fresh)));
    expect(claims.filter(Boolean)).toHaveLength(1);
  });

  it("replaces the code when another is asked for", async () => {
    const addr = email();
    const mail = fakeMail();
    await real(mail.binding, "/api/v1/verifications", { number: addr });
    await real(mail.binding, "/api/v1/verifications", { number: addr });
    const [first, second] = mail.sent.map(codeIn);
    if (first !== second) {
      expect((await real(mail.binding, "/api/v1/machines", claimBody(addr, first as string))).status).toBe(403);
    }
    expect((await real(mail.binding, "/api/v1/machines", claimBody(addr, second as string))).status).toBe(201);
  });

  it("answers 503 verification-unavailable without the binding or when the send fails", async () => {
    const addr = email();
    const r = await real(undefined, "/api/v1/verifications", { number: addr });
    expect(r.status).toBe(503);
    expect(await r.json()).toEqual({ error: "verification-unavailable" });
    expect((await real(undefined, "/api/v1/machines", claimBody(addr, "123456"))).status).toBe(503);

    const failing = fakeMail(true);
    const f = await real(failing.binding, "/api/v1/verifications", { number: addr });
    expect(f.status).toBe(503);
    expect(await f.json()).toEqual({ error: "verification-unavailable" });
  });

  it("needs no Twilio, and with Twilio set mails the code and ignores the dev code", async () => {
    const fetchSpy = vi.spyOn(globalThis, "fetch");
    const addr = email();
    const mail = fakeMail();
    const twilio = {
      TWILIO_ACCOUNT_SID: "AC00000000000000000000000000000000",
      TWILIO_AUTH_TOKEN: "test-auth-token",
      TWILIO_FROM: "+18005550100",
      VERIFY_DEV_CODE: DEV_CODE,
    };
    expect((await real(mail.binding, "/api/v1/verifications", { number: addr }, { extra: twilio })).status).toBe(202);
    expect(mail.sent).toHaveLength(1);
    const code = codeIn(mail.sent[0]);
    if (code !== DEV_CODE) {
      expect((await real(mail.binding, "/api/v1/machines", claimBody(addr, DEV_CODE), { extra: twilio })).status).toBe(
        403,
      );
    }
    expect((await real(mail.binding, "/api/v1/machines", claimBody(addr, code), { extra: twilio })).status).toBe(201);
    expect(fetchSpy).not.toHaveBeenCalled();
  });

  it(`allows ${CODES_PER_NUMBER} codes an hour for an address, whatever its case, then 429`, async () => {
    const addr = email();
    for (let i = 0; i < CODES_PER_NUMBER; i++) {
      expect((await requestCode(i % 2 ? addr.toUpperCase() : addr)).status).toBe(202);
    }
    const r = await requestCode(addr);
    expect(r.status).toBe(429);
    expect(await r.json()).toEqual({ error: "too-many-requests" });
  });

  it("sends from an address machine to a number machine and back, masked on the paper", async () => {
    const addr = email();
    const margot = await claim("Margot", addr);
    const nicholas = await claim("Nicholas", number());

    const out = await send(margot, [nicholas.number], HTML);
    expect(out.status).toBe(201);
    const t = (await (await poll(nicholas)).json()) as { from: { number: string }; to: { number: string } };
    expect(t.from.number).toBe(maskEmail(addr));
    expect(t.from.number.startsWith("m***@")).toBe(true);

    // To the address, written in another case.
    const back = await send(nicholas, [addr.toUpperCase()], HTML);
    expect(back.status).toBe(201);
    const u = (await (await poll(margot)).json()) as { from: { number: string }; to: { number: string } };
    expect(u.to.number).toBe(maskEmail(addr));
    expect(u.from.number).toBe(`${nicholas.number.slice(0, 4)}****${nicholas.number.slice(-4)}`);

    // An address nobody has claimed is held for it.
    const held = await send(nicholas, ["nobody@example.com"], HTML);
    expect(held.status).toBe(201);
    expect(held.body.recipients).toEqual([{ to: "nobody@example.com", status: 202 }]);
    expect((await send(nicholas, ["nobody@example"], HTML)).status).toBe(400);
  });

  it("logs no address and no code", async () => {
    const lines: string[] = [];
    const capture = (...a: unknown[]) => {
      lines.push(a.map(String).join(" "));
    };
    for (const m of ["log", "info", "warn", "error", "debug"] as const) {
      vi.spyOn(console, m).mockImplementation(capture);
    }
    const addr = email();
    const mail = fakeMail();
    await real(mail.binding, "/api/v1/verifications", { number: addr });
    const code = codeIn(mail.sent[0]);
    await real(mail.binding, "/api/v1/machines", claimBody(addr, code === "111111" ? "222222" : "111111"));
    const created = await real(mail.binding, "/api/v1/machines", claimBody(addr, code));
    const machine = (await created.json()) as { id: string; token: string; number: string };
    const other = await claim("Nicholas");
    await send({ ...machine }, [other.number], HTML);
    await send(other, [addr], HTML);
    await real(fakeMail(true).binding, "/api/v1/verifications", { number: email() });
    expect(lines.length).toBeGreaterThan(3);
    const all = lines.join("\n");
    expect(all).not.toContain(addr);
    expect(all).not.toContain("@");
    expect(all).not.toMatch(new RegExp(`(^|[^0-9a-f-])${code}([^0-9a-f-]|$)`));
    expect(all).not.toContain(machine.token);
  });
});
