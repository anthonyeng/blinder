import { expect, test, type Page } from "@playwright/test";
import { emit, KARIM, MAYA, mockState, pickAccount, resetMock, signIn, waitForSocket } from "./helpers";

test.beforeEach(async ({ request, context }) => {
  await resetMock(request);
  await signIn(context);
});

function row(page: Page, id: string) {
  return page.locator(`[data-testid="account-row"][data-account-id="${id}"]`);
}

test("the accounts page lists every account with its sign-in, phones and counts", async ({ page }) => {
  await page.goto("/accounts");
  await expect(page.getByRole("heading", { name: "Accounts", level: 1 })).toBeVisible();
  await expect(page.getByTestId("account-row")).toHaveCount(2);

  const maya = row(page, MAYA.id);
  await expect(maya).toContainText(MAYA.email);
  await expect(maya).toContainText("Maya");
  await expect(maya.getByRole("list", { name: "Sign-in methods" })).toContainText("Apple");
  await expect(maya.getByRole("list", { name: "Sign-in methods" })).toContainText("Email");
  await expect(maya).toContainText("free");
  await expect(maya).toContainText("Active");
  // 10 of the 14 seeded frames and 4 of the 7 questions are Maya's.
  await expect(maya.getByRole("cell").nth(6)).toHaveText("10");
  await expect(maya.getByRole("cell").nth(7)).toHaveText("4");

  const karim = row(page, KARIM.id);
  await expect(karim).toContainText("Apple ID, email hidden");
  await expect(karim).toContainText("Karim");
  await expect(karim.getByRole("list", { name: "Sign-in methods" })).not.toContainText("Email");

  // The nav item replaced phone pairing.
  await expect(page.getByRole("link", { name: "Accounts" }).first()).toHaveAttribute("aria-current", "page");
  await expect(page.getByRole("link", { name: "Pair phone" })).toHaveCount(0);
});

test("resetting a password needs 8 characters and signs out the account's phones", async ({
  page,
  request,
}) => {
  await page.goto("/accounts");
  const maya = row(page, MAYA.id);
  await expect(maya.getByRole("cell").nth(5)).toHaveText("1"); // one phone signed in

  await maya.getByRole("button", { name: `Reset password for ${MAYA.email}` }).click();
  const dialog = page.getByRole("dialog");
  await expect(dialog).toContainText(`Reset the password for ${MAYA.email}`);
  await expect(dialog).toContainText("signs out every phone");
  const input = dialog.getByLabel("New password");
  await expect(input).toBeFocused();

  await input.fill("short");
  await dialog.getByRole("button", { name: "Save new password" }).click();
  await expect(dialog.getByRole("alert")).toHaveText("Use at least 8 characters.");
  await expect(input).toHaveAttribute("aria-invalid", "true");
  expect((await mockState(request)).passwordResets).toBe(0);

  await input.fill("a-new-password-2026");
  await dialog.getByRole("button", { name: "Save new password" }).click();
  await expect(dialog).toHaveCount(0);
  await expect(page.getByTestId("accounts-announcement")).toContainText("New password saved");
  await expect(maya.getByRole("cell").nth(5)).toHaveText("0");
  expect((await mockState(request)).passwordResets).toBe(1);
});

test("an Apple account without an email explains why it has no password", async ({ page }) => {
  await page.goto("/accounts");
  await row(page, KARIM.id)
    .getByRole("button", { name: /Reset password for Apple ID, email hidden/ })
    .click();
  const dialog = page.getByRole("dialog");
  await expect(dialog).toContainText("No password for this account");
  await expect(dialog.getByLabel("New password")).toHaveCount(0);
});

test("signing out every phone, then disabling and enabling an account", async ({ page }) => {
  await page.goto("/accounts");
  const karim = row(page, KARIM.id);
  await expect(karim.getByRole("cell").nth(5)).toHaveText("1");

  await karim.getByRole("button", { name: /^Sign out phones for/ }).click();
  await page.getByRole("dialog").getByRole("button", { name: "Sign out phones" }).click();
  await expect(page.getByRole("dialog")).toHaveCount(0);
  await expect(karim.getByRole("cell").nth(5)).toHaveText("0");

  await karim.getByRole("button", { name: /^Disable for/ }).click();
  const dialog = page.getByRole("dialog");
  await expect(dialog).toContainText("nobody can sign in to it");
  await dialog.getByRole("button", { name: "Disable account" }).click();
  await expect(karim).toContainText("Disabled");
  // The picker marks it too.
  await expect(
    page.getByRole("combobox", { name: "Account" }).locator("option", { hasText: "(disabled)" }),
  ).toHaveCount(1);

  await karim.getByRole("button", { name: /^Enable for/ }).click();
  await expect(karim).toContainText("Active");
  await expect(karim.getByRole("button", { name: /^Disable for/ })).toBeVisible();
});

