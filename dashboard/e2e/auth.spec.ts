import { expect, test } from "@playwright/test";
import { PASSWORD, resetMock } from "./helpers";

test.beforeEach(async ({ request }) => {
  await resetMock(request);
});

test("a signed-out visit is sent to /login and comes back after signing in", async ({ page }) => {
  await page.goto("/timeline");
  await expect(page).toHaveURL(/\/login\?next=%2Ftimeline/);
  await expect(page.getByRole("heading", { name: "Sign in" })).toBeVisible();

  await page.getByLabel("Dashboard password").fill("wrong-password");
  await page.getByRole("button", { name: "Sign in" }).click();
  await expect(page.locator("#login-error")).toHaveText("That password is not right.");

  await page.getByLabel("Dashboard password").fill(PASSWORD);
  await page.getByRole("button", { name: "Sign in" }).click();
  await expect(page).toHaveURL(/\/timeline$/);
  await expect(page.getByRole("heading", { name: "Timeline", level: 1 })).toBeVisible();
});

test("signing out returns to the login page", async ({ page }) => {
  await page.goto("/login");
  await page.getByLabel("Dashboard password").fill(PASSWORD);
  await page.getByRole("button", { name: "Sign in" }).click();
  await expect(page).toHaveURL(/localhost:\d+\/$/);
  await page.getByRole("button", { name: "Sign out" }).first().click();
  await expect(page).toHaveURL(/\/login$/);
  await page.goto("/questions");
  await expect(page).toHaveURL(/\/login\?next=%2Fquestions/);
});
