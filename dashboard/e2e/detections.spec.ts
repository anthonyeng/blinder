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
