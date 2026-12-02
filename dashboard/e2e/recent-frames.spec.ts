import { expect, test } from "@playwright/test";
import { emit, makeFrame, MAYA, resetMock, signIn, waitForSocket } from "./helpers";

test.beforeEach(async ({ request, context }) => {
  await resetMock(request);
  await signIn(context);
});

test("a frame kept before the first page arrives does not hide that page", async ({ page, request }) => {
  // Hold GET /api/frames until a live frame.kept event has arrived (a busy server, a slow network).
  let release!: () => void;
  const held = new Promise<void>((resolve) => (release = resolve));
  let fetched: string[] = [];
  await page.route(/\/api\/frames\?limit=12/, async (route) => {
    await held;
    const response = await route.fetch();
    const body = (await response.json()) as { items: { id: string }[] };
    fetched = body.items.map((f) => f.id);
    await route.fulfill({ response, json: body });
  });

  await page.goto("/live");
  await waitForSocket(page);
  const strip = page.getByTestId("recent-frames");
  const fresh = makeFrame({ ocr_text: "LIVE FIRST" });
  await emit(request, {
    type: "frame.kept",
    frame: { id: fresh.id, user_id: MAYA.id, captured_at: fresh.captured_at, image_url: fresh.image_url },
  });
  await expect(strip.getByText("processing…")).toHaveCount(1);

  release();
  // The newest (still processing) frame first, then the 11 newest of the page: 12 in all.
  await expect(strip.getByRole("button", { name: /Open frame from/ })).toHaveCount(11);
  await expect(strip.getByRole("listitem")).toHaveCount(12);
  expect(fetched).toHaveLength(12);

  await emit(request, { type: "frame.ready", frame: fresh });
  await expect(strip.getByText("processing…")).toHaveCount(0);
  await expect(strip.getByRole("button", { name: /Open frame from/ })).toHaveCount(12);
  await expect(strip.getByRole("listitem").first()).toContainText("LIVE FIRST");

  // Deletions apply to both: the live frame and one from the page go.
  await emit(request, { type: "frames.deleted", ids: [fresh.id, fetched[0]], count: 2 });
  await expect(strip.getByText("LIVE FIRST")).toHaveCount(0);
  await expect(strip.getByRole("listitem")).toHaveCount(11);
});
