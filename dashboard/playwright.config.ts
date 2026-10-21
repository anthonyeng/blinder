import { defineConfig, devices } from "@playwright/test";

// The dashboard runs against e2e/mock-api.ts (docs/API.md routes + WebSocket), never the real server.
export const MOCK_PORT = Number(process.env.MOCK_PORT ?? 8787);
export const APP_PORT = Number(process.env.APP_PORT ?? 3417);
export const MOCK_URL = `http://localhost:${MOCK_PORT}`;

// CI installs Playwright's own Chromium. Locally the installed Google Chrome is used
// (the browser download is blocked on some networks); PW_CHANNEL overrides either way.
const channel = process.env.PW_CHANNEL ?? (process.env.CI ? undefined : "chrome");

export default defineConfig({
  testDir: "./e2e",
  timeout: 45_000,
  expect: { timeout: 10_000 },
  // One mock server holds shared state, so tests run one at a time.
  workers: 1,
  fullyParallel: false,
  forbidOnly: Boolean(process.env.CI),
  retries: process.env.CI ? 1 : 0,
  reporter: process.env.CI ? [["list"], ["html", { open: "never" }]] : "list",
  use: {
    baseURL: `http://localhost:${APP_PORT}`,
    trace: "retain-on-failure",
    screenshot: "only-on-failure",
  },
  projects: [{ name: "chrome", use: { ...devices["Desktop Chrome"], channel } }],
  webServer: [
    {
      command: "npx tsx e2e/mock-api.ts",
      url: `${MOCK_URL}/healthz`,
      reuseExistingServer: !process.env.CI,
      env: { MOCK_PORT: String(MOCK_PORT) },
    },
    {
      command: `npx next dev --port ${APP_PORT}`,
      url: `http://localhost:${APP_PORT}/login`,
      reuseExistingServer: !process.env.CI,
      timeout: 180_000,
      env: { NEXT_PUBLIC_API_URL: MOCK_URL },
    },
  ],
});
