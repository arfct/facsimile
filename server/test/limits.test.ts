import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { SMS_DELIVERIES } from "../src/delivery";
import { canText } from "../src/destinations";
import { clientNetwork, DAY_MS, HOUR_MS, type Limit, reserve } from "../src/limits";

const limit = (key: string, max: number, windowMs = HOUR_MS): Limit => ({ by: key, key, max, windowMs });
const rows = async (key: string) =>
  (
    await env.DB.prepare("SELECT COUNT(*) AS n FROM verification_requests WHERE key = ?")
      .bind(key)
      .first<{ n: number }>()
  )?.n;

describe("reserve", () => {
  it("counts against every limit or none", async () => {
    expect(await reserve(env.DB, [limit("a", 2), limit("b", 1)])).toBeNull();
    expect(await reserve(env.DB, [limit("a", 2), limit("b", 1)])).toBe("b");
    expect([await rows("a"), await rows("b")]).toEqual([1, 1]);
  });

  it("gives the last place to one of many at once", async () => {
    const results = await Promise.all(Array.from({ length: 8 }, () => reserve(env.DB, [limit("race", 3)])));
    expect(results.filter((r) => r === null)).toHaveLength(3);
  });

  it("keeps day rows a day and the rest an hour", async () => {
    const now = Date.now();
    const both = [limit("hourly", 1), limit("day:x", 2, DAY_MS)];
    expect(await reserve(env.DB, both, now)).toBeNull();
    expect(await reserve(env.DB, both, now + HOUR_MS)).toBeNull();
    expect([await rows("hourly"), await rows("day:x")]).toEqual([1, 2]);
    expect(await reserve(env.DB, both, now + 2 * HOUR_MS)).toBe("day:x");
    expect(await reserve(env.DB, both, now + DAY_MS)).toBeNull();
  });

  it("a limit of 0 stops everything", async () => {
    expect(await reserve(env.DB, [limit("none", 0)])).toBe("none");
  });
});

describe("clientNetwork", () => {
  it("counts an IPv6 /64 as one client and leaves IPv4 alone", () => {
    expect(clientNetwork("203.0.113.9")).toBe("203.0.113.9");
    const same = ["2001:db8:1:2::1", "2001:0DB8:0001:0002:ffff:1:2:3", "2001:db8:1:2:0:0:0:9"];
    expect(new Set(same.map(clientNetwork))).toEqual(new Set(["2001:db8:1:2::/64"]));
    expect(clientNetwork("2001:db8::1")).toBe("2001:db8:0:0::/64");
    expect(clientNetwork("::1")).toBe("0:0:0:0::/64");
  });
});

describe("canText", () => {
  const california = "+14155550142";
  const canada = "+16045550142";
  const puertoRico = "+17875550142";
  const australia = "+61412345678";
  const japan = "+819012345678";

  it("lets each way of texting reach its own countries", () => {
    const all = [california, canada, puertoRico, australia, japan];
    for (const twilio of ["twilio-verify", "twilio-messaging"] as const) {
      expect(all.filter((n) => canText(n, twilio))).toEqual([california, canada, puertoRico]);
    }
    expect(all.filter((n) => canText(n, "telnyx-verify"))).toEqual([california, australia, japan]);
  });

  it("refuses everything else on all of them", () => {
    for (const no of [
      "+442071838750", // the UK
      "+18765550142", // Jamaica
      "+18095550142", // the Dominican Republic
      "+19005550142", // premium
      "+18005550142", // toll-free
      "+61212345678", // an Australian landline
      "+81312345678", // a Japanese landline
      "+614123456789",
      "+1415555014",
      "+11155550142",
    ]) {
      for (const d of SMS_DELIVERIES) expect(canText(no, d), `${no} ${d}`).toBe(false);
    }
  });
});
