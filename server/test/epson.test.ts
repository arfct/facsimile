import { env } from "cloudflare:test";
import { afterEach, describe, expect, it } from "vitest";
import {
  bands,
  base64,
  EPSON_ID,
  escapeXml,
  isTooBig,
  jobId,
  newEpsonId,
  packRows,
  parseForm,
  parseResponseFile,
  printRequest,
  transmissionId,
} from "../src/epson";
import { type EpsonRenderer, epsonRenderer } from "../src/epson-render";
import { call, claim, DEV_CODE, type Machine, number, poll, requestCode, send } from "./helpers";

const HTML = '<article data-form="stamp"><h1>Noodles</h1><p>Thursday at 12:30?</p></article>';

// ---------------------------------------------------------------- pure parts

describe("epson.ts", () => {
  it("packs rows MSB first, padded to whole bytes, as Epson's 8 by 3 example", () => {
    // A3 77 18: 10100011 01110111 00011000.
    const bits = "101000110111011100011000".split("").map(Number);
    const b = packRows(8, 3, bits);
    expect([...b.rows]).toEqual([0xa3, 0x77, 0x18]);
    expect(base64(b.rows)).toBe("o3cY");
  });

  it("pads a row that is not a whole number of bytes", () => {
    const b = packRows(10, 2, [1, 0, 0, 0, 0, 0, 0, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]);
    expect([...b.rows]).toEqual([0x81, 0xc0, 0x00, 0x40]);
  });

  it("splits at 1024 rows", () => {
    const rows = new Uint8Array(72 * 2500).map((_, i) => Math.floor(i / 72) & 0xff);
    const parts = bands({ width: 576, height: 2500, rows });
    expect(parts.map((p) => p.height)).toEqual([1024, 1024, 452]);
    expect(parts.map((p) => p.rows.length)).toEqual([72 * 1024, 72 * 1024, 72 * 452]);
    expect(parts[1]?.rows[0]).toBe(1024 & 0xff);
    expect(bands({ width: 576, height: 1024, rows: new Uint8Array(72 * 1024) })).toHaveLength(1);
  });

  it("escapes XML", () => {
    expect(escapeXml(`a<b>&"c'`)).toBe("a&#60;b&#62;&#38;&#34;c&#39;");
  });

  it("writes one ePOSPrint with image bands, a feed and a cut", () => {
    const tid = crypto.randomUUID();
    const x = printRequest(jobId(tid), { width: 576, height: 1100, rows: new Uint8Array(72 * 1100) });
    expect(x).toMatch(/^<\?xml version="1.0" encoding="utf-8"\?>\n<PrintRequestInfo Version="3.00"><ePOSPrint>/);
    expect(x).toContain("<devid>local_printer</devid><timeout>60000</timeout>");
    expect(x).toContain(`<printjobid>${jobId(tid)}</printjobid>`);
    expect(x.match(/<image width="576" height="(\d+)" color="color_1" mode="mono">/g)).toEqual([
      '<image width="576" height="1024" color="color_1" mode="mono">',
      '<image width="576" height="76" color="color_1" mode="mono">',
    ]);
    expect(x).toMatch(
      /<\/image><feed line="3"\/><cut type="feed"\/><\/epos-print><\/PrintData><\/ePOSPrint><\/PrintRequestInfo>$/,
    );
  });

  it("maps a transmission ID to a print job ID of Epson's characters and back", () => {
    for (let i = 0; i < 50; i++) {
      const tid = crypto.randomUUID();
      const job = jobId(tid);
      expect(job).toMatch(/^[A-Za-z0-9_.-]{1,30}$/);
      expect(transmissionId(job)).toBe(tid);
    }
    expect(transmissionId("nope")).toBeNull();
    expect(transmissionId("a".repeat(23))).toBeNull();
  });

  it("makes Epson IDs of 27 characters", () => {
    const id = newEpsonId();
    expect(id).toHaveLength(27);
    expect(id).toMatch(EPSON_ID);
    expect(newEpsonId()).not.toBe(id);
  });

  const SUCCESS = `<?xml version="1.0" encoding="UTF-8"?>
<PrintResponseInfo Version="2.00">
  <ePOSPrint>
    <Parameter><devid>local_printer</devid><printjobid>JOB_1</printjobid></Parameter>
    <PrintResponse>
      <response success="true" code="" status="251658262" battery="0"
        xmlns="http://www.epson-pos.com/schemas/2011/03/epos-print"></response>
    </PrintResponse>
  </ePOSPrint>
</PrintResponseInfo>`;
  const FAILURE = SUCCESS.replace('success="true" code=""', 'success="false" code="EPTR_COVER_OPEN"');
  const REJECTED = `<?xml version="1.0" encoding="UTF-8"?>
<ServerDirectPrint>
  <Response Success="false">
    <ErrorSummary>Data size is exceeded</ErrorSummary>
    <ErrorDetail></ErrorDetail>
  </Response>
</ServerDirectPrint>`;

  it("reads a printed job", () => {
    expect(parseResponseFile(SUCCESS)).toEqual({ rejected: null, jobs: [{ job: "JOB_1", success: true, code: "" }] });
  });

  it("reads a failed job and its code", () => {
    expect(parseResponseFile(FAILURE)).toEqual({
      rejected: null,
      jobs: [{ job: "JOB_1", success: false, code: "EPTR_COVER_OPEN" }],
    });
  });

  it("reads a rejected print request", () => {
    const r = parseResponseFile(REJECTED);
    expect(r).toEqual({ rejected: "Data size is exceeded", jobs: [] });
    expect(isTooBig(r.rejected ?? "")).toBe(true);
    expect(isTooBig("Print job is timeout")).toBe(false);
  });

  it("reads the form with URL Encode on, off, and encoded twice", () => {
    const enc = (s: string) => encodeURIComponent(s);
    const raw = `ConnectionType=SetResponse&ID=ep_x&Name=TM-m30III&ResponseFile=${SUCCESS}`;
    const once = `ConnectionType=SetResponse&ID=ep_x&Name=TM-m30III&ResponseFile=${enc(SUCCESS)}`;
    const twice = `ConnectionType=SetResponse&ID=ep_x&Name=TM-m30III&ResponseFile=${enc(enc(SUCCESS))}`;
    const plus = `ConnectionType=SetResponse&ID=ep_x&Name=TM-m30III&ResponseFile=${enc(SUCCESS).replace(/%20/g, "+")}`;
    for (const body of [raw, once, twice, plus]) {
      const f = parseForm(body);
      expect(f).toMatchObject({ connectionType: "SetResponse", id: "ep_x", name: "TM-m30III" });
      expect(parseResponseFile(f.responseFile).jobs).toEqual([{ job: "JOB_1", success: true, code: "" }]);
    }
    // ResponseFile first, then the other fields.
    const first = parseForm(`ResponseFile=${enc(FAILURE)}&ConnectionType=SetResponse&ID=ep_y`);
    expect(first).toMatchObject({ connectionType: "SetResponse", id: "ep_y" });
    expect(parseResponseFile(first.responseFile).jobs[0]?.code).toBe("EPTR_COVER_OPEN");
    const raw2 = parseForm(`ResponseFile=${REJECTED}&ConnectionType=SetResponse&ID=ep_z`);
    expect(raw2.id).toBe("ep_z");
    expect(parseResponseFile(raw2.responseFile).rejected).toBe("Data size is exceeded");
    expect(parseForm("ConnectionType=GetRequest&ID=ep_%2Dx&Name=TM+m30III")).toEqual({
      connectionType: "GetRequest",
      id: "ep_-x",
      name: "TM m30III",
      responseFile: "",
    });
  });
});

