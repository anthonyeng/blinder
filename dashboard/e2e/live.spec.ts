import { expect, test } from "@playwright/test";
import {
  emit,
  KARIM,
  makeFrame,
  MAYA,
  mockState,
  pickAccount,
  resetMock,
  signIn,
  waitForSocket,
} from "./helpers";

test.beforeEach(async ({ request, context }) => {
  await resetMock(request);
  await signIn(context);
});

test("the dashboard shows status pushed over the WebSocket", async ({ page, request }) => {
  await page.goto("/");
  await waitForSocket(page);

  const phone = page.getByTestId("status-phone");
  await expect(phone).toContainText("Connected");
  await expect(phone).toContainText("phone-7f3a");
  await expect(phone).toContainText("Maya · maya@example.com");
  await expect(page.getByTestId("status-camera")).toContainText("30");
  await expect(page.getByTestId("status-memory")).toContainText("14");

  // A new status message replaces the old one without a reload.
  await emit(request, {
    type: "status",
    mode: "full",
    phones: [],
    pipeline: { received_fps: 0, kept_fps: 0, kept_last_minute: 0, lag: { ocr: 7, objects: 0, embed: 0 } },
    storage: {
      frames: 3,
      oldest_at: new Date(Date.now() - 120_000).toISOString(),
      newest_at: new Date().toISOString(),
    },
    retention_seconds: 600,
    last_cleanup: null,
    // The server names its heartbeats like this (API.md says ocr/objects/embed); both must work.
    workers: {
      ingest: new Date().toISOString(),
      "worker-ocr": new Date().toISOString(),
      "worker-objects": new Date().toISOString(),
      "worker-embed": new Date().toISOString(),
      cleanup: new Date().toISOString(),
    },
  });
  await expect(phone).toContainText("Not connected");
  const pipeline = page.getByTestId("status-pipeline");
  await expect(pipeline).toContainText("Lag 7");
  for (const w of ["ingest", "ocr", "objects", "embed", "cleanup"]) {
    await expect(pipeline.getByRole("listitem").filter({ hasText: new RegExp(`^${w} ✓$`) })).toHaveCount(1);
  }
  await expect(page.getByTestId("status-memory")).toContainText("not yet");
});

test("the live page lists recent frames, alerts and answers, and reacts to new alerts", async ({
  page,
  request,
}) => {
  await page.goto("/live");
  await waitForSocket(page);
  await expect(
    page.getByTestId("recent-frames").getByRole("button", { name: /Open frame from/ }),
  ).toHaveCount(12);
  await expect(page.getByTestId("alerts").getByText("Door ahead")).toHaveCount(2);
  await expect(page.getByTestId("recent-questions")).toContainText("What did that sign say?");

  await emit(request, {
    type: "alert",
    alert: {
      id: "a-new",
      user_id: MAYA.id,
      kind: "door",
      confidence: 0.91,
      box: [0.4, 0.1, 0.6, 0.9],
      at: new Date().toISOString(),
    },
  });
  await expect(page.getByTestId("alerts").getByText("Door ahead")).toHaveCount(3);
  await expect(page.getByTestId("alerts")).toContainText("91%");
});

test("the status panel follows the account picker", async ({ page }) => {
  await page.goto("/");
  await waitForSocket(page);
  const phone = page.getByTestId("status-phone");
  await expect(phone).toContainText("phone-7f3a");

  await pickAccount(page, "Karim (Apple ID, email hidden)");
  await expect(phone).toContainText("Not connected");
  await expect(phone).toContainText("No phone streaming");
  await expect(page.getByTestId("alerts").getByText("Door ahead")).toHaveCount(1);

  await pickAccount(page, "Maya · maya@example.com");
  await expect(phone).toContainText("Connected");
  await expect(phone).toContainText("phone-7f3a");
});

test("the ask box needs an account, then asks about that account's camera", async ({ page }) => {
  await page.goto("/live");
  const input = page.getByRole("textbox", { name: "Question", exact: true });
  await expect(input).toBeDisabled();
  await expect(page.getByText("Pick an account at the top first")).toBeVisible();

  await pickAccount(page, "Maya · maya@example.com");
  await expect(input).toBeEnabled();
  await expect(page.getByText("Searches the camera of")).toContainText(MAYA.email);
});

