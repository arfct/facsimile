import { execFileSync } from "node:child_process";
import { cloudflareTest, readD1Migrations } from "@cloudflare/vitest-plugin";
import { defineConfig } from "vitest/config";

export default defineConfig(async () => {
  const migrations = await readD1Migrations("migrations");
  // The Worker's static files, as wrangler builds them before dev and deploy.
  execFileSync("node", ["scripts/assemble-site.mjs"], { stdio: "inherit" });
  return {
    plugins: [
      cloudflareTest({
        wrangler: { configPath: "./wrangler.jsonc" },
        miniflare: {
          bindings: {
            TEST_MIGRATIONS: migrations,
            // Tests never reach Twilio or Telnyx: their secrets are blank whatever
            // .dev.vars holds, and the dev code is what the claims send.
            VERIFY_DEV_CODE: "000000",
            // Numbers are on in tests; test/phone-disabled.test.ts turns them off.
            ENABLE_PHONE: "true",
            TWILIO_ACCOUNT_SID: "",
            TWILIO_AUTH_TOKEN: "",
            TWILIO_VERIFY_SERVICE_SID: "",
            TWILIO_FROM: "",
            TELNYX_API_KEY: "",
            TELNYX_VERIFY_PROFILE_ID: "",
            CODE_KEY: "",
            // The review account; in production, the REVIEW_ADDRESS secret.
            REVIEW_ADDRESS: "review@example.com",
          },
        },
      }),
    ],
    test: { setupFiles: ["./test/apply-migrations.ts"] },
  };
});
