/// <reference types="vite/types/importMeta.d.ts" />
import { describe, expect, it } from "vitest";
import { articleBytes, MAX_BYTES, sanitize } from "../src/sanitize";

// docs/fixtures/forward: what the apps build when a fax is forwarded or sent
// again under a cover. Their tests check that they build it; this one that
// the filter leaves it as it is.
interface Fixture {
  about: string;
  expected: { html?: string; photos?: unknown[]; error?: string };
}

const fixtures = import.meta.glob<Fixture>("../../docs/fixtures/forward/*.json", { eager: true, import: "default" });

describe("the apps' forwarded payloads", () => {
  it("has the fixtures", () => expect(Object.keys(fixtures).length).toBeGreaterThan(10));

  for (const [path, { expected }] of Object.entries(fixtures)) {
    const html = expected.html;
    if (html === undefined) continue;
    it(path.split("/").pop() ?? path, async () => {
      expect(await sanitize(html, expected.photos?.length ?? 0)).toBe(html);
      expect(Math.max(...articleBytes(html))).toBeLessThanOrEqual(MAX_BYTES);
    });
  }
});
