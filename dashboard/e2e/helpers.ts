import { randomUUID } from "node:crypto";
import { expect, type APIRequestContext, type BrowserContext, type Page } from "@playwright/test";
import { MOCK_URL } from "../playwright.config";
import { MAYA } from "./fixtures";

export { KARIM, MAYA } from "./fixtures";

export const PASSWORD = "blinder-test";

/** Restore the mock server's seed data (and stop any demo activity). `lite`: lite-mode config;
 *  `scenes: false`: no fake Claude scene when the Live page watches an account. */
export async function resetMock(
  request: APIRequestContext,
  options: { lite?: boolean; cloud?: boolean; scenes?: boolean; familySeenMs?: number } = {},
) {
  const res = await request.post(`${MOCK_URL}/__test/reset`, {
    data: {
      live: false,
      lite: options.lite === true,
      cloud: options.cloud === true,
      scenes: options.scenes !== false,
      familySeenMs: options.familySeenMs,
    },
  });
  expect(res.ok()).toBeTruthy();
}

/** Push one WebSocket message to every connected dashboard. */
export async function emit(request: APIRequestContext, message: Record<string, unknown>) {
  const res = await request.post(`${MOCK_URL}/__test/emit`, { data: message });
  expect(res.ok()).toBeTruthy();
  return (await res.json()) as { sockets: number };
}

export async function mockState(request: APIRequestContext) {
  const res = await request.get(`${MOCK_URL}/__test/state`);
  return (await res.json()) as {
    sockets: number;
    feedbackPosts: number;
    feedback: number;
    frames: string[];
    passwordResets: number;
    watches: (string | null)[];
    tokenRooms: (string | null)[];
    familyTokens: string[];
    hlsRequests: string[];
  };
}

/** Choose what the console shows with the account picker ("All accounts" or an account's label). */
export async function pickAccount(page: Page, label: string | RegExp) {
  const picker = page.getByRole("combobox", { name: "Account" });
  // Options load from /api/accounts; wait for the one we want.
  await expect(picker.locator("option", { hasText: label })).toHaveCount(1);
  const value = await picker.locator("option", { hasText: label }).getAttribute("value");
  await picker.selectOption(value ?? "");
}

/** Sign in without the form (the login flow itself has its own test). */
export async function signIn(context: BrowserContext) {
  await context.addCookies([
    {
      name: "blinder_session",
      value: "mock-admin-session",
      domain: "localhost",
      path: "/",
      httpOnly: true,
      sameSite: "Lax",
    },
  ]);
}

/** Sign in to the family website without the form (the mock's family member looks after Maya). */
export async function signInFamily(context: BrowserContext) {
  await context.addCookies([
    {
      name: "blinder_family",
      value: "mock-family-session",
      domain: "localhost",
      path: "/",
      httpOnly: true,
      sameSite: "Lax",
    },
  ]);
}

/** Wait until the dashboard's live-update socket is open. */
export async function waitForSocket(page: Page) {
  await expect(page.locator('[data-testid="ws-state"][data-state="open"]').first()).toBeAttached();
}

export function makeFrame(overrides: Record<string, unknown> = {}) {
  const id = randomUUID();
  const now = Date.now();
  return {
    id,
    user_id: MAYA.id,
    session_id: "s-test",
    captured_at: new Date(now).toISOString(),
    expires_at: new Date(now + 600_000).toISOString(),
    image_url: `/api/frames/${id}/image`,
    ocr_text: "BOULANGERIE",
    ocr_confidence: 0.91,
    ocr_lines: [{ text: "BOULANGERIE", confidence: 0.91, box: [0.2, 0.1, 0.8, 0.2] }],
    objects: [{ label: "door", confidence: 0.88, box: [0.3, 0.2, 0.6, 0.95] }],
    sharpness: 222,
    brightness: 0.5,
    novelty: 0.6,
    enhanced: false,
    faces_blurred: 0,
    ready: true,
    ...overrides,
  };
}

/** Hand the Live page a phone's `detections` packet, as LiveKit would (test hook, no LiveKit). */
export async function injectDetections(page: Page, identity: string, packet: Record<string, unknown>) {
  await page.waitForFunction(() => Boolean(window.__blinderTest));
  await page.evaluate(([id, p]) => window.__blinderTest!.detections(id as string, p), [
    identity,
    packet,
  ] as const);
}
