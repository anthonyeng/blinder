import { expect, test } from "@playwright/test";
import {
  injectDetections,
  KARIM,
  MAYA,
  mockState,
  pickAccount,
  resetMock,
  signIn,
  waitForSocket,
} from "./helpers";

// Maya's phone in the mock's status (LiveKit identity phone-<device_id>).
const MAYAS_PHONE = "phone-7f3a";

const PACKET = {
  t: Date.now(),
  lang: "en",
  items: [
    { id: "chair", conf: 0.82, box: [0.1, 0.5, 0.4, 0.9], src: "yolo" },
    { id: "stairs", conf: 0.31, box: [0.33, 0.66, 0.66, 1.0], src: "clip" },
  ],
};

test.beforeEach(async ({ request, context }) => {
  await resetMock(request);
  await signIn(context);
});

test("the shown phone's detections are drawn over the video and listed, then fade", async ({ page }) => {
  await page.goto("/live");
  await waitForSocket(page);
  await pickAccount(page, "Maya · maya@example.com");
  const overlay = page.getByTestId("detections-overlay");
  const list = page.getByRole("region", { name: "Detected now" });
  await expect(list).toContainText("Nothing detected right now");

  // Another phone's packet is not this account's: nothing drawn.
  await injectDetections(page, "phone-someone-else", PACKET);
  await page.waitForTimeout(300);
  await expect(overlay).toHaveAttribute("data-boxes", "0");

  await injectDetections(page, MAYAS_PHONE, PACKET);
  await expect(overlay).toHaveAttribute("data-boxes", "2");
  await expect(overlay).toHaveAttribute("data-labels", "chair 82%|stairs 31%");
  const rows = page.getByTestId("detected-now").getByRole("listitem");
  await expect(rows).toHaveCount(2);
  await expect(rows.nth(0)).toContainText("chair");
  await expect(rows.nth(0)).toContainText("left");
  await expect(rows.nth(0)).toContainText("82%");
  await expect(rows.nth(1)).toContainText("stairs");
  await expect(rows.nth(1)).toContainText("ahead");

  // Names follow the chosen language (shared/vocabulary.json).
  await page.getByLabel("Item names in FR").check({ force: true });
  await expect(overlay).toHaveAttribute("data-labels", "chaise 82%|escalier 31%");
  await expect(rows.nth(0)).toContainText("chaise");

  // Without new packets the boxes fade out after about a second and the list empties.
  await expect(overlay).toHaveAttribute("data-boxes", "0", { timeout: 5000 });
  await expect(list).toContainText("Nothing detected right now", { timeout: 5000 });
});

test("a box glides to its new position between packets instead of jumping", async ({ page }) => {
  await page.goto("/live");
  await waitForSocket(page);
  await pickAccount(page, "Maya · maya@example.com");
  const overlay = page.getByTestId("detections-overlay");
  const chairAt = (x: number) => ({
    t: Date.now(),
    lang: "en",
    items: [{ id: "chair", conf: 0.8, box: [x, 0.5, x + 0.2, 0.9], src: "yolo" }],
  });

  await injectDetections(page, MAYAS_PHONE, chairAt(0.1));
  await expect(overlay).toHaveAttribute("data-first-x", "0.100");

  // The same chair, moved a little (packets come every 200 ms): the drawn box passes through
  // positions in between.
  await injectDetections(page, MAYAS_PHONE, chairAt(0.25));
  const seen = await page.evaluate(async () => {
    const canvas = document.querySelector<HTMLCanvasElement>('[data-testid="detections-overlay"]')!;
    const xs: number[] = [];
    const end = performance.now() + 400;
    while (performance.now() < end) {
      await new Promise(requestAnimationFrame);
      xs.push(Number(canvas.dataset.firstX));
    }
    return xs;
  });
  expect(seen.some((x) => x > 0.115 && x < 0.235)).toBe(true);
  expect(seen.every((x, i) => i === 0 || x >= seen[i - 1] - 1e-9)).toBe(true); // never goes back
  await expect(overlay).toHaveAttribute("data-first-x", "0.250");
  await expect(overlay).toHaveAttribute("data-boxes", "1"); // followed, not a second chair
});

test("the Live page watches the chosen account and shows Claude's scene", async ({ page, request }) => {
  await page.goto("/live");
  await waitForSocket(page);
  const card = page.getByTestId("scene-card");
  await expect(card).toContainText("Pick an account at the top");

  await pickAccount(page, "Maya · maya@example.com");
  await expect(card).toContainText("A door ahead, a chair on your left.");
  await expect(card.getByRole("list", { name: "Items Claude saw" })).toContainText("door · ahead");
  await expect(card.getByRole("list", { name: "Items Claude saw" })).toContainText("poster · right");
  await expect(card).toContainText("Haiku 5.5");
  expect((await mockState(request)).watches).toContain(MAYA.id);

  // Leaving the Live page stops watching.
  await page.getByRole("link", { name: "Timeline" }).first().click();
  await expect(page.getByRole("heading", { name: "Timeline", level: 1 })).toBeVisible();
  await expect.poll(async () => (await mockState(request)).watches.at(-1)).toBeNull();
});

test("without a scene the card explains when Claude looks", async ({ page, request }) => {
  await resetMock(request, { scenes: false });
  await page.goto("/live");
  await waitForSocket(page);
  await pickAccount(page, "Karim (Apple ID, email hidden)");
  await expect.poll(async () => (await mockState(request)).watches.at(-1)).toBe(KARIM.id);
  await expect(page.getByTestId("scene-card")).toContainText("needs ANTHROPIC_API_KEY on the server");
});
