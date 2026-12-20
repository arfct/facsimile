// Epson Server Direct Print (docs/plans/2026-12-20-epson-server-direct-print.md):
// the pure parts. The printer posts a form, `ConnectionType=GetRequest` or
// `SetResponse`; the Worker answers a print request in ePOS-Print XML inside
// `<PrintRequestInfo Version="3.00">`, and reads the `<PrintResponseInfo>` the
// printer sends back. Sources: Epson's Server Direct Print User's Manual and
// ePOS-Print XML User's Manual.

// The machine's dedicated credential, typed into Web Config's ID field: `ep_`
// and 24 base64url characters (18 random bytes), 27 in all. Web Config's
// limit for the field is not documented; Epson's other ID fields stop at 30.
export const EPSON_ID = /^ep_[A-Za-z0-9_-]{24}$/;

export function newEpsonId(): string {
  return `ep_${base64url(crypto.getRandomValues(new Uint8Array(18)))}`;
}

function base64url(b: Uint8Array): string {
  return base64(b).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function base64(b: Uint8Array): string {
  let s = "";
  for (let i = 0; i < b.length; i += 0x8000) s += String.fromCharCode(...b.subarray(i, i + 0x8000));
  return btoa(s);
}

export function unbase64(s: string): Uint8Array {
  return Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
}

// ---------------------------------------------------------------- job IDs

// Epson's print job ID: 1 to 30 characters of A-Z, a-z, 0-9, `_`, `-` and
// `.`. A transmission ID is a 36-character UUID, so it goes as its 16 bytes
// in base64url, 22 characters, and comes back the same way.
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const JOB_ID = /^[A-Za-z0-9_-]{22}$/;

export function jobId(tid: string): string {
  if (!UUID.test(tid)) throw new Error("not a UUID");
  const hex = tid.replace(/-/g, "");
  const b = new Uint8Array(16);
  for (let i = 0; i < 16; i++) b[i] = Number.parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  return base64url(b);
}

export function transmissionId(job: string): string | null {
  if (!JOB_ID.test(job)) return null;
  let b: Uint8Array;
  try {
    b = unbase64(`${job.replace(/-/g, "+").replace(/_/g, "/")}==`);
  } catch {
    return null;
  }
  if (b.length !== 16) return null;
  const hex = [...b].map((x) => x.toString(16).padStart(2, "0")).join("");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}

// ---------------------------------------------------------------- raster

// A 1-bit raster as `<image mode="mono">` wants it: rows padded to whole
// bytes, the most significant bit the leftmost dot, 1 = black.
export interface Bitmap {
  width: number;
  height: number;
  rows: Uint8Array;
}

export const rowBytes = (width: number) => Math.ceil(width / 8);

// Packs one value per dot, row by row, nonzero = black.
export function packRows(width: number, height: number, ink: ArrayLike<number>): Bitmap {
  const rb = rowBytes(width);
  const rows = new Uint8Array(rb * height);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      if (ink[y * width + x]) rows[y * rb + (x >> 3)] = (rows[y * rb + (x >> 3)] as number) | (0x80 >> (x & 7));
    }
  }
  return { width, height, rows };
}

// Bands of at most `maxRows` rows, top to bottom.
export const BAND_ROWS = 1024;

export function bands(bitmap: Bitmap, maxRows = BAND_ROWS): Bitmap[] {
  const rb = rowBytes(bitmap.width);
  const out: Bitmap[] = [];
  for (let y = 0; y < bitmap.height; y += maxRows) {
    const h = Math.min(maxRows, bitmap.height - y);
    out.push({ width: bitmap.width, height: h, rows: bitmap.rows.subarray(y * rb, (y + h) * rb) });
  }
  return out;
}

// ---------------------------------------------------------------- the print request

export function escapeXml(s: string): string {
  return s.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);
}

export const EPOS_NS = "http://www.epson-pos.com/schemas/2011/03/epos-print";
// How long the printer may take over the job, in ms.
export const JOB_TIMEOUT_MS = 60000;
// Lines fed before the cut, as the apps' ESC/POS job for this printer does
// (RasterJobs.receiptFooter: ESC d 3, then feed to the cutter and cut).
export const FEED_LINES = 3;

// One `<ePOSPrint>` holding the fax as image bands, a feed and a cut.
export function printRequest(job: string, bitmap: Bitmap): string {
  const images = bands(bitmap)
    .map((b) => `<image width="${b.width}" height="${b.height}" color="color_1" mode="mono">${base64(b.rows)}</image>`)
    .join("");
  return (
    `<?xml version="1.0" encoding="utf-8"?>\n` +
    `<PrintRequestInfo Version="3.00"><ePOSPrint><Parameter><devid>local_printer</devid>` +
    `<timeout>${JOB_TIMEOUT_MS}</timeout><printjobid>${escapeXml(job)}</printjobid></Parameter>` +
    `<PrintData><epos-print xmlns="${EPOS_NS}">${images}<feed line="${FEED_LINES}"/><cut type="feed"/>` +
    `</epos-print></PrintData></ePOSPrint></PrintRequestInfo>`
  );
}

// ---------------------------------------------------------------- the form

export interface EpsonForm {
  connectionType: string;
  id: string;
  name: string;
  responseFile: string;
}

const FIELDS = ["ConnectionType", "ID", "Name", "ResponseFile"] as const;

