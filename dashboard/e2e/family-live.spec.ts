import { expect, test } from "@playwright/test";
import { MAYA, mockState, resetMock, signIn, signInFamily } from "./helpers";

// The family home's live view (docs/STREAMING.md, "One room per person"). The mock's family
// member looks after Maya; the mock has no LiveKit, so the stage explains it can't connect.

test.beforeEach(async ({ request }) => {
  await resetMock(request);
});

test("the family home shows the person's live view and asks only for their room", async ({
  page,
  context,
  request,
}) => {
  await signInFamily(context);
  await page.goto("/home");
  const live = page.getByTestId("family-live");
  await expect(live.getByRole("heading", { name: "Live from Maya's iPhone" })).toBeVisible();
  await expect(live).toContainText("only Maya's family on Sighter and the Sighter team can watch");
  // No LiveKit in the mock: the token request fails, the backup player has nothing either.
  await expect(page.getByTestId("family-live-video")).toContainText("Live video unavailable");
  await expect(live.getByRole("button", { name: "Retry now" })).toBeVisible();
  await expect(live.getByRole("region", { name: "What the phone sees" })).toContainText(
    "Shown here while Maya's iPhone is streaming.",
  );
  await expect(page.getByTestId("family-scene")).toContainText("What's around");
  const state = await mockState(request);
  expect(state.familyTokens.length).toBeGreaterThan(0);
  expect(new Set(state.familyTokens)).toEqual(new Set([MAYA.id]));
  expect(state.tokenRooms).toEqual([]); // never the team's token route
});

test("the team login does not open the family home, nor the family login the console", async ({
  page,
  context,
  request,
}) => {
  await signIn(context); // the team (admin) cookie only
  await page.goto("/home");
  await expect(page).toHaveURL(/\/login/);
  expect((await mockState(request)).familyTokens).toEqual([]);

  await page.close(); // the login page may still be redirecting
  await context.clearCookies();
  await signInFamily(context);
  const console = await context.newPage();
  await console.goto("/live");
  await expect(console).toHaveURL(/\/login/);
  expect((await mockState(request)).tokenRooms).toEqual([]);
});
