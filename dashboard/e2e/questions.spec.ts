import { expect, test } from "@playwright/test";
import { emit, resetMock, signIn, waitForSocket } from "./helpers";

test.beforeEach(async ({ request, context }) => {
  await resetMock(request);
  await signIn(context);
});

test("question history shows not-sure answers, confidence and latency", async ({ page }) => {
  await page.goto("/questions");
  const rows = page.getByTestId("question-row");
  await expect(rows).toHaveCount(7);
  await expect(page.getByTestId("not-sure-badge")).toHaveCount(2);

  const first = rows.first();
  await expect(first).toContainText("What did that sign say?");
  await expect(first).toContainText("82%");
  await expect(first).toContainText("1.24 s"); // first audio
  await expect(first).toContainText("1.55 s"); // end of speech to first audio, measured on the phone

  // A frame that the retention job already deleted is shown as such.
  await expect(rows.nth(6)).toContainText("deleted");
});

test("a question opens with its per-step timing", async ({ page }) => {
  await page.goto("/questions");
  await page.getByRole("button", { name: /Did I pass a bakery\?/ }).click();
  const sheet = page.getByRole("dialog");
  await expect(sheet).toContainText("Time per step");
  await expect(sheet).toContainText("did not call the model");
  await expect(sheet.getByTestId("not-sure-badge")).toBeVisible();
});

test("new questions arrive live", async ({ page, request }) => {
  await page.goto("/questions");
  await waitForSocket(page);
  await expect(page.getByTestId("question-row")).toHaveCount(7);
  await emit(request, {
    type: "question",
    question: {
      id: "q-live",
      asked_at: new Date().toISOString(),
      language: "fr",
      question: "Que dit le panneau ?",
      answer: "Je ne suis pas certain. Je ne l'ai pas vu clairement.",
      intent: "read",
      frame_ids: [],
      frames: [],
      confidence: 0.2,
      said_not_sure: true,
      model_used: null,
      latency_ms: { parse: 2, embed: 35, search: 12, total: 60 },
      client_timing: null,
      safety_hits: 0,
      error: null,
    },
  });
  await expect(page.getByTestId("question-row")).toHaveCount(8);
  await expect(page.getByTestId("question-row").first()).toContainText("Que dit le panneau ?");
  await expect(page.getByTestId("not-sure-badge")).toHaveCount(3);
});
