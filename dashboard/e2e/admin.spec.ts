import { expect, test, type APIRequestContext } from "@playwright/test";
import { MOCK_URL } from "../playwright.config";
import { KARIM, MAYA, PASSWORD, resetMock, signIn } from "./helpers";

async function adminState(request: APIRequestContext) {
  const res = await request.get(`${MOCK_URL}/__test/admin`);
  return (await res.json()) as {
    flags: { key: string; user_id: string | null; enabled: boolean }[];
    audit: { action: string; target_email: string | null; details: Record<string, unknown> }[];
    users: string[];
  };
}

test.beforeEach(async ({ request }) => {
  await resetMock(request);
});

test("the admin area needs the team sign-in and comes back to /admin", async ({ page }) => {
  await page.goto("/admin");
  await expect(page).toHaveURL(/\/login\?next=%2Fadmin/);
  await page.getByLabel("Team password").fill(PASSWORD);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await expect(page).toHaveURL(/\/admin$/);
  await expect(page.getByRole("heading", { name: "Overview", level: 1 })).toBeVisible();
});

test.describe("signed in", () => {
  test.beforeEach(async ({ context }) => {
    await signIn(context);
  });

  test("the overview shows families, people, plans, demo revenue and live phones", async ({ page }) => {
    await page.goto("/admin");
    await expect(page.getByTestId("tile-families")).toContainText("1");
    await expect(page.getByTestId("tile-people")).toContainText("2");
    await expect(page.getByTestId("tile-trials")).toContainText("1");
    await expect(page.getByTestId("tile-median")).toContainText("1.12 s");
    await expect(page.getByTestId("demo-revenue")).toContainText("$9.99");
    await expect(page.getByTestId("demo-revenue")).toContainText("Demo, never charged");
    await expect(page.getByTestId("phones-live")).toContainText("Maya");
    await expect(page.getByRole("table", { name: "Sign-ups per day" })).toBeAttached();
    // The console links here, and the admin area links back.
    await page.getByRole("link", { name: "Team console" }).first().click();
    await expect(page).toHaveURL(/localhost:\d+\/$/);
    await expect(page.getByRole("link", { name: "Admin" }).first()).toBeVisible();
  });

  test("users: search, open a person, extend and end the trial, all in the audit log", async ({
    page,
    request,
  }) => {
    await page.goto("/admin/users");
    await expect(page.getByTestId("user-row")).toHaveCount(3);
    await page.getByLabel("Search by email or name").fill("maya");
    await page.getByRole("button", { name: "Search" }).click();
    await expect(page.getByTestId("user-row")).toHaveCount(1);
    await page.getByRole("link", { name: "Maya" }).click();

    await expect(page).toHaveURL(new RegExp(`/admin/users/${MAYA.id}$`));
    await expect(page.getByRole("heading", { name: "Maya", level: 1 })).toBeVisible();
    await expect(page.getByTestId("plan-panel")).toContainText("Trial");
    await expect(page.getByRole("region", { name: "Care links" })).toContainText("Nadia");
    await expect(page.getByTestId("devices")).toContainText("Maya's iPhone");

    const before = await page.getByTestId("trial-ends").textContent();
    await page.getByRole("button", { name: "Trial +7 days" }).click();
    await expect(page.getByTestId("trial-ends")).not.toHaveText(before ?? "");
    await expect(page.getByTestId("user-audit")).toContainText("Extended the trial");

    await page.getByRole("button", { name: "End trial now" }).click();
    const dialog = page.getByRole("dialog");
    await expect(dialog).toContainText("The phone stops answering at once");
    await dialog.getByRole("button", { name: "End trial now" }).click();
    await expect(page.getByTestId("plan-panel")).toContainText("Ended");
    await expect(page.getByTestId("user-audit")).toContainText("Ended the trial");

    const actions = (await adminState(request)).audit.map((a) => a.action);
    expect(actions).toEqual(["plan.end_trial", "plan.extend_trial"]);
  });

  test("a new password is shown once; deleting needs the email typed out", async ({ page, request }) => {
    await page.goto(`/admin/users/${MAYA.id}`);
    await page.getByRole("button", { name: "Reset password" }).click();
    let dialog = page.getByRole("dialog");
    await dialog.getByRole("button", { name: "Make a new password" }).click();
    await expect(dialog.getByTestId("new-password")).toHaveText("abcd-efgh-jkmn");
    await expect(dialog).toContainText("1 phone was signed out");
    await dialog.getByRole("button", { name: "Done" }).click();
    await expect(dialog).toBeHidden();

    await page.getByRole("button", { name: "Delete account and data" }).click();
    dialog = page.getByRole("dialog");
    const confirm = dialog.getByRole("button", { name: "Delete everything" });
    await expect(confirm).toBeDisabled();
    await dialog.getByLabel(`Type ${MAYA.email} to confirm`).fill("maya@example");
    await expect(confirm).toBeDisabled();
    await dialog.getByLabel(`Type ${MAYA.email} to confirm`).fill(MAYA.email);
    await confirm.click();
    await expect(page).toHaveURL(/\/admin\/users$/);
    await expect(page.getByTestId("user-row")).toHaveCount(2);

    const state = await adminState(request);
    expect(state.users).not.toContain(MAYA.id);
    expect(state.audit[0]).toMatchObject({ action: "account.delete", target_email: MAYA.email });
    // The password never reaches the audit log.
    expect(JSON.stringify(state.audit)).not.toContain("abcd-efgh-jkmn");
  });

  test("feature switches: forced off for everyone, allowed for one account, with history", async ({
    page,
    request,
  }) => {
    await page.goto("/admin/features");
    const depth = page.getByTestId("features-everyone").getByTestId("feature-depth");
    await expect(depth).toHaveAttribute("data-state", "default");
    await depth.getByText("Forced off").click();
    await expect(depth).toHaveAttribute("data-state", "off");
    await expect(page.getByTestId("features-history")).toContainText(
      "Depth (distances): default → forced off",
    );

    await page.goto(`/admin/users/${KARIM.id}`);
    const karimDepth = page.getByTestId("account-features").getByTestId("feature-depth");
    await expect(karimDepth).toContainText("everyone: forced off");
    await karimDepth.getByText("Allowed").click();
    await expect(karimDepth).toHaveAttribute("data-state", "allowed");

    await page.goto("/admin/features");
    await expect(page.getByTestId("features-accounts")).toContainText("Karim");
    const flags = (await adminState(request)).flags;
    expect(flags).toEqual(
      expect.arrayContaining([
        expect.objectContaining({ key: "depth", user_id: null, enabled: false }),
        expect.objectContaining({ key: "depth", user_id: KARIM.id, enabled: true }),
      ]),
    );
    await page.getByRole("button", { name: /Remove override/ }).click();
    await expect(page.getByTestId("features-accounts")).toContainText("No account has its own switch");
  });

  test("AI cost warns at 80 % of the ElevenLabs allowance; health lists every service", async ({ page }) => {
    await page.goto("/admin/costs");
    await expect(page.getByTestId("spend-month")).toContainText("$2.41");
    await expect(page.getByTestId("elevenlabs-panel")).toContainText("8,600");
    await expect(page.getByTestId("elevenlabs-panel")).toContainText("Over 80 %");
    await expect(page.getByRole("meter", { name: "ElevenLabs characters used this month" })).toHaveAttribute(
      "aria-valuenow",
      "8600",
    );
    await expect(page.getByTestId("usage-row").first()).toContainText("Claude · Answers");
    await expect(page.getByTestId("api-ready")).toContainText("Ready");
    await expect(page.getByTestId("service-row")).toHaveCount(4);
    await expect(page.getByTestId("services-panel")).toContainText("Down");
  });

  test("the audit log lists changes newest first and filters by action", async ({ page }) => {
    await page.goto(`/admin/users/${MAYA.id}`);
    await page.getByRole("button", { name: "Trial +30 days" }).click();
    await expect(page.getByTestId("user-audit")).toContainText("Extended the trial");
    await page.getByRole("button", { name: "Sign out all phones" }).click();
    await page.getByRole("dialog").getByRole("button", { name: "Sign out all phones" }).click();
    await expect(page.getByTestId("user-audit")).toContainText("Signed out every phone");

    await page.goto("/admin/audit");
    await expect(page.getByTestId("audit-row")).toHaveCount(2);
    await expect(page.getByTestId("audit-row").first()).toHaveAttribute("data-action", "account.signout_all");
    await page.getByLabel("Action").selectOption("plan.");
    await expect(page.getByTestId("audit-row")).toHaveCount(1);
    await expect(page.getByTestId("audit-row")).toContainText("30 days");
  });
});