// ---------------------------------------------------------------- the Worker

// A stub for Browser Rendering: a band of the given height, every 8th dot
// black, or a failure.
const drawn: unknown[] = [];
let failRender = false;
const stub: EpsonRenderer = {
  async render(_env, transmission, _photos, dots) {
    if (failRender) throw new Error("no browser");
    drawn.push(transmission);
    const height = 40;
    return packRows(
      dots,
      height,
      Array.from({ length: dots * height }, (_, i) => (i % 8 === 0 ? 1 : 0)),
    );
  },
};
epsonRenderer.current = stub;
afterEach(() => {
  epsonRenderer.current = stub;
  failRender = false;
});

interface Printer extends Machine {
  epson_id: string;
  transport: string;
  kind: string;
  width: number;
}

async function claimPrinter(phone: Machine): Promise<Printer> {
  const r = await call("/api/v1/machines", {
    method: "POST",
    token: phone.token,
    body: { name: "TM-M30III", number: phone.number, kind: "bridge", width: 576, transport: "epson-sdp" },
  });
  expect(r.status).toBe(201);
  return (await r.json()) as Printer;
}

function epson(fields: Record<string, string>, raw?: string): Promise<Response> {
  return call("/v1/epson", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new TextEncoder().encode(raw ?? new URLSearchParams(fields).toString()),
  });
}

