// The Facsimile Worker. `/api/v1` is for sending and accounts, `/v1` for
// receiving machines. Static files (the renderer, forms, fonts) are served
// from public/ by the assets binding before the Worker runs.
import { waitUntil } from "cloudflare:workers";
import { VerifierBadDestination, VerifierBadNumber, VerifierLimited, VerifierUnavailable } from "./delivery";
import { canText } from "./destinations";
import { checkEmail, cleanEmail, isEmail, MailUnavailable, maskEmail, startEmail } from "./email";
import {
  base64,
  cleanReason,
  EPSON_ID,
  type Bitmap as EpsonBitmap,
  isTooBig,
  jobId,
  newEpsonId,
  parseForm,
  parseResponseFile,
  printRequest,
  rowBytes,
  transmissionId,
} from "./epson";
import { epsonRenderer } from "./epson-render";
import { ensureHandle, readHandle, resolveHandle } from "./handle";
import { clientNetwork, DAY_MS, HOUR_MS, type Limit, reserve } from "./limits";
import {
  APPLE_APP_SITE_ASSOCIATION,
  ASSET_LINKS,
  linkName,
  messageFaxPage,
  personPage,
  pluginPage,
  readerPairPage,
  wellKnown,
} from "./links";
import { MAX_WAIT_SECONDS } from "./machine";
import { hmac } from "./phone-codes";
import { pushFax } from "./push";
import { allowReviewClaim, deliverSamples, isReview } from "./review";
import { articleBytes, MAX_BYTES, sanitize } from "./sanitize";
import {
  deleteFaxIfDone,
  type Env,
  ensureNumber,
  epsonKey,
  HOLD_MS,
  htmlKey,
  LINK_RECIPIENT,
  log,
  photoKey,
  recordReceipt,
} from "./store";
import {
  CODES_PER_ADDRESS,
  CODES_PER_NUMBER,
  CODES_PER_NUMBER_DAY,
  CODES_PER_RANGE,
  CODES_PER_SESSION,
  devCode,
  missingSettings,
  phoneEnabled,
  smsDelivery,
  textsPerDay,
  type Verifier,
  verifierFor,
} from "./verify";

export { Machine } from "./machine";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const NUMBER = /^\+[1-9][0-9]{6,14}$/;
const MAX_RECIPIENTS = 32;
const MAX_PHOTOS = 8;
const MAX_PHOTO_BYTES = 2 * 1024 * 1024;
const MAX_BODY_BYTES = 64 * 1024;
// A fax's whole request, before its HTML is filtered: four times what its
// articles (allow.json, `maxArticles`) may hold after it, for JSON's escapes
// and whatever the filter removes.
const MAX_FAX_BODY_BYTES = 256 * 1024;
const CODE = /^[0-9]{4,10}$/;
const PHOTO_TYPES = new Set(["image/jpeg", "image/png", "image/webp", "image/gif", "image/heic"]);

interface MachineRow {
  id: string;
  number: string;
  name: string;
  kind: string;
  width: number;
  verified: number | null;
  // The account of the address it was claimed on (migration 0009).
  account: string;
}

class HttpError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
  ) {
    super(code);
  }
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json; charset=utf-8" } });
const empty = (status: number) => new Response(null, { status });

function hex(buf: ArrayBuffer): string {
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

async function sha256(s: string): Promise<string> {
  return hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s)));
}
const hashToken = sha256;

function newToken(prefix = "fx"): string {
  const b = crypto.getRandomValues(new Uint8Array(32));
  return `${prefix}_${btoa(String.fromCharCode(...b))
    .replace(/\+/g, "-")
    .replace(/\//g, "_")
    .replace(/=+$/, "")}`;
}

// What one machine shows of another's number ("+1510", stars, the last four)
// or address ("m***@example.com").
export function mask(number: string): string {
  if (isEmail(number)) return maskEmail(number);
  // The house machine's address (src/review.ts) is no one's: shown as it is.
  if (!number.startsWith("+")) return number;
  if (number.length <= 8) return number;
  return number.slice(0, 4) + "*".repeat(number.length - 8) + number.slice(-4);
}

async function bearer(req: Request, env: Env): Promise<MachineRow | null> {
  const h = req.headers.get("authorization") ?? "";
  const m = /^Bearer (\S+)$/.exec(h);
  if (!m?.[1]) return null;
  return env.DB.prepare(
    `SELECT m.id, m.number, m.name, m.kind, m.width, m.verified, n.account
     FROM machines m JOIN numbers n ON n.number = m.number WHERE m.token_hash = ?`,
  )
    .bind(await hashToken(m[1]))
    .first<MachineRow>();
}

async function requireMachine(req: Request, env: Env): Promise<MachineRow> {
  const s = await bearer(req, env);
  if (!s) throw new HttpError(401, "unauthorized");
  return s;
}

// Sending needs a machine on a verified number. Receiving does not.
async function requireSender(req: Request, env: Env): Promise<MachineRow> {
  const s = await requireMachine(req, env);
  if (s.verified === null) throw new HttpError(403, "unverified");
  return s;
}

async function body(req: Request, max = MAX_BODY_BYTES): Promise<Record<string, unknown>> {
  const len = Number(req.headers.get("content-length") ?? 0);
  if (len > max) throw new HttpError(413, "too-large");
  const text = await req.text();
  if (text.length > max) throw new HttpError(413, "too-large");
  try {
    const v = JSON.parse(text);
    if (v && typeof v === "object" && !Array.isArray(v)) return v as Record<string, unknown>;
  } catch {}
  throw new HttpError(400, "bad-json");
}

function cleanName(v: unknown): string {
  if (typeof v !== "string") throw new HttpError(400, "bad-name");
  // biome-ignore lint/suspicious/noControlCharactersInRegex: control characters are what this removes
  const s = v.replace(/[\u0000-\u001f\u007f]/g, "").trim();
  if (s.length < 1 || s.length > 32) throw new HttpError(400, "bad-name");
  return s;
}

const stub = (env: Env, machineId: string) => env.MACHINE.get(env.MACHINE.idFromName(machineId));

// ---------------------------------------------------------------- accounts

// A machine's address: a number in E.164, or (hidden) an email address,
// lower-cased. Both are called "number" on the wire.
function address(v: unknown): string | null {
  if (typeof v !== "string") return null;
  if (isEmail(v)) return cleanEmail(v);
  return NUMBER.test(v) ? v : null;
}

function cleanNumber(v: unknown): string {
  const a = address(v);
  if (a === null) throw new HttpError(400, "bad-number");
  return a;
}

// The limits one request for a code counts against. Keys are hashes, made with
// CODE_KEY when there is one: a number could be guessed from a plain hash.
async function codeLimits(req: Request, env: Env, number: string, session: string | null): Promise<Limit[]> {
  const hash = (v: string) => (env.CODE_KEY ? hmac(env.CODE_KEY, `limit:${v}`) : sha256(v));
  const numberHash = await hash(number);
  const client = clientNetwork(req.headers.get("cf-connecting-ip") ?? "unknown");
  const limits: Limit[] = [
    { by: "number", key: `number:${numberHash}`, max: CODES_PER_NUMBER, windowMs: HOUR_MS },
    { by: "address", key: `address:${await hash(client)}`, max: CODES_PER_ADDRESS, windowMs: HOUR_MS },
  ];
  if (session) {
    limits.push({ by: "session", key: `session:${await hash(session)}`, max: CODES_PER_SESSION, windowMs: HOUR_MS });
  }
  if (!isEmail(number)) {
    limits.push(
      { by: "number-day", key: `day:${numberHash}`, max: CODES_PER_NUMBER_DAY, windowMs: DAY_MS },
      { by: "range", key: `range:${await hash(number.slice(0, -4))}`, max: CODES_PER_RANGE, windowMs: HOUR_MS },
      { by: "total", key: "day:total", max: textsPerDay(env), windowMs: DAY_MS },
    );
  }
  return limits;
}

function phoneVerifier(env: Env): Verifier {
  const verifier = verifierFor(env);
  if (verifier) return verifier;
  log("verifier-unset", { missing: missingSettings(env).join(",") });
  throw new HttpError(503, "verification-unavailable");
}

// POST /api/v1/verifications {number, session?}: text a code to the number.
async function requestCode(req: Request, env: Env): Promise<Response> {
  const b = await body(req);
  const number = cleanNumber(b.number);
  const session = b.session ?? null;
  if (session !== null && (typeof session !== "string" || !UUID.test(session))) {
    throw new HttpError(400, "bad-session");
  }
  // The review account signs in without a code: nothing is sent or counted.
  if (isReview(env, number)) {
    log("code-skipped", { by: "review" });
    return json({ codeRequired: false }, 200);
  }
  const email = isEmail(number);
  if (!email && !phoneEnabled(env)) throw new HttpError(403, "phone-disabled");
  const dev = devCode(env);
  // A number needs a provider (or the dev code); an address needs the EMAIL binding.
  const verifier = email ? null : phoneVerifier(env);
  if (email && !dev && !env.EMAIL) throw new HttpError(503, "verification-unavailable");
  const delivery = dev || email ? null : smsDelivery(env);
  if (delivery && !canText(number, delivery)) {
    log("code-refused", { by: "destination", delivery });
    throw new HttpError(400, "unsupported-destination");
  }
  // A repeat, such as a retry after a lost answer: the code is on its way.
  if (await verifier?.isRecent(number)) {
    log("code-repeat", {});
    return empty(202);
  }

  // Counted before the text is sent: a text costs money even if it fails.
  const limited = await reserve(env.DB, await codeLimits(req, env, number, session));
  if (limited) {
    log("code-limited", { by: limited });
    // The day's total is not this person's doing.
    if (limited === "total") throw new HttpError(503, "verification-unavailable");
    throw new HttpError(429, "too-many-requests");
  }

  let result = "sent";
  try {
    if (verifier) result = await verifier.start(number);
    else if (!dev) await startEmail(env.DB, env.EMAIL, env.SEND_FROM_EMAIL, number);
  } catch (e) {
    if (e instanceof MailUnavailable) {
      log("mail-failed", {});
      throw new HttpError(503, "verification-unavailable");
    }
    if (e instanceof VerifierBadNumber) throw new HttpError(400, "bad-number");
    if (e instanceof VerifierBadDestination) {
      log("code-refused", { by: "provider", delivery });
      throw new HttpError(400, "unsupported-destination");
    }
    if (e instanceof VerifierLimited) {
      log("code-limited", { by: "provider", delivery });
      throw new HttpError(429, "too-many-requests");
    }
    if (e instanceof VerifierUnavailable) {
      log("verifier-failed", { delivery, status: e.status, error: e.providerCode });
      throw new HttpError(503, "verification-unavailable");
    }
    throw e;
  }
  // "uncertain" answers 202 too: the text may have gone, and an error would
  // make the person ask for a second one.
  log(`code-${result}`, { by: email ? "mail" : "text", dev: dev ? 1 : 0, ...(delivery && { delivery }) });
  return empty(202);
}

