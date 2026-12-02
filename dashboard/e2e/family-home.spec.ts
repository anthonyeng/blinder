import { expect, test } from "@playwright/test";
import { MOCK_URL } from "../playwright.config";
import { resetMock, signInFamily } from "./helpers";

// The family pages' small things (the 12-02 page check): the phone line, one possessive, plain
// words for a bad email address, Cancel on the survey edit, and the 404 page's way back.

test("the phone line says 'connected' only while the phone was seen in the last 2 minutes", async ({
  page,
  context,
  request,
}) => {
  await resetMock(request);
  await signInFamily(context);
  await page.goto("/home");
  const line = page.getByTestId("person-phone-line");
  await expect(line).toContainText("iPhone connected");
  await expect(line).toContainText("Last seen just now");

  // Seen 17 hours ago, and no fresh status report: no "connected", only when it was last seen.
  await resetMock(request, { familySeenMs: 17 * 3600_000 });
  await request.post(`${MOCK_URL}/__test/family-panel/reset`, { data: { phone: "none" } });
  await page.reload();
  await expect(line).toContainText("Last seen 17 hours ago");
  await expect(line).not.toContainText("connected");
});

test("one possessive spelling on the family home", async ({ page, context, request }) => {
  await resetMock(request);
  await request.post(`${MOCK_URL}/__test/family-panel/reset`, { data: {} });
  await signInFamily(context);
  await page.goto("/home");
  await expect(page.getByTestId("family-live")).toContainText("Live from Maya’s iPhone");
  const text = await page.locator("main").innerText();
  expect(text).not.toMatch(/Maya's/); // the straight apostrophe is gone
});

test("the survey edit has a Cancel that restores the summary without saving", async ({
  page,
  context,
  request,
}) => {
  await resetMock(request);
  await signInFamily(context);
  await page.goto("/home");
  const card = page.getByRole("button", { name: "Edit", exact: true });
  await card.click();
  const cancel = page.getByRole("button", { name: "Cancel", exact: true });
  await expect(cancel).toBeVisible();
  await cancel.click();
  await expect(cancel).toHaveCount(0);
  await expect(page.getByRole("button", { name: "Edit", exact: true })).toBeVisible();
});

test("a bad email address reads as plain words on /login and /signup", async ({ page }) => {
  await page.goto("/login");
  await page.getByPlaceholder("Email").fill("georges@localhost");
  await page.getByPlaceholder("Password").fill("family-pass-1");
  await page.getByRole("button", { name: "Sign in" }).click();
  await expect(page.getByText("Enter a valid email address.")).toBeVisible();
  await expect(page.getByText(/Value error/)).toHaveCount(0);

  await page.goto("/signup");
  await page.getByLabel("Your name").fill("Nadia");
  await page.getByLabel("Email").fill("nadia@localhost");
  await page.getByRole("textbox", { name: "Password" }).fill("family-pass-1");
  await page.getByRole("button", { name: "Continue" }).click();
  await expect(page.getByText("Enter a valid email address.")).toBeVisible();
  await expect(page.getByText(/Value error/)).toHaveCount(0);
});

test("the 404 page offers the family home and the team dashboard", async ({ page }) => {
  await page.goto("/no-such-page");
  await expect(page.getByRole("heading", { name: "Page not found" })).toBeVisible();
  await expect(page.getByRole("link", { name: "Family home" })).toHaveAttribute("href", "/home");
  await expect(page.getByRole("link", { name: "Team dashboard" })).toHaveAttribute("href", "/");
  await expect(page.getByText("Blinder dashboard")).toHaveCount(0);
});