const get = (p: { epson_id: string }) => epson({ ConnectionType: "GetRequest", ID: p.epson_id, Name: "TM-m30III" });

function responseFile(job: string, success: boolean, code = ""): string {
  return `<?xml version="1.0" encoding="UTF-8"?><PrintResponseInfo Version="2.00"><ePOSPrint><Parameter><devid>local_printer</devid><printjobid>${job}</printjobid></Parameter><PrintResponse><response success="${success}" code="${code}" status="251658262" battery="0" xmlns="http://www.epson-pos.com/schemas/2011/03/epos-print"></response></PrintResponse></ePOSPrint></PrintResponseInfo>`;
}

const set = (p: { epson_id: string }, file: string) =>
  epson({ ConnectionType: "SetResponse", ID: p.epson_id, Name: "TM-m30III", ResponseFile: file });

// The transmission the print request carries.
async function handedOut(r: Response): Promise<string> {
  expect(r.status).toBe(200);
  expect(r.headers.get("content-type")).toBe("text/xml; charset=utf-8");
  const x = await r.text();
  const job = /<printjobid>([^<]+)<\/printjobid>/.exec(x)?.[1] ?? "";
  expect(x).toContain('<image width="576" height="40" color="color_1" mode="mono">');
  expect(x).toContain('<cut type="feed"/>');
  const tid = transmissionId(job);
  expect(tid).not.toBeNull();
  return tid as string;
}

async function expectEmpty(r: Response) {
  expect(r.status).toBe(200);
  expect(await r.text()).toBe("");
}

async function state(tid: string) {
  return env.DB.prepare("SELECT state, result, reason, attempts FROM transmissions WHERE id = ?")
    .bind(tid)
    .first<{ state: string; result: string | null; reason: string | null; attempts: number }>();
}