// One layer of form encoding off: `+` is a space, then percent escapes.
function unform(s: string): string {
  try {
    return decodeURIComponent(s.replace(/\+/g, " "));
  } catch {
    return s;
  }
}

// Reads the printer's form. With URL Encode on, every value is
// percent-encoded, and the ResponseFile may be encoded twice; with it off,
// the ResponseFile's XML arrives raw and may hold `&`, `=` and `+` of its
// own. So the ResponseFile is cut out first, from its name to the end of the
// body (it is the last field) or, when encoded, to the next `&`.
export function parseForm(body: string): EpsonForm {
  let rest = body.replace(/^\uFEFF/, "");
  let responseFile = "";
  const at = /(?:^|&)ResponseFile=/.exec(rest);
  if (at) {
    const start = at.index + at[0].length;
    let value = rest.slice(start);
    let after = "";
    if (value.trimStart().startsWith("<")) {
      // Raw XML: up to a field after it, if one follows the closing tag.
      const tail = /(?<=>)\s*((?:&(?:ConnectionType|ID|Name)=[^&<>]*)+)\s*$/.exec(value);
      if (tail?.[1]) {
        after = tail[1];
        value = value.slice(0, tail.index);
      }
    } else {
      const amp = value.indexOf("&");
      if (amp >= 0) {
        after = value.slice(amp);
        value = value.slice(0, amp);
      }
      value = unform(value);
    }
    responseFile = decodeXmlLayers(value);
    rest = rest.slice(0, at.index) + after;
  }
  const out: Record<string, string> = {};
  for (const part of rest.split("&")) {
    const eq = part.indexOf("=");
    if (eq < 0) continue;
    const k = unform(part.slice(0, eq));
    if ((FIELDS as readonly string[]).includes(k) && !(k in out)) out[k] = unform(part.slice(eq + 1)).trim();
  }
  return {
    connectionType: out.ConnectionType ?? "",
    id: out.ID ?? "",
    name: out.Name ?? "",
    responseFile,
  };
}

// The ResponseFile once more, while it still looks percent-encoded (URL
// Encode on, encoded again by the form): at most twice more.
function decodeXmlLayers(v: string): string {
  let s = v.trim();
  for (let i = 0; i < 2 && !s.startsWith("<") && /%3C/i.test(s); i++) s = unform(s).trim();
  return s;
}

// ---------------------------------------------------------------- the response file

export interface JobResult {
  job: string;
  success: boolean;
  code: string;
}

export interface PrintResponse {
  // `<ServerDirectPrint><Response Success="false">`: the printer rejected
  // the whole print request, with this `ErrorSummary`.
  rejected: string | null;
  jobs: JobResult[];
}

function attr(tag: string, name: string): string | null {
  const m = new RegExp(`\\s${name}\\s*=\\s*(?:"([^"]*)"|'([^']*)')`, "i").exec(tag);
  return m ? unescapeXml(m[1] ?? m[2] ?? "") : null;
}

function unescapeXml(s: string): string {
  return s.replace(/&(#x[0-9a-f]+|#[0-9]+|amp|lt|gt|quot|apos);/gi, (_, e: string) => {
    const k = e.toLowerCase();
    if (k === "amp") return "&";
    if (k === "lt") return "<";
    if (k === "gt") return ">";
    if (k === "quot") return '"';
    if (k === "apos") return "'";
    const n = k.startsWith("#x") ? Number.parseInt(k.slice(2), 16) : Number.parseInt(k.slice(1), 10);
    return Number.isFinite(n) && n > 0 && n <= 0x10ffff ? String.fromCodePoint(n) : "";
  });
}

function text(xml: string, tag: string): string | null {
  const m = new RegExp(`<${tag}(?:\\s[^>]*)?>([\\s\\S]*?)</${tag}\\s*>`, "i").exec(xml);
  return m ? unescapeXml((m[1] ?? "").trim()) : null;
}

// Reads `<PrintResponseInfo>` leniently, with expressions rather than an XML
// parser (Workers have none): Epson's own examples are not well formed.
export function parseResponseFile(xml: string): PrintResponse {
  let rejected: string | null = null;
  const sdp = /<ServerDirectPrint\b[\s\S]*?(?:<\/ServerDirectPrint\s*>|$)/i.exec(xml)?.[0] ?? "";
  const resp = /<Response\b[^>]*>/.exec(sdp)?.[0];
  if (resp && (attr(resp, "Success") ?? "").toLowerCase() === "false") {
    rejected = text(sdp, "ErrorSummary") ?? "rejected";
  }
  const jobs: JobResult[] = [];
  const blocks = xml.split(/<ePOSPrint\b[^>]*>/i).slice(1);
  for (const block of blocks) {
    const job = text(block, "printjobid");
    const r = /<response\b[^>]*>/.exec(block)?.[0];
    if (!job || !r) continue;
    jobs.push({
      job,
      success: (attr(r, "success") ?? "").toLowerCase() === "true",
      code: attr(r, "code") ?? "",
    });
  }
  return { rejected, jobs };
}

// A request the printer rejected as too big is not sent again: it would be
// rejected every time (decision 6).
export const isTooBig = (summary: string) => /data size is exceeded/i.test(summary);

// A reason as the transmission records it: letters, digits, space, `_`,
// `-`, `:` and `.`, 64 at most.
export const cleanReason = (s: string) => s.replace(/[^A-Za-z0-9 _:.-]/g, "").slice(0, 64);
