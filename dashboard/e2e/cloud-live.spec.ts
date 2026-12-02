import { expect, test } from "@playwright/test";
import { MAYA, mockState, resetMock, signIn, signInFamily, waitForSocket } from "./helpers";

// Cloud mode with LiveKit Cloud (docs/API.md, `"stream": "livekit+http"`): the website joins the
// LiveKit room named in the token at the token's URL; there is no LL-HLS output, so no backup
// player and no replay. The mock's stand-in LiveKit is a closed port: the stage can only show
// its normal "connecting" and "unavailable" states, and must never ask for an HLS file.

test.beforeEach(async ({ request }) => {
  await resetMock(request, { cloud: true });
});

test("team /live in cloud mode: live video (not the latest frame), no backup player", async ({
  page,
  context,
  request,
}) => {
  await signIn(context);
  await page.goto("/live");
  await waitForSocket(page);
  const stage = page.getByTestId("live-video");
  await expect(stage).toBeVisible();
  await expect(page.getByTestId("latest-frame")).toHaveCount(0);
  await expect(stage).toContainText("Live video unavailable", { timeout: 20_000 });
  await expect(stage).not.toContainText("Backup player");
  await expect(page.getByTestId("live-hls")).toHaveCount(0);
  await expect(page.getByTestId("live-replay-toggle")).toHaveCount(0);
  const state = await mockState(request);
  expect(state.tokenRooms).toContain(MAYA.id);
  expect(state.hlsRequests).toEqual([]);
});

test("family /home in cloud mode: the live card connects, then says unavailable, never a backup", async ({
  page,
  context,
  request,
}) => {
  await signInFamily(context);
  await page.goto("/home");
  const stage = page.getByTestId("family-live-video");
  await expect(stage).toContainText("Live video unavailable", { timeout: 20_000 });
  await expect(stage).not.toContainText("Backup player");
  await expect(page.getByTestId("live-hls")).toHaveCount(0);
  await expect(page.getByTestId("family-replay-toggle")).toHaveCount(0);
  const state = await mockState(request);
  expect(new Set(state.familyTokens)).toEqual(new Set([MAYA.id]));
  expect(state.hlsRequests).toEqual([]);
});