test("a test question streams its answer as NDJSON", async ({ page }) => {
  await page.goto("/live");
  await pickAccount(page, "Maya · maya@example.com");
  await page.getByRole("textbox", { name: "Question", exact: true }).fill("What did that sign say?");
  await page.getByRole("button", { name: "Ask", exact: true }).click();
  const result = page.getByTestId("ask-result");
  await expect(result).toContainText("The sign on the left says “Pharmacie”.");
  await expect(result).toContainText("Below it: “Open 8 to 20”.");
  await expect(result).toContainText("Sonnet 5.5");
  await expect(result).toContainText("total 1.00 s");

  await page.getByRole("textbox", { name: "Question", exact: true }).fill("Did I pass a bakery?");
  await page.getByRole("button", { name: "Ask", exact: true }).click();
  await expect(result).toContainText("I'm not sure. I didn't see that clearly.");
  await expect(result).toContainText("not sure · no model call");
});

test("live video explains when the video server is unavailable", async ({ page, request }) => {
  await page.goto("/live");
  // The mock has no LiveKit, so the token request fails; the backup player (LL-HLS) has nothing
  // either, and the panel says so.
  await expect(page.getByTestId("live-video")).toContainText("Live video unavailable");
  await expect(page.getByRole("button", { name: "Retry now" })).toBeVisible();
  // With every account shown, the token asked for is the streaming phone's own room (Maya's).
  expect((await mockState(request)).tokenRooms).toContain(MAYA.id);
});

test("the live video asks for the chosen account's room only", async ({ page, request }) => {
  await page.goto("/live");
  await waitForSocket(page);
  await pickAccount(page, "Karim (Apple ID, email hidden)");
  await expect.poll(async () => (await mockState(request)).tokenRooms.at(-1)).toBe(KARIM.id);
  await pickAccount(page, "Maya · maya@example.com");
  await expect.poll(async () => (await mockState(request)).tokenRooms.at(-1)).toBe(MAYA.id);
  // Never a token without an account (the server would refuse it: one room per account).
  expect((await mockState(request)).tokenRooms).not.toContain(null);
});

test("lite mode shows the newest uploaded frame instead of a video", async ({ page, request }) => {
  await resetMock(request, { lite: true });
  await page.goto("/live");
  await waitForSocket(page);

  const view = page.getByTestId("latest-frame");
  await expect(view).toContainText("LITE MODE");
  await expect(page.getByTestId("live-video")).toHaveCount(0);

  // A newly kept frame replaces the picture at once.
  const frame = makeFrame({ captured_at: "2026-10-21T12:34:56.000Z" });
  await emit(request, {
    type: "frame.kept",
    frame: { id: frame.id, user_id: MAYA.id, captured_at: frame.captured_at, image_url: frame.image_url },
  });
  await expect(view.getByRole("img")).toHaveAttribute("alt", /Newest frame from the phone/);
  await expect(view).toContainText("faces blurred");
});

test("lite mode shows only the chosen account's newest frame", async ({ page, request }) => {
  await resetMock(request, { lite: true });
  await page.goto("/live");
  await waitForSocket(page);
  await pickAccount(page, "Karim (Apple ID, email hidden)");
  const img = page.getByTestId("latest-frame").locator("img");

  // frame.ready makes the mock store both frames, so their images load.
  const karims = makeFrame({ user_id: KARIM.id });
  const mayas = makeFrame({ user_id: MAYA.id });
  for (const f of [karims, mayas]) await emit(request, { type: "frame.ready", frame: f });
  const kept = (f: ReturnType<typeof makeFrame>) => ({
    type: "frame.kept",
    frame: { id: f.id, user_id: f.user_id, captured_at: f.captured_at, image_url: f.image_url },
  });

  await emit(request, kept(karims));
  await expect(img).toHaveAttribute("src", new RegExp(karims.id));

  // Maya's phone keeps a frame: Karim's view stays on his own.
  await emit(request, kept(mayas));
  await page.waitForTimeout(500);
  await expect(img).toHaveAttribute("src", new RegExp(karims.id));
});