// POST /api/v1/machines. Proven by a code texted to the number, or, for a
// machine that cannot read a text, by the token of a machine already on it.
async function claim(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const b = await body(req);
  const name = cleanName(b.name);
  const number = cleanNumber(b.number);
  const kind = b.kind;
  if (kind !== "phone" && kind !== "bridge") throw new HttpError(400, "bad-kind");
  const width = b.width;
  if (typeof width !== "number" || !Number.isInteger(width) || width < 96 || width > 4096) {
    throw new HttpError(400, "bad-width");
  }
  // An Epson printer that fetches its own faxes (POST /v1/epson): a bridge
  // 576 dots wide, the TM-m30III's head.
  const transport = b.transport ?? null;
  if (transport !== null && transport !== EPSON_SDP) throw new HttpError(400, "bad-transport");
  if (transport === EPSON_SDP && kind !== "bridge") throw new HttpError(400, "bad-kind");
  if (transport === EPSON_SDP && width !== EPSON_DOTS) throw new HttpError(400, "bad-width");
  const now = Date.now();

  let verified: number | null;
  let by: "code" | "token" | "review";
  const review = isReview(env, number);
  // With ENABLE_PHONE off, no number is claimed by any path: code or token.
  if (!review && !isEmail(number) && !phoneEnabled(env)) throw new HttpError(403, "phone-disabled");
  if (review) {
    // No code needed, and any code an older build sends is accepted.
    if (!(await allowReviewClaim(env, req.headers.get("cf-connecting-ip") ?? "unknown", now))) {
      log("review-limited", {});
      throw new HttpError(429, "too-many-requests");
    }
    verified = now;
    by = "review";
  } else if (b.code !== undefined && b.code !== null) {
    await checkCode(env, number, b.code);
    verified = now;
    by = "code";
  } else {
    const holder = await bearer(req, env);
    if (!holder) throw new HttpError(401, "verification-required");
    // Any address of the holder's account: the account is one person's.
    const target = await accountOf(env, number);
    if (target === null || target !== holder.account) throw new HttpError(403, "forbidden");
    // A machine added this way is as verified as the one that added it.
    verified = holder.verified;
    by = "token";
  }

  await ensureNumber(env, number, now);
  const id = crypto.randomUUID();
  const token = newToken();
  // The printer's own credential, for Web Config's ID field; only its hash
  // is kept, and it is shown this once.
  const epsonId = transport === EPSON_SDP ? newEpsonId() : null;
  await env.DB.prepare(
    `INSERT INTO machines (id, number, name, kind, width, token_hash, created, verified, transport, epson_key_hash)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  )
    .bind(
      id,
      number,
      name,
      kind,
      width,
      await hashToken(token),
      now,
      verified,
      transport,
      epsonId === null ? null : await hashToken(epsonId),
    )
    .run();
  const handle = await ensureHandle(env, number);
  const account = (await accountOf(env, number)) as string;
  log("machine-created", { machine: id, account, by, verified: verified === null ? 0 : 1, transport });
  // The review account starts every machine on the same sample faxes, and
  // nothing held from another reviewer's device.
  if (review) await deliverSamples(env, { id, number }, now);
  else await deliverHeld(env, ctx, account, [id], now);
  return json(
    {
      id,
      token,
      number,
      name,
      kind,
      width,
      handle,
      ...(await accountJson(env, account)),
      ...(epsonId !== null ? { transport, epson_id: epsonId } : {}),
    },
    201,
  );
}

// Checks a code sent to the address by POST /api/v1/verifications: against
// phone_codes for a number, email_codes for an address, or the dev code. Throws
// the HttpError a claim or a link answers when it is not the code.
async function checkCode(env: Env, number: string, code: unknown): Promise<void> {
  if (typeof code !== "string" || !CODE.test(code)) throw new HttpError(400, "bad-code");
  const email = isEmail(number);
  const dev = devCode(env);
  const verifier = email ? null : phoneVerifier(env);
  if (email && !dev && !env.EMAIL) throw new HttpError(503, "verification-unavailable");
  let ok: boolean;
  if (verifier) ok = await verifier.check(number, code);
  else ok = dev ? code === dev : await checkEmail(env.DB, number, code);
  if (!ok) {
    log("code-rejected", {});
    throw new HttpError(403, "code-rejected");
  }
  if (verifier) waitUntil(verifier.settle(number));
}

// The account an address is in, or null for an address nobody has claimed.
async function accountOf(env: Env, number: string): Promise<string | null> {
  const row = await env.DB.prepare("SELECT account FROM numbers WHERE number = ?")
    .bind(number)
    .first<{ account: string | null }>();
  return row?.account ?? null;
}

// What the account routes and a claim answer: the default and every address,
// in the order they joined, each with its handle. In full: only the
// account's own machines are given it.
async function accountJson(
  env: Env,
  account: string,
): Promise<{ sendFrom: string; numbers: { number: string; handle: string; default: boolean }[] }> {
  const rows = await env.DB.prepare(
    `SELECT a.send_from, n.number, h.handle FROM numbers n JOIN accounts a ON a.id = n.account
     LEFT JOIN handles h ON h.number = n.number WHERE n.account = ? ORDER BY n.joined, n.number`,
  )
    .bind(account)
    .all<{ send_from: string; number: string; handle: string | null }>();
  const sendFrom = rows.results[0]?.send_from ?? "";
  const numbers = [];
  for (const r of rows.results) {
    numbers.push({
      number: r.number,
      handle: r.handle ?? (await ensureHandle(env, r.number)),
      default: r.number === sendFrom,
    });
  }
  return { sendFrom, numbers };
}

// The account's machines, on every address of it, oldest first.
async function accountMachines(env: Env, account: string): Promise<string[]> {
  const rows = await env.DB.prepare(
    "SELECT m.id FROM machines m JOIN numbers n ON n.number = m.number WHERE n.account = ? ORDER BY m.created",
  )
    .bind(account)
    .all<{ id: string }>();
  return rows.results.map((r) => r.id);
}

// A machine that has not polled for this long is left out of the account's
// machines as MYSELF lists them: no machine row is ever deleted, so one
// replaced by a new install would stay listed otherwise.
const LISTED_MS = 30 * 24 * 3600 * 1000;
// `seen` is written at most this often per machine, not on every poll.
const SEEN_MS = 3600 * 1000;

// GET /api/v1/account/machines: the account's other machines, as MYSELF
// offers them (docs/plans/2026-12-19-print-to-myself.md): those that polled,
// or were claimed, in the last 30 days, the most recently seen first. The
// calling machine is left out; the phone lists its own printers itself.
async function getAccountMachines(req: Request, env: Env): Promise<Response> {
  const me = await requireMachine(req, env);
  const since = Date.now() - LISTED_MS;
  const rows = await env.DB.prepare(
    `SELECT m.id, m.name, m.kind, m.number, m.seen, m.transport FROM machines m JOIN numbers n ON n.number = m.number
     WHERE n.account = ? AND m.id != ? AND (m.seen >= ? OR m.created >= ?)
     ORDER BY COALESCE(m.seen, m.created) DESC`,
  )
    .bind(me.account, me.id, since, since)
    .all<{ id: string; name: string; kind: string; number: string; seen: number | null; transport: string | null }>();
  return json({
    machines: rows.results.map((r) => ({
      id: r.id,
      name: r.name,
      kind: r.kind,
      number: r.number,
      ...(r.seen !== null ? { seen: new Date(r.seen).toISOString() } : {}),
      ...(r.transport !== null ? { transport: r.transport } : {}),
    })),
  });
}

// PATCH /api/v1/machines/me: the calling machine's name, as faxes it sends
// from now on are headed. Faxes already sent read the name when polled, so a
// fax still held is headed with the new name too.
async function rename(req: Request, env: Env): Promise<Response> {
  const me = await requireMachine(req, env);
  const name = cleanName((await body(req)).name);
  await env.DB.prepare("UPDATE machines SET name = ? WHERE id = ?").bind(name, me.id).run();
  log("machine-renamed", { machine: me.id });
  return json({ id: me.id, name });
}

// GET /api/v1/account: the calling machine's account.
async function getAccount(req: Request, env: Env): Promise<Response> {
  const me = await requireMachine(req, env);
  return json(await accountJson(env, me.account));
}

// POST /api/v1/account/numbers {number, code}: adds the address to the
// calling machine's account, proven by a code sent to it as for a claim. An
// address on another account is taken from it, alone (takeNumber). Then every
// machine of the account gets what is still held for any of its addresses
// that it lacks. Adding an address already on the account answers the account
// again, without the code being checked.
async function linkNumber(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const me = await requireSender(req, env);
  const b = await body(req);
  const number = cleanNumber(b.number);
  // The review account (src/review.ts) is shared by every reviewer: it is
  // never joined to a person's addresses, either way.
  if (isReview(env, me.number) || isReview(env, number)) throw new HttpError(403, "review-only");
  if (!isEmail(number) && !phoneEnabled(env)) throw new HttpError(403, "phone-disabled");
  if (typeof b.code !== "string" || !CODE.test(b.code)) throw new HttpError(400, "bad-code");
  if ((await accountOf(env, number)) === me.account) return json(await accountJson(env, me.account));
  await checkCode(env, number, b.code);

  const now = Date.now();
  await ensureNumber(env, number, now);
  const old = (await accountOf(env, number)) as string;
  if (old !== me.account) await takeNumber(env, number, old, me.account, now);
  await ensureHandle(env, number);
  await deliverHeld(env, ctx, me.account, await accountMachines(env, me.account), now);
  return json(await accountJson(env, me.account));
}

// Where the machines of an account that lost its only address go: on no
// account, so nothing is sent to them. Not a number or an email address, so
// nobody can claim it.
const RETIRED_NUMBER = "RETIRED";

// Moves an address to the account `to`. The account it was on keeps its other
// addresses, and the machines claimed on this one move to its default. An
// account left with no address ends: its machines' tokens stop working (401),
// so no machine goes on printing what is sent to the address's new owner.
async function takeNumber(env: Env, number: string, from: string, to: string, now: number): Promise<void> {
  const left = await env.DB.prepare(
    `SELECT n.number, a.send_from FROM numbers n JOIN accounts a ON a.id = n.account
     WHERE n.account = ? AND n.number != ? ORDER BY n.joined, n.number`,
  )
    .bind(from, number)
    .all<{ number: string; send_from: string }>();
  const oldest = left.results[0];
  const move = env.DB.prepare("UPDATE numbers SET account = ?, joined = ? WHERE number = ?").bind(to, now, number);
  if (oldest) {
    const next = oldest.send_from === number ? oldest.number : oldest.send_from;
    await env.DB.batch([
      env.DB.prepare("UPDATE accounts SET send_from = ? WHERE id = ?").bind(next, from),
      env.DB.prepare("UPDATE machines SET number = ? WHERE number = ?").bind(next, number),
      move,
    ]);
  } else {
    const leaving = "(SELECT id FROM machines WHERE number = ?)";
    await env.DB.batch([
      env.DB.prepare("INSERT OR IGNORE INTO numbers (number, created) VALUES (?, ?)").bind(RETIRED_NUMBER, now),
      env.DB.prepare(`DELETE FROM push_tokens WHERE machine IN ${leaving}`).bind(number),
      env.DB.prepare(`DELETE FROM readers WHERE machine IN ${leaving}`).bind(number),
      env.DB.prepare(
        `UPDATE machines SET number = ?, token_hash = 'retired:' || id, epson_key_hash = NULL, verified = NULL
         WHERE number = ?`,
      ).bind(RETIRED_NUMBER, number),
      move,
      env.DB.prepare("DELETE FROM accounts WHERE id = ?").bind(from),
    ]);
  }
  log("number-linked", { account: to, from, left: left.results.length });
}

// The address in a route's path, URL-encoded.
function pathNumber(segment: string): string {
  let v: string;
  try {
    v = decodeURIComponent(segment);
  } catch {
    throw new HttpError(400, "bad-number");
  }
  return cleanNumber(v);
}

// DELETE /api/v1/account/numbers/{number}: the address leaves the account
// for an account of its own, with no machines, so faxes to it are held as
// for any unclaimed address. Machines claimed on it stay on this account:
// they move to its default. The last address cannot leave; when the default
// leaves, the oldest address left becomes the default.
async function unlinkNumber(req: Request, env: Env, segment: string): Promise<Response> {
  const me = await requireMachine(req, env);
  const number = pathNumber(segment);
  const rows = await env.DB.prepare(
    `SELECT n.number, a.send_from FROM numbers n JOIN accounts a ON a.id = n.account
     WHERE n.account = ? ORDER BY n.joined, n.number`,
  )
    .bind(me.account)
    .all<{ number: string; send_from: string }>();
  if (!rows.results.some((r) => r.number === number)) throw new HttpError(404, "not-found");
  if (rows.results.length === 1) throw new HttpError(409, "last-number");
  const sendFrom = rows.results[0]?.send_from as string;
  const next = sendFrom === number ? (rows.results.find((r) => r.number !== number)?.number as string) : sendFrom;
  const now = Date.now();
  const fresh = crypto.randomUUID().replace(/-/g, "");
  await env.DB.batch([
    env.DB.prepare("INSERT INTO accounts (id, send_from, created) VALUES (?, ?, ?)").bind(fresh, number, now),
    env.DB.prepare("UPDATE numbers SET account = ?, joined = ? WHERE number = ?").bind(fresh, now, number),
    env.DB.prepare("UPDATE accounts SET send_from = ? WHERE id = ?").bind(next, me.account),
    env.DB.prepare("UPDATE machines SET number = ? WHERE number = ?").bind(next, number),
  ]);
  log("number-unlinked", { machine: me.id, account: me.account, into: fresh });
  return json(await accountJson(env, me.account));
}

// PUT /api/v1/account/default {number}: the address the account's faxes go
// out from.
async function setDefault(req: Request, env: Env): Promise<Response> {
  const me = await requireMachine(req, env);
  const number = cleanNumber((await body(req)).number);
  if ((await accountOf(env, number)) !== me.account) throw new HttpError(404, "not-found");
  await env.DB.prepare("UPDATE accounts SET send_from = ? WHERE id = ?").bind(number, me.account).run();
  log("default-changed", { machine: me.id, account: me.account });
  return json(await accountJson(env, me.account));
}

// Machines new to an account (one just claimed, or every machine of an
// account an address was just linked to) get the faxes still held for any
// address of the account: sent within HOLD_MS and not yet printed or expired
// at every machine they went to. A fax sent just before a phone was set up
// again reaches the new machine. So does a fax sent to an address of the
// account before anyone had claimed it (the table `pending`): its rows become
// transmissions and are deleted, and a later machine finds it by those
// transmissions, as above. A machine that has a fax already is not given it
// again, however many of the account's addresses it was sent to.
async function deliverHeld(
  env: Env,
  ctx: ExecutionContext,
  account: string,
  machineIds: string[],
  now: number,
): Promise<void> {
  if (machineIds.length === 0) return;
  const since = now - HOLD_MS;
  type Held = { id: string; seq: number; to_number: string; to_handle: string | null };
  const [held, waiting] = await env.DB.batch<Held>([
    // One row per fax: the first transmission of it to the account (SQLite
    // takes the bare columns from the MIN row).
    env.DB.prepare(
      `SELECT f.id, f.seq, t.to_number, t.to_handle, MIN(t.rowid) AS first
       FROM faxes f JOIN transmissions t ON t.fax_id = f.id JOIN numbers n ON n.number = t.to_number
       WHERE n.account = ? AND f.deleted IS NULL AND f.created > ?
         AND EXISTS (SELECT 1 FROM transmissions o WHERE o.fax_id = f.id AND o.state != 'done')
       GROUP BY f.id`,
    ).bind(account, since),
    env.DB.prepare(
      `SELECT f.id, f.seq, p.number AS to_number, NULL AS to_handle
       FROM faxes f JOIN pending p ON p.fax_id = f.id JOIN numbers n ON n.number = p.number
       WHERE n.account = ? AND f.deleted IS NULL AND f.created > ?`,
    ).bind(account, since),
  ]);
  const faxes = new Map<string, Held>();
  for (const f of [...(held?.results ?? []), ...(waiting?.results ?? [])]) if (!faxes.has(f.id)) faxes.set(f.id, f);
  const pendingFaxes = new Set((waiting?.results ?? []).map((f) => f.id));
  if (faxes.size === 0) return;
  const list = [...faxes.values()].sort((a, b) => a.seq - b.seq);

  const deliveries: { machine: string; faxes: Held[]; tids: string[] }[] = [];
  for (const machine of machineIds) {
    const has = await env.DB.prepare("SELECT DISTINCT fax_id FROM transmissions WHERE machine = ?")
      .bind(machine)
      .all<{ fax_id: string }>();
    const had = new Set(has.results.map((r) => r.fax_id));
    const missing = list.filter((f) => !had.has(f.id));
    if (missing.length > 0) deliveries.push({ machine, faxes: missing, tids: missing.map(() => crypto.randomUUID()) });
  }
  const insert =
    "INSERT INTO transmissions (id, fax_id, machine, to_number, to_handle, created) VALUES (?, ?, ?, ?, ?, ?)";
  await env.DB.batch([
    ...deliveries.flatMap((d) =>
      d.faxes.map((f, i) => env.DB.prepare(insert).bind(d.tids[i], f.id, d.machine, f.to_number, f.to_handle, now)),
    ),
    ...[...pendingFaxes].map((f) =>
      env.DB.prepare(
        "DELETE FROM pending WHERE fax_id = ? AND number IN (SELECT number FROM numbers WHERE account = ?)",
      ).bind(f, account),
    ),
  ]);
  // A pending fax every machine had already is held for nothing now.
  for (const f of pendingFaxes) await deleteFaxIfDone(env, f);
  for (const d of deliveries) {
    const machine = stub(env, d.machine);
    for (const tid of d.tids) await machine.enqueue(tid);
    log("held-delivered", {
      machine: d.machine,
      transmissions: d.tids.length,
      pending: d.faxes.filter((f) => pendingFaxes.has(f.id)).length,
    });
    // One push for each machine, about the newest of its faxes, whatever
    // their address. It runs after the response.
    const newest = d.faxes[d.faxes.length - 1] as Held;
    const sender = await env.DB.prepare("SELECT s.name FROM faxes f JOIN machines s ON s.id = f.sender WHERE f.id = ?")
      .bind(newest.id)
      .first<{ name: string }>();
    ctx.waitUntil(pushFax(env, [d.machine], { fax: newest.id, ref: ref(newest.seq), from: sender?.name ?? null }));
  }
  const queued = deliveries.flatMap((d) => d.tids);
  if (queued.length > 0) ctx.waitUntil(drawForEpsonAll(env, queued));
}

// The cron: ends every transmission of a fax sent more than HOLD_MS ago that
// has not printed, which deletes the fax, deletes photos uploaded that long
// ago and never sent, and forgets fax IDs and receipts that old.
export async function expireHeld(env: Env, now = Date.now()): Promise<void> {
  const cutoff = now - HOLD_MS;
  const open = await env.DB.prepare(
    `SELECT t.id, t.machine FROM transmissions t JOIN faxes f ON f.id = t.fax_id
     WHERE t.state != 'done' AND f.created <= ? LIMIT 500`,
  )
    .bind(cutoff)
    .all<{ id: string; machine: string }>();
  for (const t of open.results) await stub(env, t.machine).expire(t.id);
  // Addresses still unclaimed when the hold ends: the fax is no longer held
  // for them, and is deleted if nothing else is open.
  const lapsed = await env.DB.prepare("DELETE FROM pending WHERE created <= ? RETURNING fax_id")
    .bind(cutoff)
    .all<{ fax_id: string }>();
  const links = await env.DB.prepare("DELETE FROM fax_links WHERE created <= ? RETURNING fax_id")
    .bind(cutoff)
    .all<{ fax_id: string }>();
  await env.DB.prepare("DELETE FROM link_claims WHERE fax_id NOT IN (SELECT fax_id FROM fax_links)").run();
  const lapsedFaxes = [...new Set([...lapsed.results, ...links.results].map((r) => r.fax_id))];
  for (const f of lapsedFaxes) await deleteFaxIfDone(env, f);
  const unsent = await env.DB.prepare(
    `SELECT id FROM photos p WHERE created <= ?
     AND NOT EXISTS (SELECT 1 FROM fax_photos fp WHERE fp.photo_id = p.id) LIMIT 500`,
  )
    .bind(cutoff)
    .all<{ id: string }>();
  if (unsent.results.length > 0) {
    await env.CONTENT.delete(unsent.results.map((p) => photoKey(p.id)));
    await env.DB.batch(unsent.results.map((p) => env.DB.prepare("DELETE FROM photos WHERE id = ?").bind(p.id)));
  }
  await env.DB.prepare("DELETE FROM fax_ids WHERE created <= ?").bind(cutoff).run();
  // Receipts end with the hold, whether or not the fax still exists.
  await env.DB.prepare("DELETE FROM receipts WHERE created <= ?").bind(cutoff).run();
  log("expired", { transmissions: open.results.length, pending: lapsed.results.length, photos: unsent.results.length });
}

// ---------------------------------------------------------------- sending

async function putPhoto(req: Request, env: Env, photoId: string): Promise<Response> {
  const me = await requireSender(req, env);
  if (!UUID.test(photoId)) throw new HttpError(400, "bad-id");
  const type = (req.headers.get("content-type") ?? "").split(";")[0]?.trim().toLowerCase() ?? "";
  if (!PHOTO_TYPES.has(type)) throw new HttpError(415, "bad-type");
  if (Number(req.headers.get("content-length") ?? 0) > MAX_PHOTO_BYTES) throw new HttpError(413, "too-large");
  const data = await req.arrayBuffer();
  if (data.byteLength > MAX_PHOTO_BYTES) throw new HttpError(413, "too-large");
  if (data.byteLength === 0) throw new HttpError(400, "empty");
  const owner = await env.DB.prepare("SELECT owner FROM photos WHERE id = ?").bind(photoId).first<{ owner: string }>();
  if (owner && owner.owner !== me.id) throw new HttpError(409, "photo-exists");
  await env.CONTENT.put(photoKey(photoId), data, { httpMetadata: { contentType: type } });
  await env.DB.prepare(
    "INSERT INTO photos (id, owner, type, size, created) VALUES (?, ?, ?, ?, ?) ON CONFLICT (id) DO UPDATE SET type = excluded.type, size = excluded.size",
  )
    .bind(photoId, me.id, type, data.byteLength, Date.now())
    .run();
  log("photo-stored", { machine: me.id, photo: photoId });
  return empty(201);
}

// 201: delivered to every machine on the address. 202: nobody has claimed
// the address yet; the fax is held for it (the table `pending`). 404: an
// unknown handle, or the review address, which nobody else can fax.
interface Recipient {
  to: string;
  status: 201 | 202 | 404;
  error?: "unclaimed";
}

async function sendFax(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const me = await requireSender(req, env);
  const b = await body(req, MAX_FAX_BODY_BYTES);
  const id = b.id;
  if (typeof id !== "string" || !UUID.test(id)) throw new HttpError(400, "bad-id");

  // A retry may come from any machine of the account that sent it.
  const existing = await env.DB.prepare(
    "SELECT n.account FROM faxes f LEFT JOIN numbers n ON n.number = f.sender_number WHERE f.id = ?",
  )
    .bind(id)
    .first<{ account: string | null }>();
  if (existing) {
    if (existing.account !== me.account) throw new HttpError(409, "fax-exists");
    return json(await sendResult(env, id), 200);
  }
  // Sent and already done: deleted, so the retry is answered without sending
  // it again.
  const done = await env.DB.prepare("SELECT seq FROM fax_ids WHERE id = ?").bind(id).first<{ seq: number }>();
  if (done) return json({ id, ref: ref(done.seq), transmissions: [] }, 200);

  const link = b.link === undefined ? null : readLink(b.link);
  if (link && (b.to !== undefined || b.machines !== undefined)) throw new HttpError(400, "bad-to");
  const toList = link ? [] : b.to;
  if (!Array.isArray(toList) || (toList.length < 1 && !link) || toList.length > MAX_RECIPIENTS)
    throw new HttpError(400, "bad-to");
  // Each entry is an address, or `~` and a handle. A handle is resolved here
  // and never given back as its address: the recipient, the transmission and
  // the report all say `~HANDLE`, in canonical form.
  const entries: { to: string; number: string | null; handle: string | null }[] = [];
  for (const n of toList) {
    let entry: (typeof entries)[number];
    if (typeof n === "string" && n.startsWith("~")) {
      const h = readHandle(n.slice(1));
      if (h === null) throw new HttpError(400, "bad-to");
      entry = { to: `~${h}`, number: await resolveHandle(env, h), handle: h };
    } else {
      const a = address(n);
      if (a === null) throw new HttpError(400, "bad-to");
      entry = { to: a, number: a, handle: null };
    }
    const dup = entries.some((e) => e.to === entry.to || (entry.number !== null && e.number === entry.number));
    if (!dup) entries.push(entry);
  }
  const photoIds = b.photos ?? [];
  if (!Array.isArray(photoIds) || photoIds.length > MAX_PHOTOS) throw new HttpError(400, "bad-photos");
  for (const p of photoIds) {
    if (typeof p !== "string" || !UUID.test(p)) throw new HttpError(400, "bad-photos");
    const row = await env.DB.prepare("SELECT owner FROM photos WHERE id = ?").bind(p).first<{ owner: string }>();
    if (!row || row.owner !== me.id) throw new HttpError(400, "unknown-photo");
  }
  // `machines` picks which of the sender's own machines receive a fax to the
  // sender's own address (MYSELF, docs/plans/2026-12-19-print-to-myself.md):
  // every `to` must be an address of the sender's account, and only the
  // machines named receive it.
  let only: string[] | null = null;
  if (b.machines !== undefined) {
    const ids = b.machines;
    if (!Array.isArray(ids) || ids.length < 1 || ids.length > MAX_RECIPIENTS) throw new HttpError(400, "bad-machines");
    const own = await accountMachines(env, me.account);
    only = [];
    for (const m of ids) {
      if (typeof m !== "string" || !own.includes(m)) throw new HttpError(400, "bad-machines");
      if (!only.includes(m)) only.push(m);
    }
    for (const e of entries) {
      if (e.number === null || (await accountOf(env, e.number)) !== me.account) throw new HttpError(400, "not-own");
    }
  }
  if (typeof b.html !== "string") throw new HttpError(400, "bad-html");
  const html = await sanitize(b.html, photoIds.length);
  if (articleBytes(html).some((n) => n > MAX_BYTES)) throw new HttpError(413, "html-too-large");

  // The review account (src/review.ts) faxes only itself, and only the
  // sending machine receives it; nobody else can fax it.
  const fromReview = isReview(env, me.number);
  if (fromReview && entries.some((e) => e.number !== me.number)) throw new HttpError(403, "review-only");

  // Who receives: every machine of the account of each claimed address, once
  // each, however many of the account's addresses are in `to`; the first
  // such address is the transmission's. An address whose account has no
  // machine (nobody has claimed it, or it was removed from an account) is
  // held for whoever claims it within HOLD_MS. An unknown handle stands for
  // no address, and the review address is never held.
  const recipients: Recipient[] = [];
  const targets: { machine: string; number: string; handle: string | null }[] = [];
  const pending: string[] = [];
  for (const e of entries) {
    if (e.number === null || (!fromReview && isReview(env, e.number))) {
      recipients.push({ to: e.to, status: 404, error: "unclaimed" });
      continue;
    }
    let machines: string[] = [];
    if (fromReview) machines = [me.id];
    else if (only !== null) machines = only;
    else {
      const account = await accountOf(env, e.number);
      if (account !== null) machines = await accountMachines(env, account);
    }
    if (machines.length === 0) {
      recipients.push({ to: e.to, status: 202 });
      pending.push(e.number);
      continue;
    }
    recipients.push({ to: e.to, status: 201 });
    for (const m of machines) {
      if (!targets.some((t) => t.machine === m)) targets.push({ machine: m, number: e.number, handle: e.handle });
    }
  }
  if (link) recipients.push({ to: LINK_RECIPIENT, status: 202 });
  else if (targets.length === 0 && pending.length === 0) {
    log("fax-refused", { machine: me.id, fax: id, recipients: recipients.length });
    return json({ error: "unclaimed", recipients }, 404);
  }

  const now = Date.now();
  // Headed with the account's default address; its handle goes out as
  // from.handle, so it must exist.
  const sendFrom = await env.DB.prepare("SELECT send_from FROM accounts WHERE id = ?")
    .bind(me.account)
    .first<{ send_from: string }>();
  const senderNumber = sendFrom?.send_from ?? me.number;
  await ensureHandle(env, senderNumber);
  await env.CONTENT.put(htmlKey(id), html, { httpMetadata: { contentType: "text/html; charset=utf-8" } });
  const stmts = [
    env.DB.prepare(
      "INSERT INTO faxes (id, sender, sender_number, photos, created, linked) VALUES (?, ?, ?, ?, ?, ?)",
    ).bind(id, me.id, senderNumber, photoIds.length, now, link ? 1 : 0),
    ...photoIds.map((p, n) =>
      env.DB.prepare("INSERT INTO fax_photos (fax_id, n, photo_id) VALUES (?, ?, ?)").bind(id, n, p),
    ),
  ];
  const tids = targets.map(() => crypto.randomUUID());
  targets.forEach((t, i) => {
    stmts.push(
      env.DB.prepare(
        "INSERT INTO transmissions (id, fax_id, machine, to_number, to_handle, created) VALUES (?, ?, ?, ?, ?, ?)",
      ).bind(tids[i], id, t.machine, t.number, t.handle, now),
    );
  });
  for (const n of pending) {
    stmts.push(env.DB.prepare("INSERT INTO pending (fax_id, number, created) VALUES (?, ?, ?)").bind(id, n, now));
  }
  if (link) {
    stmts.push(
      env.DB.prepare("INSERT INTO fax_links (fax_id, secret_hash, prints, created) VALUES (?, ?, ?, ?)").bind(
        id,
        await sha256(link.secret),
        link.prints,
        now,
      ),
    );
  }
  await env.DB.batch(stmts);
  await Promise.all(targets.map((t, i) => stub(env, t.machine).enqueue(tids[i] as string)));
  log("fax-accepted", {
    machine: me.id,
    fax: id,
    transmissions: tids.length,
    pending: pending.length,
    prints: link?.prints,
    unclaimed: recipients.filter((r) => r.status === 404).length,
  });
  const result = await sendResult(env, id);
  // Drawn now for an Epson printer among them, so its next request is quick.
  if (tids.length > 0) ctx.waitUntil(drawForEpsonAll(env, tids));
  // One push per machine that received it, after the response.
  if (targets.length > 0) {
    ctx.waitUntil(
      pushFax(
        env,
        targets.map((t) => t.machine),
        { fax: id, ref: result.ref, from: me.name },
      ),
    );
  }
  return json({ ...result, recipients }, 201);
}

async function sendResult(env: Env, faxId: string) {
  const fax = await env.DB.prepare("SELECT seq FROM faxes WHERE id = ?").bind(faxId).first<{ seq: number }>();
  const rows = await env.DB.prepare(
    "SELECT t.id, t.to_number, t.to_handle, f.linked FROM transmissions t JOIN faxes f ON f.id = t.fax_id WHERE t.fax_id = ? ORDER BY t.rowid",
  )
    .bind(faxId)
    .all<{ id: string; to_number: string; to_handle: string | null; linked: number }>();
  return {
    id: faxId,
    ref: ref(fax?.seq ?? 0),
    transmissions: byRecipient(rows.results, sentTo).map(([to, [first]]) => ({ id: first.id, to })),
  };
}

// What a sender is told is per recipient, never per machine: how many
// machines the recipient has, and which of them did what, is not the
// sender's to know (docs/plans/2026-12-29-fax-states.md).
function byRecipient<T>(rows: T[], to: (row: T) => string): [string, [T, ...T[]]][] {
  const groups = new Map<string, [T, ...T[]]>();
  for (const r of rows) {
    const group = groups.get(to(r));
    if (group) group.push(r);
    else groups.set(to(r), [r]);
  }
  return [...groups];
}

// The earliest time in `times`, or null.
function earliest(times: (number | null)[]): number | null {
  const set = times.filter((t) => t !== null);
  return set.length === 0 ? null : Math.min(...set);
}

// Of a recipient's transmissions, the one that says how far the fax got:
// delivered to any machine, else out, else queued, else failed on them all.
function furthest<T extends { state: string; result: string | null; finish: number | null }>(rows: [T, ...T[]]): T {
  const rank = (r: T) => (r.result === "OK" ? 0 : r.state === "sent" ? 1 : r.state === "done" ? 3 : 2);
  return rows.reduce((a, b) => {
    if (rank(a) !== rank(b)) return rank(a) < rank(b) ? a : b;
    return (b.finish ?? Infinity) < (a.finish ?? Infinity) ? b : a;
  });
}

// The server's own reasons. Anything else came from the recipient's machine
// and may name its printer or its address.
const SENDER_REASONS = ["expired", "deleted"];

// What a sender is told a transmission went to: what they gave. A handle is
// never turned back into its address, and a fax sent in a message names no one.
const sentTo = (r: { to_number: string; to_handle: string | null; linked: number }) =>
  r.linked ? LINK_RECIPIENT : r.to_handle === null ? r.to_number : `~${r.to_handle}`;

const ref = (seq: number) => `FX-${String(seq).padStart(6, "0")}`;
const iso = (ms: number | null) => (ms === null ? null : new Date(ms).toISOString());

async function report(req: Request, env: Env, faxId: string): Promise<Response> {
  const me = await requireMachine(req, env);
  // Any machine of the account it was sent from can read it.
  const fax = await env.DB.prepare(
    "SELECT f.seq, n.account FROM faxes f LEFT JOIN numbers n ON n.number = f.sender_number WHERE f.id = ?",
  )
    .bind(faxId)
    .first<{ seq: number; account: string | null }>();
  if (!fax || fax.account !== me.account) throw new HttpError(404, "not-found");
  const rows = await env.DB.prepare(
    "SELECT t.id, t.to_number, t.to_handle, f.linked, t.start, t.finish, t.state, t.result, t.reason, t.attempts FROM transmissions t JOIN faxes f ON f.id = t.fax_id WHERE t.fax_id = ? ORDER BY t.rowid",
  )
    .bind(faxId)
    .all<{
      id: string;
      to_number: string;
      to_handle: string | null;
      linked: number;
      start: number | null;
      finish: number | null;
      state: string;
      result: string | null;
      reason: string | null;
      attempts: number;
    }>();
  // Addresses nobody has claimed yet: the fax is held for them.
  const waiting = await env.DB.prepare("SELECT number FROM pending WHERE fax_id = ? ORDER BY rowid")
    .bind(faxId)
    .all<{ number: string }>();
  return json({
    id: faxId,
    ref: ref(fax.seq),
    pending: waiting.results.map((r) => ({ to: r.number })),
    transmissions: byRecipient(rows.results, sentTo).map(([to, group]) => {
      const r = furthest(group);
      return {
        id: group[0].id,
        to,
        start: iso(r.start),
        duration: r.start !== null && r.finish !== null ? Math.round((r.finish - r.start) / 1000) : null,
        state: r.state,
        result: r.result,
        reason: r.reason !== null && SENDER_REASONS.includes(r.reason) ? r.reason : null,
        attempts: r.attempts,
      };
    }),
  });
}

// GET /api/v1/faxes/{id}/receipts: how far the fax got with each recipient
// after it was delivered (docs/plans/2026-12-20-viewed-printed.md), for any
// machine of the account it was sent from, whether or not the fax itself
// still exists. One entry per recipient any machine of whose has it, with the
// first time of each event on any of them; an empty list while
// the fax exists and none is delivered yet. 404 when the fax was not sent
// from this account, or it and its receipts are gone (HOLD_MS after it was
// sent).
async function receipts(req: Request, env: Env, faxId: string): Promise<Response> {
  const me = await requireMachine(req, env);
  const rows = await env.DB.prepare(
    `SELECT "to", delivered, viewed, printed FROM receipts
     WHERE fax_id = ? AND sender_account = ? AND created > ? ORDER BY delivered, transmission`,
  )
    .bind(faxId, me.account, Date.now() - HOLD_MS)
    .all<{ to: string; delivered: number; viewed: number | null; printed: number | null }>();
  if (rows.results.length === 0) {
    const fax = await env.DB.prepare(
      "SELECT n.account FROM faxes f LEFT JOIN numbers n ON n.number = f.sender_number WHERE f.id = ?",
    )
      .bind(faxId)
      .first<{ account: string | null }>();
    if (!fax || fax.account !== me.account) throw new HttpError(404, "not-found");
  }
  return json({
    id: faxId,
    receipts: byRecipient(rows.results, (r) => r.to).map(([to, group]) => ({
      to,
      delivered: iso(earliest(group.map((r) => r.delivered))),
      viewed: iso(earliest(group.map((r) => r.viewed))),
      printed: iso(earliest(group.map((r) => r.printed))),
    })),
  });
}

// DELETE /api/v1/faxes/{id}: the sender deleted the fax on its phone
// (docs/plans/2026-12-21-print-and-delete.md), for any machine of the
// account it was sent from, as the report. Each transmission still queued
// ends FAIL `deleted` and leaves its machine's queue; each address it is
// held for (pending) is dropped. One out to a machine cannot be recalled and
// finishes as it would. The fax's receipts are deleted, and the fax with
// them once nothing is out. `deleted` counts the recipients it was
// cancelled for, `out` those a machine of whose still has it out. 404 when the
// fax was not sent from this account, or it and its receipts are gone.
async function deleteFax(req: Request, env: Env, faxId: string): Promise<Response> {
  const me = await requireMachine(req, env);
  const fax = await env.DB.prepare(
    "SELECT n.account FROM faxes f LEFT JOIN numbers n ON n.number = f.sender_number WHERE f.id = ?",
  )
    .bind(faxId)
    .first<{ account: string | null }>();
  const mine = fax !== null && fax.account === me.account;
  const cancelled = new Set<string>();
  const still = new Set<string>();
  if (mine) {
    const held = await env.DB.prepare("DELETE FROM pending WHERE fax_id = ? RETURNING number")
      .bind(faxId)
      .all<{ number: string }>();
    for (const h of held.results) cancelled.add(h.number);
    const [link] = await env.DB.batch([
      env.DB.prepare("DELETE FROM fax_links WHERE fax_id = ?").bind(faxId),
      env.DB.prepare("DELETE FROM link_claims WHERE fax_id = ?").bind(faxId),
    ]);
    if (link && link.meta.changes > 0) cancelled.add(LINK_RECIPIENT);
    const open = await env.DB.prepare(
      "SELECT t.id, t.machine, t.to_number, t.to_handle, f.linked FROM transmissions t JOIN faxes f ON f.id = t.fax_id WHERE t.fax_id = ? AND t.state != 'done'",
    )
      .bind(faxId)
      .all<{ id: string; machine: string; to_number: string; to_handle: string | null; linked: number }>();
    for (const t of open.results) {
      if (await stub(env, t.machine).cancel(t.id, "deleted")) cancelled.add(sentTo(t));
      else still.add(sentTo(t));
    }
  }
  const out = still.size;
  const deleted = [...cancelled].filter((to) => !still.has(to)).length;
  const gone = await env.DB.prepare("DELETE FROM receipts WHERE fax_id = ? AND sender_account = ?")
    .bind(faxId, me.account)
    .run();
  if (!mine && gone.meta.changes === 0) throw new HttpError(404, "not-found");
  if (mine) await deleteFaxIfDone(env, faxId);
  else {
    await env.DB.batch([
      env.DB.prepare("DELETE FROM fax_links WHERE fax_id = ?").bind(faxId),
      env.DB.prepare("DELETE FROM link_claims WHERE fax_id = ?").bind(faxId),
    ]);
  }
  log("fax-recalled", { fax: faxId, deleted, out, receipts: gone.meta.changes });
  return json({ deleted, out });
}

// ---------------------------------------------------------------- faxes in messages

// A fax sent in an iMessage (docs/plans/2027-01-01-messages-faxes.md): the
// sender's phone makes the secret, so a retried send is the same fax. It
// comes back in a header, never in a URL, which the request logs keep. They
// keep headers too, but for those with `secret` (or the like) in the name.
const SECRET_HEADER = "facsimile-secret";
const LINK_SECRET = /^[A-Za-z0-9_-]{43}$/;

function readLink(v: unknown): { secret: string; prints: number } {
  const { secret, prints } = (v ?? {}) as Record<string, unknown>;
  if (typeof secret !== "string" || !LINK_SECRET.test(secret)) throw new HttpError(400, "bad-link");
  if (typeof prints !== "number" || !Number.isInteger(prints) || prints < 1 || prints > MAX_RECIPIENTS) {
    throw new HttpError(400, "bad-link");
  }
  return { secret, prints };
}

interface LinkedFax {
  id: string;
  prints: number;
  claims: number;
  // Null once the fax is deleted: everyone who may has printed it.
  seq: number | null;
  created: number;
  photos: number | null;
  name: string | null;
  number: string | null;
  handle: string | null;
}

// The fax the request holds the secret of. 404 for a wrong secret as for an
// unknown, recalled or expired fax. The review account's are its own alone,
// and it can open no one else's (src/review.ts).
async function linkedFax(req: Request, env: Env, faxId: string, me: MachineRow | null): Promise<LinkedFax> {
  const secret = req.headers.get(SECRET_HEADER) ?? "";
  if (!LINK_SECRET.test(secret)) throw new HttpError(404, "not-found");
  const fax = await env.DB.prepare(
    `SELECT l.fax_id AS id, l.prints, (SELECT COUNT(*) FROM link_claims c WHERE c.fax_id = l.fax_id) AS claims,
            l.created, f.seq, f.photos, s.name, f.sender_number AS number, h.handle
     FROM fax_links l LEFT JOIN faxes f ON f.id = l.fax_id LEFT JOIN machines s ON s.id = f.sender
     LEFT JOIN handles h ON h.number = f.sender_number
     WHERE l.fax_id = ? AND l.secret_hash = ? AND l.created > ?`,
  )
    .bind(faxId, await sha256(secret), Date.now() - HOLD_MS)
    .first<LinkedFax>();
  if (!fax) throw new HttpError(404, "not-found");
  if (fax.number !== null && isReview(env, fax.number) !== (me !== null && isReview(env, me.number))) {
    throw new HttpError(404, "not-found");
  }
  return fax;
}

// How far the fax got with the caller's account (`claim`: null until it
// presses PRINT), and with everyone when the caller's account sent it
// (`receipt`).
async function linkStatus(env: Env, fax: LinkedFax, me: MachineRow | null) {
  let claim: "waiting" | "delivered" | null = null;
  let receipt: "waiting" | "delivered" | "printed" | "viewed" | null = null;
  if (me) {
    const row = await env.DB.prepare(
      `SELECT (SELECT COUNT(*) FROM link_claims WHERE fax_id = ?1 AND account = ?2) AS claimed,
              (SELECT COUNT(*) FROM receipts r JOIN machines m ON m.id = r.machine JOIN numbers n ON n.number = m.number
               WHERE r.fax_id = ?1 AND n.account = ?2) AS delivered`,
    )
      .bind(fax.id, me.account)
      .first<{ claimed: number; delivered: number }>();
    if (row?.claimed) claim = row.delivered > 0 ? "delivered" : "waiting";
    const got = await env.DB.prepare(
      `SELECT COUNT(*) AS delivered, COUNT(printed) AS printed, COUNT(viewed) AS viewed FROM receipts
       WHERE fax_id = ? AND sender_account = ?`,
    )
      .bind(fax.id, me.account)
      .first<{ delivered: number; printed: number; viewed: number }>();
    if (got?.delivered) receipt = got.viewed ? "viewed" : got.printed ? "printed" : "delivered";
    else if (fax.number !== null && (await accountOf(env, fax.number)) === me.account) receipt = "waiting";
  }
  return { claim, receipt, left: fax.seq === null ? 0 : Math.max(0, fax.prints - fax.claims) };
}

const priv = (r: Response) => {
  r.headers.set("cache-control", "no-store");
  return r;
};

// GET /api/v1/faxes/{id}/link: the fax and how far it got, for anyone with
// its secret. `fax` is null once it is deleted.
async function readLinked(req: Request, env: Env, faxId: string): Promise<Response> {
  const me = await bearer(req, env);
  const fax = await linkedFax(req, env, faxId, me);
  const status = await linkStatus(env, fax, me);
  if (fax.seq === null) return priv(json({ id: fax.id, ...status, fax: null }));
  const obj = await env.CONTENT.get(htmlKey(fax.id));
  return priv(
    json({
      id: fax.id,
      ...status,
      fax: {
        id: fax.id,
        ref: ref(fax.seq),
        from: { name: (fax.name ?? "").toUpperCase(), number: mask(fax.number ?? ""), handle: fax.handle },
        date: iso(fax.created),
        html: obj ? await obj.text() : "",
        photos: fax.photos ?? 0,
      },
    }),
  );
}

async function linkedPhoto(req: Request, env: Env, faxId: string, n: number): Promise<Response> {
  const fax = await linkedFax(req, env, faxId, await bearer(req, env));
  return priv(await faxPhoto(env, fax.id, n));
}

// POST /api/v1/faxes/{id}/link: PRINT. The fax goes to every machine of the
// caller's account as one sent to its address would. 201, or 200 when the
// account printed it before; 409 `all-printed` when no print is left.
async function claimLinked(req: Request, env: Env, faxId: string, ctx: ExecutionContext): Promise<Response> {
  const me = await requireMachine(req, env);
  const fax = await linkedFax(req, env, faxId, me);
  const before = await linkStatus(env, fax, me);
  if (before.claim !== null) return priv(json({ id: fax.id, ...before }));
  if (before.left === 0) throw new HttpError(409, "all-printed");

  const now = Date.now();
  const claim = crypto.randomUUID();
  const machines = isReview(env, me.number) ? [me.id] : await accountMachines(env, me.account);
  const tids = machines.map(() => crypto.randomUUID());
  // One batch, so a print is never counted without its transmissions, and two
  // phones never take the last one both.
  const [claimed] = await env.DB.batch([
    env.DB.prepare(
      `INSERT INTO link_claims (id, fax_id, account, created) SELECT ?1, ?2, ?3, ?4
       WHERE EXISTS (SELECT 1 FROM faxes WHERE id = ?2)
         AND (SELECT COUNT(*) FROM link_claims WHERE fax_id = ?2) < (SELECT prints FROM fax_links WHERE fax_id = ?2)
       ON CONFLICT (fax_id, account) DO NOTHING`,
    ).bind(claim, fax.id, me.account, now),
    ...machines.map((m, i) =>
      env.DB.prepare(
        `INSERT INTO transmissions (id, fax_id, machine, to_number, created) SELECT ?, ?, ?, ?, ?
         WHERE EXISTS (SELECT 1 FROM link_claims WHERE id = ?)`,
      ).bind(tids[i], fax.id, m, me.number, now, claim),
    ),
  ]);
  const after = async () => linkStatus(env, await linkedFax(req, env, faxId, me), me);
  if (!claimed?.meta.changes) {
    const status = await after();
    if (status.claim === null) throw new HttpError(409, "all-printed");
    return priv(json({ id: fax.id, ...status }));
  }
  await Promise.all(machines.map((m, i) => stub(env, m).enqueue(tids[i] as string)));
  log("link-claimed", { machine: me.id, fax: fax.id, transmissions: tids.length });
  ctx.waitUntil(drawForEpsonAll(env, tids));
  ctx.waitUntil(pushFax(env, machines, { fax: fax.id, ref: ref(fax.seq ?? 0), from: fax.name }));
  return priv(json({ id: fax.id, ...(await after()) }, 201));
}

// ---------------------------------------------------------------- receiving

async function ownMachine(req: Request, env: Env, machineId: string): Promise<MachineRow> {
  const me = await requireMachine(req, env);
  if (me.id !== machineId) throw new HttpError(403, "forbidden");
  return me;
}

interface TransmissionRow {
  id: string;
  fax_id: string;
  machine: string;
  state: string;
  seq: number;
  created: number;
  photos: number;
  from_name: string;
  from_number: string;
  from_handle: string | null;
  to_name: string;
  to_number: string;
  to_handle: string | null;
  self: number;
}

async function transmissionRow(env: Env, tid: string): Promise<TransmissionRow | null> {
  return env.DB.prepare(
    `SELECT t.id, t.fax_id, t.machine, t.state, f.seq, f.created, f.photos,
            s.name AS from_name, f.sender_number AS from_number, h.handle AS from_handle,
            r.name AS to_name, t.to_number, th.handle AS to_handle,
            (nf.account IS NOT NULL AND nf.account = nt.account) AS self
     FROM transmissions t JOIN faxes f ON f.id = t.fax_id
     JOIN machines s ON s.id = f.sender JOIN machines r ON r.id = t.machine
     LEFT JOIN handles h ON h.number = f.sender_number LEFT JOIN handles th ON th.number = t.to_number
     LEFT JOIN numbers nf ON nf.number = f.sender_number LEFT JOIN numbers nt ON nt.number = t.to_number
     WHERE t.id = ?`,
  )
    .bind(tid)
    .first<TransmissionRow>();
}

// Every poll response, 200 or 204, carries the machine's own handle in the
// Facsimile-Handle header, made then if the address has none. That is how a
// machine claimed before handles existed gets one.
const HANDLE_HEADER = "facsimile-handle";

// Notes that the machine asked for faxes, at most once every SEEN_MS.
async function markSeen(env: Env, machineId: string): Promise<void> {
  const now = Date.now();
  await env.DB.prepare("UPDATE machines SET seen = ? WHERE id = ? AND (seen IS NULL OR seen < ?)")
    .bind(now, machineId, now - SEEN_MS)
    .run();
}

// A transmission as a poll answers it, and as the renderer draws it.
// `handle` is the receiving machine's own.
async function transmissionJson(env: Env, t: TransmissionRow, handle: string) {
  const obj = await env.CONTENT.get(htmlKey(t.fax_id));
  return {
    id: t.id,
    ref: ref(t.seq),
    from: { name: t.from_name.toUpperCase(), number: mask(t.from_number), handle: t.from_handle },
    to: { name: t.to_name.toUpperCase(), number: mask(t.to_number), handle: t.to_handle ?? handle },
    date: new Date(t.created).toISOString(),
    html: obj ? await obj.text() : "",
    photos: t.photos,
    // Sent to an address of the sender's own account: the machine prints
    // the content alone, with no header or form (render/README.md, "Self
    // sends"). Only the server can say so, so no one else's fax can print
    // without the line that names its sender.
    ...(t.self ? { self: true } : {}),
  };
}

async function poll(req: Request, env: Env, machineId: string, url: URL): Promise<Response> {
  const me = await ownMachine(req, env, machineId);
  const handle = await ensureHandle(env, me.number);
  await markSeen(env, me.id);
  const withHandle = (r: Response) => {
    r.headers.set(HANDLE_HEADER, handle);
    return r;
  };
  const wait = Number(url.searchParams.get("wait") ?? 0);
  const tid = await stub(env, machineId).poll(Number.isFinite(wait) ? Math.min(wait, MAX_WAIT_SECONDS) : 0);
  if (!tid) return withHandle(empty(204));
  const t = await transmissionRow(env, tid);
  if (!t) return withHandle(empty(204));
  return withHandle(json(await transmissionJson(env, t, handle)));
}

async function photo(req: Request, env: Env, tid: string, n: number): Promise<Response> {
  const me = await requireMachine(req, env);
  const t = await transmissionRow(env, tid);
  if (!t || t.machine !== me.id) throw new HttpError(404, "not-found");
  if (t.state === "done") throw new HttpError(410, "gone");
  return faxPhoto(env, t.fax_id, n);
}

async function faxPhoto(env: Env, faxId: string, n: number): Promise<Response> {
  const p = await env.DB.prepare("SELECT photo_id FROM fax_photos WHERE fax_id = ? AND n = ?")
    .bind(faxId, n)
    .first<{ photo_id: string }>();
  if (!p) throw new HttpError(404, "not-found");
  const obj = await env.CONTENT.get(photoKey(p.photo_id));
  if (!obj) throw new HttpError(410, "gone");
  return new Response(obj.body, {
    headers: { "content-type": obj.httpMetadata?.contentType ?? "application/octet-stream" },
  });
}

async function confirm(req: Request, env: Env, tid: string, outcome: "printed" | "failed"): Promise<Response> {
  const me = await requireMachine(req, env);
  const t = await env.DB.prepare("SELECT machine, state, result FROM transmissions WHERE id = ?")
    .bind(tid)
    .first<{ machine: string; state: string; result: string | null }>();
  if (!t || t.machine !== me.id) throw new HttpError(404, "not-found");
  const machine = stub(env, me.id);
  if (outcome === "printed") {
    if (t.state === "done" && t.result === "OK") return empty(204);
    // A Pi (`bridge`) confirms after its printer took the sheet: delivered
    // and printed at once. A phone confirms once the fax is on its roll, and
    // reports printing later (receipt below).
    if (!(await machine.printed(tid, me.kind === "bridge"))) throw new HttpError(409, "not-out");
    return empty(204);
  }
  let reason = "failed";
  if (req.headers.get("content-type")?.includes("json")) {
    const b = await body(req);
    if (typeof b.reason === "string") reason = b.reason.slice(0, 64).replace(/[^a-z0-9 _-]/gi, "");
  }
  if (!(await machine.failed(tid, reason))) throw new HttpError(409, "not-out");
  return empty(204);
}

// POST /v1/transmissions/{id}/receipt {event: "viewed" | "printed"}: the
// receiving machine tells the sender its fax was on screen, or printed. 204
// when recorded, or recorded before (the first time is kept); 404 when there
// is no receipt for this transmission and this machine.
async function receipt(req: Request, env: Env, tid: string): Promise<Response> {
  const me = await requireMachine(req, env);
  const event = (await body(req)).event;
  if (event !== "viewed" && event !== "printed") throw new HttpError(400, "bad-event");
  if (!(await recordReceipt(env, tid, me.id, event))) throw new HttpError(404, "not-found");
  return empty(204);
}

// ---------------------------------------------------------------- Epson Server Direct Print

// An Epson printer that fetches its own faxes (docs/plans/2026-12-20-epson-server-direct-print.md).
const EPSON_SDP = "epson-sdp";
// The TM-m30III's head, in dots.
const EPSON_DOTS = 576;
// Failed attempts to draw one transmission before it ends as FAIL `render`.
const EPSON_RENDER_TRIES = 3;
// The settled state of a job the printer had but never confirmed (the
// plan's decision 8): OK, with this reason, and not offered again.
const SENT_UNCONFIRMED = "sent-unconfirmed";
// The largest form the printer sends: a ResponseFile for one job is small.
const MAX_EPSON_FORM = 64 * 1024;

const xml = (s: string) =>
  new Response(s, { status: 200, headers: { "content-type": "text/xml; charset=utf-8", "cache-control": "no-store" } });

// The machine whose Epson ID this is, or null.
async function epsonMachine(env: Env, id: string): Promise<MachineRow | null> {
  if (!EPSON_ID.test(id)) return null;
  return env.DB.prepare("SELECT * FROM machines WHERE epson_key_hash = ? AND transport = ?")
    .bind(await hashToken(id), EPSON_SDP)
    .first<MachineRow>();
}

// Draws transmission `tid` and keeps the bitmap in R2, unless it is kept
// already. On failure, counts it; at EPSON_RENDER_TRIES the transmission
// ends as FAIL `render`. Returns the bitmap, or null.
async function drawForEpson(env: Env, tid: string): Promise<EpsonBitmap | null> {
  const key = epsonKey(tid);
  const kept = await env.CONTENT.get(key);
  if (kept) {
    const width = Number(kept.customMetadata?.width);
    const height = Number(kept.customMetadata?.height);
    const rows = new Uint8Array(await kept.arrayBuffer());
    if (width > 0 && height > 0 && rows.length === rowBytes(width) * height) return { width, height, rows };
  }
  const t = await transmissionRow(env, tid);
  if (!t || t.state === "done") return null;
  try {
    const handle = await ensureHandle(env, t.to_number);
    const transmission = await transmissionJson(env, t, handle);
    const photos: string[] = [];
    if (t.photos > 0) {
      const ids = await env.DB.prepare("SELECT n, photo_id FROM fax_photos WHERE fax_id = ? ORDER BY n")
        .bind(t.fax_id)
        .all<{ n: number; photo_id: string }>();
      for (const p of ids.results) {
        const obj = await env.CONTENT.get(photoKey(p.photo_id));
        if (!obj) throw new Error("photo missing");
        const type = obj.httpMetadata?.contentType ?? "application/octet-stream";
        photos.push(`data:${type};base64,${base64(new Uint8Array(await obj.arrayBuffer()))}`);
      }
    }
    const bitmap = await epsonRenderer.current.render(env, transmission, photos, EPSON_DOTS);
    await env.CONTENT.put(key, bitmap.rows, {
      customMetadata: { width: String(bitmap.width), height: String(bitmap.height) },
    });
    log("epson-drawn", { transmission: tid });
    return bitmap;
  } catch {
    // Only IDs are logged: a message from the browser could hold fax text.
    const row = await env.DB.prepare(
      "UPDATE transmissions SET render_failures = render_failures + 1 WHERE id = ? RETURNING render_failures, machine",
    )
      .bind(tid)
      .first<{ render_failures: number; machine: string }>();
    log("error", { name: "epson-render", transmission: tid, failures: row?.render_failures ?? 0 });
    if (row && row.render_failures >= EPSON_RENDER_TRIES) await stub(env, row.machine).drop(tid, "render");
    return null;
  }
}

// After a send: draws each of `tids` that went to an Epson printer.
async function drawForEpsonAll(env: Env, tids: string[]): Promise<void> {
  if (tids.length === 0) return;
  const rows = await env.DB.prepare(
    `SELECT t.id FROM transmissions t JOIN machines m ON m.id = t.machine
     WHERE m.transport = ? AND t.id IN (SELECT value FROM json_each(?))`,
  )
    .bind(EPSON_SDP, JSON.stringify(tids))
    .all<{ id: string }>();
  for (const r of rows.results) await drawForEpson(env, r.id);
}

// POST /v1/epson: Server Direct Print. The printer posts a form, with its
// Epson ID as `ID`. `GetRequest` is answered with one fax as ePOS-Print XML,
// or nothing; `SetResponse` carries the result of the last one. Every
// answer to a known printer is 200, which is what the printer expects.
async function epson(req: Request, env: Env): Promise<Response> {
  if (Number(req.headers.get("content-length") ?? 0) > MAX_EPSON_FORM) throw new HttpError(413, "too-large");
  const raw = await req.text();
  if (raw.length > MAX_EPSON_FORM) throw new HttpError(413, "too-large");
  const form = parseForm(raw);
  const me = await epsonMachine(env, form.id);
  if (!me) return empty(401);
  await markSeen(env, me.id);
  if (form.connectionType === "GetRequest") return epsonGet(env, me);
  if (form.connectionType === "SetResponse") {
    await epsonSet(env, me, form.responseFile);
    return empty(200);
  }
  log("epson-unknown", { machine: me.id });
  return empty(200);
}

async function epsonGet(env: Env, me: MachineRow): Promise<Response> {
  const machine = stub(env, me.id);
  // One still out was never confirmed: settled, not offered again.
  await machine.settleOut(SENT_UNCONFIRMED);
  // The next one, drawn before it is taken: a job that cannot be drawn
  // stays queued (or ends after EPSON_RENDER_TRIES), and the printer is
  // told nothing this time.
  for (let i = 0; i < 4; i++) {
    const tid = await machine.peek();
    if (!tid) return empty(200);
    const bitmap = await drawForEpson(env, tid);
    if (!bitmap) {
      // Ended by the failure limit: the next one, if any, may draw.
      const next = await machine.peek();
      if (next !== null && next !== tid) continue;
      return empty(200);
    }
    if (!(await machine.take(tid))) continue;
    return xml(printRequest(jobId(tid), bitmap));
  }
  return empty(200);
}

async function epsonSet(env: Env, me: MachineRow, responseFile: string): Promise<void> {
  const r = parseResponseFile(responseFile);
  const machine = stub(env, me.id);
  const out = await machine.out();
  if (r.rejected !== null) {
    // The whole print request refused; it holds the job out, if any.
    if (!out) return;
    const reason = cleanReason(`epson:${r.rejected}`);
    if (isTooBig(r.rejected)) await machine.drop(out, reason);
    else await machine.failed(out, reason);
    log("epson-rejected", { machine: me.id, transmission: out });
    return;
  }
  for (const j of r.jobs) {
    const tid = transmissionId(j.job);
    // Not out to this machine (settled already, or someone else's): ignored.
    if (!tid || tid !== out) continue;
    if (j.success) await machine.printed(tid, true);
    else await machine.failed(tid, cleanReason(`epson:${j.code || "failed"}`));
  }
}

async function journal(req: Request, env: Env, machineId: string): Promise<Response> {
  await ownMachine(req, env, machineId);
  const rows = await env.DB.prepare(
    `SELECT t.id, f.seq, s.name, f.sender_number AS number, h.handle, t.start, t.result, t.reason
     FROM transmissions t JOIN faxes f ON f.id = t.fax_id JOIN machines s ON s.id = f.sender
     LEFT JOIN handles h ON h.number = f.sender_number
     WHERE t.machine = ? ORDER BY t.created DESC LIMIT 100`,
  )
    .bind(machineId)
    .all<{
      id: string;
      seq: number;
      name: string;
      number: string;
      handle: string | null;
      start: number | null;
      result: string | null;
      reason: string | null;
    }>();
  return json({
    transmissions: rows.results.map((r) => ({
      id: r.id,
      ref: ref(r.seq),
      from: { name: r.name.toUpperCase(), number: mask(r.number), handle: r.handle },
      start: iso(r.start),
      result: r.result,
      // An Epson printer's job that went out but was never confirmed.
      ...(r.result === "OK" && r.reason === SENT_UNCONFIRMED ? { unconfirmed: true } : {}),
    })),
  });
}

// ---------------------------------------------------------------- push

// PUT /v1/machines/{id}/push {platform, token, environment}: the install's
// push token (docs/plans/2026-12-14-push.md). It replaces the machine's
// earlier one. A token is one install's, so if another machine held it, it
// moves to this one. `environment` is for iOS only, "sandbox" or
// "production" (the default).
async function putPush(req: Request, env: Env, machineId: string): Promise<Response> {
  await ownMachine(req, env, machineId);
  const b = await body(req);
  if (b.platform !== "ios" && b.platform !== "android") throw new HttpError(400, "bad-platform");
  const token = b.token;
  if (typeof token !== "string" || token.length < 1 || token.length > 4096 || /\s/.test(token)) {
    throw new HttpError(400, "bad-token");
  }
  let environment: string | null = null;
  if (b.platform === "ios") {
    environment = (b.environment ?? "production") as string;
    if (environment !== "sandbox" && environment !== "production") throw new HttpError(400, "bad-environment");
  } else if (b.environment !== undefined && b.environment !== null) {
    throw new HttpError(400, "bad-environment");
  }
  // The install's Live Activity push-to-start token
  // (docs/plans/2026-12-20-live-activities.md, decision 4), iOS only. Absent
  // or null: it has none now, and any kept before is forgotten.
  let startToken: string | null = null;
  if (b.startToken !== undefined && b.startToken !== null) {
    const s = b.startToken;
    if (b.platform !== "ios" || typeof s !== "string" || s.length < 1 || s.length > 4096 || /\s/.test(s)) {
      throw new HttpError(400, "bad-start-token");
    }
    startToken = s;
  }
  // The iOS app's NOTIFICATIONS switch. Absent: on, as before it existed.
  if (b.alerts !== undefined && (b.platform !== "ios" || typeof b.alerts !== "boolean")) {
    throw new HttpError(400, "bad-alerts");
  }
  const alerts = b.alerts === false ? 0 : 1;
  await env.DB.batch([
    env.DB.prepare("DELETE FROM push_tokens WHERE token = ? AND machine != ?").bind(token, machineId),
    env.DB.prepare(
      `INSERT INTO push_tokens (machine, platform, token, environment, start_token, alerts, updated) VALUES (?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT (machine) DO UPDATE SET platform = excluded.platform, token = excluded.token,
         environment = excluded.environment, start_token = excluded.start_token, alerts = excluded.alerts,
         updated = excluded.updated`,
    ).bind(machineId, b.platform, token, environment, startToken, alerts, Date.now()),
  ]);
  log("push-registered", { machine: machineId, platform: b.platform, liveActivity: startToken ? 1 : 0 });
  return empty(204);
}

// DELETE /v1/machines/{id}/push: the machine is leaving, or no longer wants
// push. 204 whether or not it had a token.
async function deletePush(req: Request, env: Env, machineId: string): Promise<Response> {
  await ownMachine(req, env, machineId);
  await env.DB.prepare("DELETE FROM push_tokens WHERE machine = ?").bind(machineId).run();
  log("push-removed", { machine: machineId });
  return empty(204);
}

// ---------------------------------------------------------------- e-readers

// A CrossPoint e-reader shows its machine's newest fax as its sleep screen
// (docs/plans/2026-12-13-crosspoint.md). The phone renders the page and
// uploads it; the reader's plugin downloads it each time it goes to sleep.
// The server keeps only the newest page, and only while a reader is set up.
//
// The reader pairs itself with CrossPoint's device-code sign-in
// (docs/plans/2026-12-13-reader-pairing.md): it starts a pairing, shows the
// user code as a QR of /r/<code>, and polls until the machine's phone
// approves the code. Then the poll answers its rd_ token, once.

// CrossPoint's download cap for a plugin event (src/util/PluginEvents.cpp).
const MAX_SCREEN_BYTES = 1024 * 1024;
export const screenKey = (machineId: string) => `screens/${machineId}.bmp`;

const PAIRING_MS = 10 * 60 * 1000;
const PAIRING_INTERVAL = 5;
// No 0, O, 1 or I: 32 characters, so a random byte's low five bits pick one
// evenly.
const USER_CODE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
const SITE_ORIGIN = "https://facsimile.fyi";

// A user code as typed or scanned: case, spaces and hyphens ignored. Null
// unless it is 8 characters of the alphabet.
function readUserCode(v: string): string | null {
  const s = v.replace(/[\s-]/g, "").toUpperCase();
  if (s.length !== 8) return null;
  for (const c of s) if (!USER_CODE_ALPHABET.includes(c)) return null;
  return s;
}

function pairCode(segment: string | undefined): string | null {
  try {
    return readUserCode(decodeURIComponent(segment ?? ""));
  } catch {
    return null;
  }
}

const showUserCode = (code: string) => `${code.slice(0, 4)}-${code.slice(4)}`;

function newUserCode(): string {
  return [...crypto.getRandomValues(new Uint8Array(8))].map((b) => USER_CODE_ALPHABET[b & 31]).join("");
}

// The placeholder a reader row holds between approval and the reader's poll.
// No token hashes to it, so it reads nothing.
const pendingHash = (deviceCodeHash: string) => `pairing:${deviceCodeHash}`;

// POST /v1/reader/pair: a reader starts pairing. No token: the reader has
// none yet. Each start deletes the pairings that have expired.
async function startPairing(env: Env): Promise<Response> {
  const now = Date.now();
  await env.DB.prepare("DELETE FROM reader_pairings WHERE expires <= ?").bind(now).run();
  const deviceCode = newToken("dc").slice(3);
  const deviceCodeHash = await sha256(deviceCode);
  for (let attempt = 0; ; attempt++) {
    const userCode = newUserCode();
    const r = await env.DB.prepare(
      `INSERT INTO reader_pairings (device_code_hash, user_code, created, expires) VALUES (?, ?, ?, ?)
       ON CONFLICT DO NOTHING`,
    )
      .bind(deviceCodeHash, userCode, now, now + PAIRING_MS)
      .run();
    if (r.meta.changes === 1) {
      log("reader-pairing-started", {});
      const shown = showUserCode(userCode);
      return json({
        device_code: deviceCode,
        user_code: shown,
        verification_uri: `${SITE_ORIGIN}/r/${shown}`,
        interval: PAIRING_INTERVAL,
        expires_in: PAIRING_MS / 1000,
      });
    }
    // A user code already in use: 32^8 makes a second clash unlikely.
    if (attempt >= 4) throw new HttpError(503, "busy");
  }
}

// POST /v1/reader/pair/poll {device_code}: OAuth's device-flow answers. The
// firmware ignores the status and reads `access_token` or `error`.
async function pollPairing(req: Request, env: Env): Promise<Response> {
  const b = await body(req);
  const expired = () => json({ error: "expired_token" }, 400);
  if (typeof b.device_code !== "string" || b.device_code.length === 0 || b.device_code.length > 128) return expired();
  const deviceCodeHash = await sha256(b.device_code);
  const p = await env.DB.prepare("SELECT machine, expires FROM reader_pairings WHERE device_code_hash = ?")
    .bind(deviceCodeHash)
    .first<{ machine: string | null; expires: number }>();
  if (!p) return expired();
  if (p.machine === null) {
    if (p.expires <= Date.now()) {
      await env.DB.prepare("DELETE FROM reader_pairings WHERE device_code_hash = ?").bind(deviceCodeHash).run();
      return expired();
    }
    return json({ error: "authorization_pending" }, 400);
  }
  // Approved: the token is made now and only its hash kept. The reader row
  // still holds this pairing's placeholder unless the reader was removed or
  // another pairing was approved since; then there is no token to give.
  const token = newToken("rd");
  const [swap] = await env.DB.batch([
    env.DB.prepare("UPDATE readers SET token_hash = ?, created = ? WHERE machine = ? AND token_hash = ?").bind(
      await hashToken(token),
      Date.now(),
      p.machine,
      pendingHash(deviceCodeHash),
    ),
    env.DB.prepare("DELETE FROM reader_pairings WHERE device_code_hash = ?").bind(deviceCodeHash),
  ]);
  if (swap?.meta.changes !== 1) return expired();
  log("reader-added", { machine: p.machine });
  return json({ access_token: token });
}

// POST /v1/machines/{id}/reader/pair {code}: the machine's phone approves a
// reader's code. Replaces any earlier reader at once; the page stays.
async function approvePairing(req: Request, env: Env, machineId: string): Promise<Response> {
  await ownMachine(req, env, machineId);
  const b = await body(req);
  if (typeof b.code !== "string") throw new HttpError(400, "bad-code");
  const code = readUserCode(b.code);
  if (code === null) throw new HttpError(404, "unknown-code");
  const p = await env.DB.prepare("SELECT device_code_hash, machine, expires FROM reader_pairings WHERE user_code = ?")
    .bind(code)
    .first<{ device_code_hash: string; machine: string | null; expires: number }>();
  // A code another machine approved is not this one's to take.
  if (!p || (p.machine !== null && p.machine !== machineId)) throw new HttpError(404, "unknown-code");
  if (p.expires <= Date.now()) throw new HttpError(410, "expired-code");
  await env.DB.batch([
    env.DB.prepare("UPDATE reader_pairings SET machine = ? WHERE device_code_hash = ?").bind(
      machineId,
      p.device_code_hash,
    ),
    env.DB.prepare(
      `INSERT INTO readers (machine, token_hash, created) VALUES (?, ?, ?)
       ON CONFLICT (machine) DO UPDATE SET token_hash = excluded.token_hash, created = excluded.created`,
    ).bind(machineId, pendingHash(p.device_code_hash), Date.now()),
  ]);
  log("reader-pairing-approved", { machine: machineId });
  return empty(204);
}

// DELETE /v1/machines/{id}/reader: forgets the reader and its page.
async function removeReader(req: Request, env: Env, machineId: string): Promise<Response> {
  await ownMachine(req, env, machineId);
  await env.DB.prepare("DELETE FROM readers WHERE machine = ?").bind(machineId).run();
  await env.CONTENT.delete(screenKey(machineId));
  log("reader-removed", { machine: machineId });
  return empty(204);
}

// PUT /v1/machines/{id}/reader/screen: the page the reader shows next, a BMP.
async function putScreen(req: Request, env: Env, machineId: string): Promise<Response> {
  await ownMachine(req, env, machineId);
  const has = await env.DB.prepare("SELECT 1 FROM readers WHERE machine = ?").bind(machineId).first();
  if (!has) throw new HttpError(404, "no-reader");
  const type = (req.headers.get("content-type") ?? "").split(";")[0]?.trim().toLowerCase() ?? "";
  if (type !== "image/bmp") throw new HttpError(415, "bad-type");
  if (Number(req.headers.get("content-length") ?? 0) > MAX_SCREEN_BYTES) throw new HttpError(413, "too-large");
  const data = new Uint8Array(await req.arrayBuffer());
  if (data.byteLength > MAX_SCREEN_BYTES) throw new HttpError(413, "too-large");
  if (data.byteLength < 26 || data[0] !== 0x42 || data[1] !== 0x4d) throw new HttpError(400, "bad-bmp");
  await env.CONTENT.put(screenKey(machineId), data, { httpMetadata: { contentType: "image/bmp" } });
  log("screen-stored", { machine: machineId, bytes: data.byteLength });
  return empty(204);
}

// The machine whose reader holds the request's token. 401 for anything else,
// which sends the plugin's catalog back to its sign-in screen.
async function requireReader(req: Request, env: Env): Promise<string> {
  const m = /^Bearer (rd_\S+)$/.exec(req.headers.get("authorization") ?? "");
  if (!m?.[1]) throw new HttpError(401, "unauthorized");
  const reader = await env.DB.prepare("SELECT machine FROM readers WHERE token_hash = ?")
    .bind(await hashToken(m[1]))
    .first<{ machine: string }>();
  if (!reader) throw new HttpError(401, "unauthorized");
  return reader.machine;
}

// GET /v1/reader/catalog: the plugin's catalog, one row for the newest page,
// none before the first. It exists so that the plugin has a sign-in screen;
// choosing the row downloads the page to /sleep.bmp.
async function readerCatalog(req: Request, env: Env): Promise<Response> {
  const machineId = await requireReader(req, env);
  const [machine, screen] = await Promise.all([
    env.DB.prepare("SELECT name FROM machines WHERE id = ?").bind(machineId).first<{ name: string }>(),
    env.CONTENT.head(screenKey(machineId)),
  ]);
  const items = screen ? [{ id: "newest", title: "NEWEST FAX", author: machine?.name ?? "" }] : [];
  return json({ items });
}

// GET /v1/reader/screen.bmp, with the reader's token: the newest page. 404
// before the first one, which leaves the reader's sleep image as it was.
async function getScreen(req: Request, env: Env): Promise<Response> {
  const machineId = await requireReader(req, env);
  const obj = await env.CONTENT.get(screenKey(machineId));
  if (!obj) throw new HttpError(404, "no-screen");
  return new Response(obj.body, {
    headers: {
      "content-type": "image/bmp",
      "content-length": String(obj.size),
      "cache-control": "no-store",
    },
  });
}

// ---------------------------------------------------------------- routing

type Handler = (req: Request, env: Env, args: string[], url: URL, ctx: ExecutionContext) => Promise<Response>;

const ROUTES: [string, RegExp, Handler][] = [
  ["POST", /^\/api\/v1\/verifications$/, (q, e) => requestCode(q, e)],
  ["POST", /^\/api\/v1\/machines$/, (q, e, _a, _u, c) => claim(q, e, c)],
  ["PATCH", /^\/api\/v1\/machines\/me$/, (q, e) => rename(q, e)],
  ["GET", /^\/api\/v1\/account$/, (q, e) => getAccount(q, e)],
  ["GET", /^\/api\/v1\/account\/machines$/, (q, e) => getAccountMachines(q, e)],
  ["POST", /^\/api\/v1\/account\/numbers$/, (q, e, _a, _u, c) => linkNumber(q, e, c)],
  ["DELETE", /^\/api\/v1\/account\/numbers\/([^/]+)$/, (q, e, [n]) => unlinkNumber(q, e, n as string)],
  ["PUT", /^\/api\/v1\/account\/default$/, (q, e) => setDefault(q, e)],
  ["PUT", /^\/api\/v1\/photos\/([^/]+)$/, (q, e, [id]) => putPhoto(q, e, id as string)],
  ["POST", /^\/api\/v1\/faxes$/, (q, e, _a, _u, c) => sendFax(q, e, c)],
  ["DELETE", /^\/api\/v1\/faxes\/([^/]+)$/, (q, e, [id]) => deleteFax(q, e, id as string)],
  ["GET", /^\/api\/v1\/faxes\/([^/]+)\/report$/, (q, e, [id]) => report(q, e, id as string)],
  ["GET", /^\/api\/v1\/faxes\/([^/]+)\/receipts$/, (q, e, [id]) => receipts(q, e, id as string)],
  ["GET", /^\/api\/v1\/faxes\/([^/]+)\/link$/, (q, e, [id]) => readLinked(q, e, id as string)],
  ["POST", /^\/api\/v1\/faxes\/([^/]+)\/link$/, (q, e, [id], _u, c) => claimLinked(q, e, id as string, c)],
  [
    "GET",
    /^\/api\/v1\/faxes\/([^/]+)\/link\/photos\/([0-9]{1,2})$/,
    (q, e, [id, n]) => linkedPhoto(q, e, id as string, Number(n)),
  ],
  ["GET", /^\/v1\/machines\/([^/]+)\/poll$/, (q, e, [id], u) => poll(q, e, id as string, u)],
  ["GET", /^\/v1\/machines\/([^/]+)\/journal$/, (q, e, [id]) => journal(q, e, id as string)],
  ["PUT", /^\/v1\/machines\/([^/]+)\/push$/, (q, e, [id]) => putPush(q, e, id as string)],
  ["DELETE", /^\/v1\/machines\/([^/]+)\/push$/, (q, e, [id]) => deletePush(q, e, id as string)],
  [
    "GET",
    /^\/v1\/transmissions\/([^/]+)\/photos\/([0-9]{1,2})$/,
    (q, e, [id, n]) => photo(q, e, id as string, Number(n)),
  ],
  ["POST", /^\/v1\/transmissions\/([^/]+)\/printed$/, (q, e, [id]) => confirm(q, e, id as string, "printed")],
  ["POST", /^\/v1\/transmissions\/([^/]+)\/failed$/, (q, e, [id]) => confirm(q, e, id as string, "failed")],
  ["POST", /^\/v1\/transmissions\/([^/]+)\/receipt$/, (q, e, [id]) => receipt(q, e, id as string)],
  ["POST", /^\/v1\/epson$/, (q, e) => epson(q, e)],
  ["POST", /^\/v1\/reader\/pair$/, (_q, e) => startPairing(e)],
  ["POST", /^\/v1\/reader\/pair\/poll$/, (q, e) => pollPairing(q, e)],
  ["POST", /^\/v1\/machines\/([^/]+)\/reader\/pair$/, (q, e, [id]) => approvePairing(q, e, id as string)],
  ["DELETE", /^\/v1\/machines\/([^/]+)\/reader$/, (q, e, [id]) => removeReader(q, e, id as string)],
  ["PUT", /^\/v1\/machines\/([^/]+)\/reader\/screen$/, (q, e, [id]) => putScreen(q, e, id as string)],
  ["GET", /^\/v1\/reader\/catalog$/, (q, e) => readerCatalog(q, e)],
  ["GET", /^\/v1\/reader\/screen\.bmp$/, (q, e) => getScreen(q, e)],
];

// The product site's pages (../site), which wrangler.jsonc sends here first.
// Everything else static is served without the Worker.
const PAGES = new Set(["/", "/privacy", "/terms", "/support", "/machines"]);
// A link to a person, /to/<handle>/<name> in any case. The handle is not read:
// the page is the same for every handle, known or not.
const PERSON = /^\/to\/[^/]+(?:\/([^/]*))?\/?$/i;
// An e-reader's pairing code, /r/<code> in any case, from the QR the reader
// shows. Not looked up either.
const PAIR = /^\/r\/([^/]*)\/?$/i;
// A fax in a message, /f/<id>#<secret>. Not looked up: the page's script asks
// for it with the secret, which a browser does not send.
const FAX = /^\/f\/[^/]+\/?$/i;
// The CrossPoint plugin's page; its files beside it are static.
const PLUGIN = /^\/crosspoint\/?$/;
const WELL_KNOWN: Record<string, unknown> = {
  "/.well-known/apple-app-site-association": APPLE_APP_SITE_ASSOCIATION,
  "/.well-known/assetlinks.json": ASSET_LINKS,
};

async function route(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const url = new URL(req.url);
  // Only the bare domain serves the product's pages and links;
  // print.facsimile.fyi does not.
  const site = !url.hostname.startsWith("print.");
  if (PAGES.has(url.pathname)) {
    if (!site) throw new HttpError(404, "not-found");
    const page = await env.ASSETS.fetch(req);
    if (url.pathname !== "/") return page;
    // The home page runs one script of its own, site/incoming.js, which plays
    // the receive sound with the first picture. _headers can't lift the site's
    // policy for "/" alone (its detach doesn't take on that path), so the
    // script and the sound are allowed here, from this origin only.
    const csp = page.headers.get("content-security-policy");
    if (!csp) return page;
    const home = new Response(page.body, page);
    home.headers.set("content-security-policy", `${csp}; script-src 'self'; media-src 'self'`);
    return home;
  }
  const known = WELL_KNOWN[url.pathname];
  const person = PERSON.exec(url.pathname);
  const pair = PAIR.exec(url.pathname);
  const plugin = PLUGIN.test(url.pathname);
  const message = FAX.test(url.pathname);
  if (known !== undefined || person || pair || plugin || message) {
    if (!site) throw new HttpError(404, "not-found");
    if (req.method !== "GET" && req.method !== "HEAD") throw new HttpError(405, "method-not-allowed");
    if (known !== undefined) return wellKnown(known);
    if (person) return personPage(linkName(person[1]));
    if (pair) return readerPairPage(pairCode(pair[1]));
    if (message) return messageFaxPage();
    return pluginPage();
  }
  let pathMatched = false;
  for (const [method, re, handler] of ROUTES) {
    const m = re.exec(url.pathname);
    if (!m) continue;
    pathMatched = true;
    if (req.method === method) return handler(req, env, m.slice(1), url, ctx);
  }
  throw new HttpError(pathMatched ? 405 : 404, pathMatched ? "method-not-allowed" : "not-found");
}

export default {
  async fetch(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    try {
      return await route(req, env, ctx);
    } catch (e) {
      if (e instanceof HttpError) return json({ error: e.code }, e.status);
      log("error", { name: e instanceof Error ? e.name : "unknown" });
      return json({ error: "internal" }, 500);
    }
  },
  async scheduled(_controller: ScheduledController, env: Env): Promise<void> {
    await expireHeld(env);
  },
} satisfies ExportedHandler<Env>;