test("deleting an account needs the email typed out and removes its data", async ({ page }) => {
  await page.goto("/timeline");
  await waitForSocket(page);
  await expect(page.getByTestId("frame-row")).toHaveCount(14);

  await page.goto("/accounts");
  const maya = row(page, MAYA.id);
  await maya.getByRole("button", { name: `Delete for ${MAYA.email}` }).click();
  const dialog = page.getByRole("dialog");
  await expect(dialog).toContainText(`Delete ${MAYA.email}?`);
  await expect(dialog).toContainText("10 frames");
  await expect(dialog).toContainText("4 questions");
  const confirm = dialog.getByRole("button", { name: "Delete account" });
  await expect(confirm).toBeDisabled();
  await dialog.getByLabel(/Type .* to confirm/).fill("maya@example");
  await expect(confirm).toBeDisabled();
  await dialog.getByLabel(/Type .* to confirm/).fill(MAYA.email.toUpperCase());
  await expect(confirm).toBeEnabled();
  await confirm.click();

  await expect(dialog).toHaveCount(0);
  await expect(page.getByTestId("account-row")).toHaveCount(1);
  await expect(page.getByTestId("accounts-announcement")).toContainText(`Deleted ${MAYA.email}`);
  // Focus lands on the list, not lost on the page.
  await expect(page.getByRole("region", { name: "Accounts list" })).toBeFocused();

  // Everything Maya's phone stored is gone; Karim's 4 frames stay.
  await page.goto("/timeline");
  await expect(page.getByTestId("frame-row")).toHaveCount(4);
});

test("an account without an email is deleted by typing delete", async ({ page }) => {
  await page.goto("/accounts");
  await row(page, KARIM.id)
    .getByRole("button", { name: /^Delete for Apple ID, email hidden/ })
    .click();
  const dialog = page.getByRole("dialog");
  await dialog.getByLabel("Type delete to confirm").fill("delete");
  await dialog.getByRole("button", { name: "Delete account" }).click();
  await expect(page.getByTestId("account-row")).toHaveCount(1);
  await expect(row(page, KARIM.id)).toHaveCount(0);
});

test("the account picker filters the timeline and questions, and is remembered", async ({ page }) => {
  await page.goto("/timeline");
  await expect(page.getByTestId("frame-row")).toHaveCount(14);

  await pickAccount(page, "Karim (Apple ID, email hidden)");
  await expect(page.getByTestId("frame-row")).toHaveCount(4);

  await page.getByRole("link", { name: "Questions" }).first().click();
  await expect(page.getByRole("heading", { name: "Questions", level: 1 })).toBeVisible();
  await expect(page.getByTestId("question-row")).toHaveCount(3);
  await expect(page.getByTestId("question-row").first()).toContainText("Qu'est-ce qu'il y a devant moi ?");

  // Remembered across a reload.
  await page.reload();
  await expect(page.getByRole("combobox", { name: "Account" })).toHaveValue(KARIM.id);
  await expect(page.getByTestId("question-row")).toHaveCount(3);

  await pickAccount(page, "All accounts");
  await expect(page.getByTestId("question-row")).toHaveCount(7);
});

test("live events for another account do not appear in a filtered list", async ({ page, request }) => {
  await page.goto("/questions");
  await waitForSocket(page);
  await pickAccount(page, "Karim (Apple ID, email hidden)");
  await expect(page.getByTestId("question-row")).toHaveCount(3);

  const question = (id: string, userId: string, text: string) => ({
    type: "question",
    question: {
      id,
      user_id: userId,
      asked_at: new Date().toISOString(),
      language: "en",
      question: text,
      answer: "I'm not sure. I didn't see that clearly.",
      intent: "find",
      frame_ids: [],
      frames: [],
      confidence: 0.2,
      said_not_sure: true,
      model_used: null,
      latency_ms: { total: 60 },
      client_timing: null,
      safety_hits: 0,
      error: null,
    },
  });
  await emit(request, question("q-maya", MAYA.id, "Is there a piano?"));
  await emit(request, question("q-karim", KARIM.id, "Is there an elephant?"));
  await expect(page.getByTestId("question-row")).toHaveCount(4);
  await expect(page.getByTestId("question-row").first()).toContainText("Is there an elephant?");
  await expect(page.getByText("Is there a piano?")).toHaveCount(0);
});

test("View shows the account on the Live page", async ({ page }) => {
  await page.goto("/accounts");
  await row(page, MAYA.id)
    .getByRole("button", { name: `View ${MAYA.email} in the console` })
    .click();
  await expect(page).toHaveURL(/\/live$/);
  await expect(page.getByRole("combobox", { name: "Account" })).toHaveValue(MAYA.id);
  // The status numbers live on the Dashboard overview; the chosen account follows there.
  await page.getByRole("link", { name: "Dashboard", exact: true }).first().click();
  await expect(page.getByTestId("status-phone")).toContainText("phone-7f3a");
});