describe("Epson Server Direct Print", () => {
  it("claims a printer with a phone's token and keeps only the Epson ID's hash", async () => {
    const phone = await claim("Nicholas");
    const p = await claimPrinter(phone);
    expect(p).toMatchObject({ kind: "bridge", width: 576, transport: "epson-sdp", number: phone.number });
    expect(p.epson_id).toHaveLength(27);
    expect(p.epson_id).toMatch(/^ep_[A-Za-z0-9_-]{24}$/);
    const row = await env.DB.prepare("SELECT * FROM machines WHERE id = ?").bind(p.id).first<Record<string, unknown>>();
    expect(row?.transport).toBe("epson-sdp");
    expect(row?.epson_key_hash).toMatch(/^[0-9a-f]{64}$/);
    expect(JSON.stringify(row)).not.toContain(p.epson_id);
    // A plain claim has neither field.
    const plain = (await (
      await call("/api/v1/machines", {
        method: "POST",
        token: phone.token,
        body: { name: "Pi", number: phone.number, kind: "bridge", width: 576 },
      })
    ).json()) as Record<string, unknown>;
    expect(plain.transport).toBeUndefined();
    expect(plain.epson_id).toBeUndefined();
    // The account's machine list shows it, with its transport.
    const list = (await (await call("/api/v1/account/machines", { token: phone.token })).json()) as {
      machines: { id: string; transport?: string }[];
    };
    expect(list.machines.find((m) => m.id === p.id)?.transport).toBe("epson-sdp");
    expect(list.machines.find((m) => m.id === phone.id)?.transport).toBeUndefined();
  });

  it("refuses an unknown transport, and epson-sdp unless a bridge 576 dots wide", async () => {
    const phone = await claim("Nicholas");
    const claimWith = (b: Record<string, unknown>) =>
      call("/api/v1/machines", {
        method: "POST",
        token: phone.token,
        body: { name: "TM-M30III", number: phone.number, kind: "bridge", width: 576, ...b },
      });
    const bad = await claimWith({ transport: "ipp" });
    expect(bad.status).toBe(400);
    expect(await bad.json()).toEqual({ error: "bad-transport" });
    expect((await claimWith({ transport: "epson-sdp", kind: "phone" })).status).toBe(400);
    expect((await claimWith({ transport: "epson-sdp", width: 384 })).status).toBe(400);
    expect((await claimWith({ transport: null })).status).toBe(201);
    // With a code, too.
    const n = number();
    await requestCode(n);
    const r = await call("/api/v1/machines", {
      method: "POST",
      body: { name: "TM-M30III", number: n, kind: "bridge", width: 576, transport: "epson-sdp", code: DEV_CODE },
    });
    expect(r.status).toBe(201);
  });

  it("answers nothing queued with an empty 200, and marks the printer seen", async () => {
    const phone = await claim("Nicholas");
    const p = await claimPrinter(phone);
    await expectEmpty(await get(p));
    const seen = await env.DB.prepare("SELECT seen FROM machines WHERE id = ?").bind(p.id).first<{ seen: number }>();
    expect(seen?.seen).toBeGreaterThan(0);
  });

  it("refuses an unknown ID, a phone's token and a missing ID with 401", async () => {
    const margot = await claim("Margot");
    const phone = await claim("Nicholas");
    const p = await claimPrinter(phone);
    await send(margot, [phone.number], HTML);
    for (const id of ["ep_AAAAAAAAAAAAAAAAAAAAAAAA", phone.token, p.token, ""]) {
      const r = await get({ epson_id: id });
      expect(r.status, id).toBe(401);
      expect(await r.text()).toBe("");
    }
    // Nothing was handed out.
    const queued = await env.DB.prepare("SELECT state FROM transmissions WHERE machine = ?").bind(p.id).first();
    expect(queued).toEqual({ state: "queued" });
  });

  it("hands out one fax, then marks it printed on success", async () => {
    const margot = await claim("Margot");
    const phone = await claim("Nicholas");
    const p = await claimPrinter(phone);
    const sent = await send(margot, [phone.number], HTML);
    const tid = await handedOut(await get(p));
    const row = await env.DB.prepare("SELECT fax_id, machine FROM transmissions WHERE id = ?").bind(tid).first();
    expect(row).toEqual({ fax_id: sent.id, machine: p.id });
    expect(await state(tid)).toMatchObject({ state: "sent", attempts: 1 });
    // Drawn as the Pi draws: the poll's JSON.
    expect(drawn.at(-1)).toMatchObject({ id: tid, html: HTML, photos: 0, from: { name: "MARGOT" } });
    expect(await env.CONTENT.head(`epson/${tid}.bin`)).not.toBeNull();
    // The journal shows it out.
    const j = (await (await call(`/v1/machines/${p.id}/journal`, { token: p.token })).json()) as {
      transmissions: { id: string; result: string | null }[];
    };
    expect(j.transmissions[0]).toMatchObject({ id: tid, result: null });

    await expectEmpty(await set(p, responseFile(jobId(tid), true)));
    expect(await state(tid)).toMatchObject({ state: "done", result: "OK", reason: null });
    // The phone still holds the fax, so the journal still has the result.
    const j2 = (await (await call(`/v1/machines/${p.id}/journal`, { token: p.token })).json()) as {
      transmissions: Record<string, unknown>[];
    };
    expect(j2.transmissions[0]).toEqual(expect.objectContaining({ id: tid, result: "OK" }));
    expect(j2.transmissions[0]?.unconfirmed).toBeUndefined();
    await expectEmpty(await get(p));
    // Printed everywhere: the fax and its drawing are deleted.
    const t = (await (await poll(phone)).json()) as { id: string };
    await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: phone.token });
    expect(await env.CONTENT.head(`epson/${tid}.bin`)).toBeNull();
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).toBeNull();
  });

  it("puts a failed job back in the queue with the printer's code", async () => {
    const margot = await claim("Margot");
    const phone = await claim("Nicholas");
    const p = await claimPrinter(phone);
    await send(margot, [phone.number], HTML);
    const tid = await handedOut(await get(p));
    await expectEmpty(await set(p, responseFile(jobId(tid), false, "EPTR_COVER_OPEN")));
    expect(await state(tid)).toMatchObject({ state: "queued", reason: "epson:EPTR_COVER_OPEN" });
    expect(await handedOut(await get(p))).toBe(tid);
    expect(await state(tid)).toMatchObject({ state: "sent", attempts: 2 });
    // URL Encode on: the same, percent-encoded twice.
    await expectEmpty(
      await epson(
        {},
        `ConnectionType=SetResponse&ID=${p.epson_id}&ResponseFile=${encodeURIComponent(encodeURIComponent(responseFile(jobId(tid), true)))}`,
      ),
    );
    expect(await state(tid)).toMatchObject({ state: "done", result: "OK" });
  });

  it("settles a job still out as sent, not confirmed, and hands out the next", async () => {
    const margot = await claim("Margot");
    const phone = await claim("Nicholas");
    const p = await claimPrinter(phone);
    await send(margot, [phone.number], HTML);
    await send(margot, [phone.number], HTML);
    const first = await handedOut(await get(p));
    const second = await handedOut(await get(p));
    expect(second).not.toBe(first);
    expect(await state(first)).toMatchObject({ state: "done", result: "OK", reason: "sent-unconfirmed" });
    const j = (await (await call(`/v1/machines/${p.id}/journal`, { token: p.token })).json()) as {
      transmissions: Record<string, unknown>[];
    };
    expect(j.transmissions.find((t) => t.id === first)).toMatchObject({ result: "OK", unconfirmed: true });
    // A late result for the settled one is ignored.
    await expectEmpty(await set(p, responseFile(jobId(first), false, "EPTR_COVER_OPEN")));
    expect(await state(first)).toMatchObject({ state: "done", reason: "sent-unconfirmed" });
    // So is one for a job that is not this printer's.
    await expectEmpty(await set(p, responseFile(jobId(crypto.randomUUID()), true)));
    expect(await state(second)).toMatchObject({ state: "sent" });
  });

  it("fails a request too big for the printer without offering it again", async () => {
    const margot = await claim("Margot");
    const phone = await claim("Nicholas");
    const p = await claimPrinter(phone);
    await send(margot, [phone.number], HTML);
    const tid = await handedOut(await get(p));
    const rejected = `<?xml version="1.0" encoding="UTF-8"?><ServerDirectPrint><Response Success="false"><ErrorSummary>Data size is exceeded</ErrorSummary><ErrorDetail></ErrorDetail></Response></ServerDirectPrint>`;
    await expectEmpty(await set(p, rejected));
    expect(await state(tid)).toMatchObject({ state: "done", result: "FAIL", reason: "epson:Data size is exceeded" });
    await expectEmpty(await get(p));
    // Another rejection puts the job back.
    await send(margot, [phone.number], HTML);
    const next = await handedOut(await get(p));
    await expectEmpty(await set(p, rejected.replace("Data size is exceeded", "Print job is timeout")));
    expect(await state(next)).toMatchObject({ state: "queued", reason: "epson:Print job is timeout" });
  });

  it("hands out nothing when drawing fails, and ends the job after three failures", async () => {
    const margot = await claim("Margot");
    const phone = await claim("Nicholas");
    const p = await claimPrinter(phone);
    failRender = true;
    await send(margot, [phone.number], HTML);
    const mine = await env.DB.prepare("SELECT id FROM transmissions WHERE machine = ?")
      .bind(p.id)
      .first<{ id: string }>();
    const id = mine?.id as string;
    // The draw at send time failed once (in waitUntil); each request fails again.
    await expectEmpty(await get(p));
    const after = await state(id);
    expect(after?.state).toBe("queued");
    while ((await state(id))?.state === "queued") await expectEmpty(await get(p));
    expect(await state(id)).toMatchObject({ state: "done", result: "FAIL", reason: "render" });
    const n = await env.DB.prepare("SELECT render_failures FROM transmissions WHERE id = ?").bind(id).first();
    // Three, or one more if the draw at send time ran alongside.
    expect((n as { render_failures: number }).render_failures).toBeGreaterThanOrEqual(3);
    // Drawing works again: the next fax goes out.
    failRender = false;
    await send(margot, [phone.number], HTML);
    await handedOut(await get(p));
  });

  it("does not change how a phone or a Pi polls", async () => {
    const margot = await claim("Margot");
    const phone = await claim("Nicholas");
    await claimPrinter(phone);
    await send(margot, [phone.number], HTML);
    const r = await poll(phone);
    expect(r.status).toBe(200);
    const t = (await r.json()) as Record<string, unknown>;
    expect(Object.keys(t).sort()).toEqual(["date", "from", "html", "id", "photos", "ref", "to"]);
    // A poll with one out still puts it back, unconfirmed.
    expect((await poll(phone)).status).toBe(200);
    expect(await state(t.id as string)).toMatchObject({ state: "sent", attempts: 2 });
  });
});
