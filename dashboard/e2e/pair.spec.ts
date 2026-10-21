import { expect, test } from "@playwright/test";
import { resetMock, signIn } from "./helpers";

test.beforeEach(async ({ request, context }) => {
  await resetMock(request);
  await signIn(context);
});

test("the pair page shows a QR code and a 6-digit code", async ({ page }) => {
  await page.goto("/pair");
  await page.getByRole("button", { name: "Generate pairing code" }).click();
  const qr = page.getByTestId("pair-qr").locator("svg");
  await expect(qr).toBeVisible();
  // qrcode.react draws the modules as one <path>; a real code has many segments.
  expect(((await qr.locator("path").last().getAttribute("d")) ?? "").length).toBeGreaterThan(200);
  await expect(page.getByTestId("pair-code")).toHaveText(/^\d{6}$/);
  await expect(page.getByText(/Expires in \d:\d\d/)).toBeVisible();
  await expect(page.getByText("http://192.168.1.20:8000", { exact: true })).toBeVisible();
});

test("a paired device can be revoked after confirming", async ({ page }) => {
  await page.goto("/pair");
  const devices = page.getByTestId("devices");
  await expect(devices).toContainText("Team iPhone 16");
  await devices.getByRole("button", { name: "Revoke" }).click();
  const dialog = page.getByRole("dialog");
  await expect(dialog).toContainText("Revoke Team iPhone 16?");
  await dialog.getByRole("button", { name: "Revoke device" }).click();
  await expect(devices).toContainText("Revoked");
  await expect(devices.getByRole("button", { name: "Revoke" })).toHaveCount(0);
});
