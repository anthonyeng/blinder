import { expect, test, type Page } from "@playwright/test";
import { mockState, resetMock, signIn } from "./helpers";

test.beforeEach(async ({ request }) => {
  await resetMock(request);
});

async function answerEverything(page: Page) {
  for (const group of ["usefulness", "speed", "clarity", "trust"]) {
    await page.getByTestId(`rating-${group}`).getByText("4", { exact: true }).click();
  }
  await page.getByText("Yes", { exact: true }).click();
  await page.getByLabel("Participant code (optional)").fill("P07");
  await page.getByLabel("Anything else? (optional)").fill("Reading the door numbers helped.");
}

test("the form refuses to send without consent, then sends with it", async ({ page, request }) => {
  await page.goto("/feedback");
  await expect(page.getByRole("heading", { name: "Tell us how Blinder worked for you" })).toBeVisible();
  await answerEverything(page);
  const before = (await mockState(request)).feedbackPosts;

  await page.getByRole("button", { name: "Send my answers" }).click();
  await expect(page.locator("#consent-error")).toContainText("Please tick the agreement box first");
  await expect(page.getByTestId("consent")).toBeFocused();
  expect((await mockState(request)).feedbackPosts).toBe(before); // nothing reached the server

  await page.getByTestId("consent").check();
  await page.getByRole("button", { name: "Send my answers" }).click();
  await expect(page.getByRole("heading", { name: "Thank you" })).toBeVisible();
  const after = await mockState(request);
  expect(after.feedbackPosts).toBe(before + 1);
  expect(after.feedback).toBe(4);
});

test("the form asks for every rating before sending", async ({ page }) => {
  await page.goto("/feedback");
  await page.getByTestId("consent").check();
  await page.getByRole("button", { name: "Send my answers" }).click();
  await expect(page.getByText("Please answer all four rating questions.")).toBeVisible();
});

test("the Arabic form is right-to-left", async ({ page }) => {
  await page.goto("/feedback");
  await page.getByText("العربية").click();
  const root = page.getByTestId("feedback-root");
  await expect(root).toHaveAttribute("dir", "rtl");
  await expect(root).toHaveAttribute("lang", "ar");
  await expect(page.getByRole("heading", { level: 1 })).toHaveText("أخبرنا كيف كانت تجربتك مع بليندر");
  await expect(page.getByRole("button", { name: "أرسل إجاباتي" })).toBeVisible();

  // French keeps left-to-right, and ?lang= links open the right language.
  await page.goto("/feedback?lang=fr");
  await expect(root).toHaveAttribute("dir", "ltr");
  await expect(page.getByRole("button", { name: "Envoyer mes réponses" })).toBeVisible();
});

test("feedback results summarise the answers for the team", async ({ page, context }) => {
  await signIn(context);
  await page.goto("/feedback/results");
  await expect(page.getByRole("heading", { name: "Participant feedback" })).toBeVisible();
  await expect(page.getByText("forms received")).toBeVisible();
  await expect(page.getByText("67%")).toBeVisible();
  await expect(page.getByText("«الصوت كان واضحًا لكن أريد إجابات أقصر.»")).toBeVisible();
});
