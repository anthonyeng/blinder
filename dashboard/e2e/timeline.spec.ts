import { expect, test } from "@playwright/test";
import { emit, makeFrame, mockState, resetMock, signIn, waitForSocket } from "./helpers";

test.beforeEach(async ({ request, context }) => {
  await resetMock(request);
  await signIn(context);
});

test("the timeline loads frames and follows frame.ready and frames.deleted", async ({ page, request }) => {
  await page.goto("/timeline");
  await waitForSocket(page);
  const rows = page.getByTestId("frame-row");
  await expect(rows).toHaveCount(14);
  await expect(rows.first()).toContainText("PHARMACIE");

  // A frame kept by the server, then finished by the workers.
  const frame = makeFrame();
  await emit(request, {
    type: "frame.kept",
    frame: { id: frame.id, captured_at: frame.captured_at, image_url: frame.image_url },
  });
  await expect(page.getByTestId("pending-frame-row")).toHaveCount(1);
  await emit(request, { type: "frame.ready", frame });
  await expect(page.getByTestId("pending-frame-row")).toHaveCount(0);
  await expect(rows).toHaveCount(15);
  await expect(rows.first()).toContainText("BOULANGERIE");
  await expect(rows.first()).toContainText("Deleted in");

  // The cleanup job deletes old frames: they leave the page.
  const ids = (await mockState(request)).frames.slice(-3);
  await emit(request, { type: "frames.deleted", ids, count: 3 });
  await expect(rows).toHaveCount(12);
  for (const id of ids) await expect(page.locator(`[data-frame-id="${id}"]`)).toHaveCount(0);
});

test("searching OCR text filters the timeline", async ({ page }) => {
  await page.goto("/timeline");
  await expect(page.getByTestId("frame-row")).toHaveCount(14);
  await page.getByRole("searchbox", { name: "Search the text read in frames" }).fill("room 204");
  await expect(page.getByTestId("frame-row")).toHaveCount(2);
  await expect(page.getByTestId("frame-row").first()).toContainText("Room 204");
  await page.getByRole("button", { name: "Clear search" }).click();
  await expect(page.getByTestId("frame-row")).toHaveCount(14);
});

test("a frame opens with its OCR lines and objects", async ({ page }) => {
  await page.goto("/timeline");
  await page
    .getByRole("button", { name: /Open frame from .*PHARMACIE/ })
    .first()
    .click();
  const dialog = page.getByRole("dialog");
  await expect(dialog).toBeVisible();
  await expect(dialog.getByRole("img", { name: /Camera frame captured/ })).toBeVisible();
  await expect(dialog).toContainText("“PHARMACIE”");
  await expect(dialog).toContainText("door");
  await expect(dialog).toContainText("Faces blurred");
  await page.keyboard.press("Escape");
  await expect(dialog).toHaveCount(0);
});
