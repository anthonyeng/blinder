import { expect, test } from "@playwright/test";
import { safeNextPath } from "../src/lib/safe-next";
import { PASSWORD, resetMock, signIn } from "./helpers";

test.beforeEach(async ({ request }) => {
  await resetMock(request);
});

test("a signed-out visit is sent to /login and comes back after signing in", async ({ page }) => {
  await page.goto("/timeline");
  await expect(page).toHaveURL(/\/login\?next=%2Ftimeline/);
  await expect(page.getByRole("heading", { name: "Sign in to Blinder" })).toBeVisible();

  // Sent here by a team page: the team password form shows straight away.
  await page.getByLabel("Team password").fill("wrong-password");
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await expect(page.locator("#login-error")).toHaveText("That password is not right.");

  await page.getByLabel("Team password").fill(PASSWORD);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await expect(page).toHaveURL(/\/timeline$/);
  await expect(page.getByRole("heading", { name: "Timeline", level: 1 })).toBeVisible();
});

test("signing out returns to the login page", async ({ page }) => {
  await page.goto("/login");
  // The plain sign-in page is for families (email + password); the team has its own link.
  await expect(page.getByLabel("Email")).toBeVisible();
  await page.getByRole("button", { name: "Blinder team sign-in" }).click();
  await page.getByLabel("Team password").fill(PASSWORD);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await expect(page).toHaveURL(/localhost:\d+\/$/);
  await page.getByRole("button", { name: "Sign out" }).first().click();
  await expect(page).toHaveURL(/\/login$/);
  await page.goto("/questions");
  await expect(page).toHaveURL(/\/login\?next=%2Fquestions/);
});

test("?next= only ever leads to a page of this site", () => {
  const origin = "http://localhost:3000";
  expect(safeNextPath("/timeline", origin)).toBe("/timeline");
  expect(safeNextPath("/home?tab=plan#alerts", origin)).toBe("/home?tab=plan#alerts");
  expect(safeNextPath("/%5Cevil.example", origin)).toBe("/%5Cevil.example"); // still a path here
  for (const bad of [
    null,
    "",
    "timeline",
    "//evil.example",
    "/\\evil.example", // browsers read a backslash as "/": //evil.example
    "\\/evil.example",
    "/\t/evil.example", // browsers drop tabs and newlines: //evil.example
    "/\n/evil.example",
    "/\u0000x",
    "https://evil.example",
    "javascript:alert(1)",
  ]) {
    expect(safeNextPath(bad, origin), String(bad)).toBeNull();
  }
});

test("a signed-in visit to /login?next=/\\evil.example stays on this site", async ({ context, page }) => {
  const elsewhere: string[] = [];
  await context.route(
    (url) => url.hostname.endsWith("evil.example"),
    (route) => {
      elsewhere.push(route.request().url());
      return route.abort();
    },
  );
  await signIn(context);
  // The page redirects a signed-in user at once, on load: the open redirect needed no click.
  await page.goto(`/login?next=${encodeURIComponent("/\\evil.example")}`);
  await expect(page).toHaveURL(/localhost:\d+\/$/);
  await expect(page.getByRole("heading", { name: "Dashboard", level: 1 })).toBeVisible();
  expect(elsewhere).toEqual([]);
});
