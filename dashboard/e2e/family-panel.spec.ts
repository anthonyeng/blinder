import { expect, test, type APIRequestContext } from "@playwright/test";
import { MOCK_URL } from "../playwright.config";
import { resetMock, signInFamily } from "./helpers";

// The family panel on /home (docs/API.md "Family panel"): the phone's status, the live map with the
// family's places, messages both ways, the day's summary and the calm notifications. The mock
// (e2e/mock-family-panel.ts) answers for Maya only; map tiles are served locally, never from OSM.

const PIXEL_PNG = Buffer.from(
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=",
  "base64",
);

async function panelState(request: APIRequestContext) {
  const res = await request.get(`${MOCK_URL}/__test/family-panel/state`);
  return (await res.json()) as {
    places: { name: string; notify_leave: boolean; kind: string }[];
    messages: { text: string; direction: string }[];
    summaryPosts: number;
    reads: number;
  };
}

test.beforeEach(async ({ page, context, request }) => {
  await resetMock(request);
  await request.post(`${MOCK_URL}/__test/family-panel/reset`, { data: {} });
  await page.route("https://tile.openstreetmap.org/**", (route) =>
    route.fulfill({ status: 200, contentType: "image/png", body: PIXEL_PNG }),
  );
  await signInFamily(context);
});

test("the panel shows the phone, the map, the messages and the notifications", async ({ page, request }) => {
  await page.goto("/home");

  const phone = page.getByRole("region", { name: /^Maya.s iPhone$/ });
  await expect(phone).toContainText("62 %");
  await expect(phone).toContainText("Reporting");
  await expect(phone).toContainText("On · live video");
  await expect(phone).toContainText(/Wi.Fi/);
  await expect(phone).toContainText("Normal");

  const notices = page.getByRole("region", { name: "Notifications", exact: true });
  await expect(notices).toContainText("Maya arrived at Home");
  await expect(notices).toContainText(/Maya.s battery is low \(14 %\)/);

  const map = page.getByRole("region", { name: "Where Maya is" });
  await expect(map.getByRole("application", { name: /Map of where Maya is/ })).toBeVisible();
  await expect(map).toContainText("Maya is here");
  await expect(map).toContainText("within 12 m");
  await expect(map.getByRole("link", { name: "OpenStreetMap contributors" })).toHaveAttribute(
    "href",
    "https://www.openstreetmap.org/copyright",
  );

  const talk = page.getByRole("region", { name: "Talk to Maya" });
  await expect(talk).toContainText("Dinner is at eight tonight.");
  await expect(talk).toContainText("Spoken");
  await expect(talk).toContainText("Perfect, I will be there.");
  // The reply was on screen: the page marked it read.
  await expect.poll(async () => (await panelState(request)).reads).toBeGreaterThan(0);
});

test("a message is sent, then delivered and spoken", async ({ page, request }) => {
  await page.goto("/home");
  const talk = page.getByRole("region", { name: "Talk to Maya" });
  const box = talk.getByRole("textbox", { name: "Message to Maya" });
  await box.fill("Take the umbrella, it will rain.");
  await expect(talk).toContainText("468 characters left");
  await box.press("Enter");
  await expect(box).toHaveValue("");
  const bubble = talk.getByRole("listitem").filter({ hasText: "Take the umbrella, it will rain." });
  await expect(bubble).toBeVisible();
  await expect(bubble).toContainText("Spoken", { timeout: 15_000 });
  expect((await panelState(request)).messages.at(-1)).toMatchObject({
    text: "Take the umbrella, it will rain.",
    direction: "to_person",
  });

  // Maya answers by voice: the reply shows up at the bottom.
  await request.post(`${MOCK_URL}/__test/family-panel/reply`, { data: { text: "OK, thank you!" } });
  await expect(talk.getByRole("listitem").last()).toContainText("OK, thank you!", { timeout: 10_000 });
});

test("a place is added by clicking the map, its alerts switched, then deleted", async ({ page, request }) => {
  await page.goto("/home");
  const map = page.getByRole("region", { name: "Where Maya is" });
  await expect(map).toContainText("Maya is here");
  await map
    .getByRole("application", { name: /Map of where Maya is/ })
    .click({ position: { x: 120, y: 260 } });

  const form = map.getByRole("form", { name: "Add a place" });
  await expect(form).toBeVisible();
  await form.getByLabel("Name").fill("Pharmacy");
  await form.getByRole("radio", { name: "Health" }).click();
  await form.getByRole("button", { name: "Add place" }).click();
  await expect(form).toBeHidden();
  await expect(map).toContainText("Pharmacy");
  expect((await panelState(request)).places.map((p) => [p.name, p.kind])).toEqual([
    ["Home", "home"],
    ["Pharmacy", "health"],
  ]);

  // Switch off "leaves" for the pharmacy only.
  const switches = map.getByRole("switch", { name: "When Maya leaves" });
  await expect(switches).toHaveCount(2);
  await switches.nth(1).click();
  await expect
    .poll(async () => (await panelState(request)).places.find((p) => p.name === "Pharmacy")?.notify_leave)
    .toBe(false);

  await map.getByRole("button", { name: "Delete Pharmacy" }).click();
  await map.getByRole("button", { name: "Delete", exact: true }).click();
  await expect(map.getByText("Pharmacy")).toHaveCount(0);
  expect((await panelState(request)).places.map((p) => p.name)).toEqual(["Home"]);
});

test("'Save where Maya is now' opens the form at her position", async ({ page }) => {
  await page.goto("/home");
  const map = page.getByRole("region", { name: "Where Maya is" });
  await map.getByRole("button", { name: "Save where Maya is now" }).click();
  const form = map.getByRole("form", { name: "Add a place" });
  await expect(form).toBeVisible();
  await expect(form.getByRole("switch", { name: "Tell me when Maya leaves" })).toHaveAttribute(
    "aria-checked",
    "true",
  );
  await form.getByRole("button", { name: "Cancel" }).click();
  await expect(form).toBeHidden();
});

test("today's summary is written on demand; earlier days stay listed", async ({ page, request }) => {
  await page.goto("/home");
  const day = page.getByRole("region", { name: /^Maya.s day$/ });
  await expect(day).toContainText("Yesterday");
  await day.getByRole("button", { name: /Write today.s summary/ }).click();
  await expect(day).toContainText("Maya used Blinder for about 48 minutes today");
  await expect(day).toContainText("48 min with Blinder");
  await expect(day).toContainText("6 questions");
  await expect(day.getByRole("button", { name: "Write again" })).toBeVisible();
  expect((await panelState(request)).summaryPosts).toBe(1);
});

test("a new notification appears while the page is open", async ({ page, request }) => {
  await page.goto("/home");
  const notices = page.getByRole("region", { name: "Notifications", exact: true });
  await expect(notices).toContainText("Maya arrived at Home");
  await request.post(`${MOCK_URL}/__test/family-panel/notice`, {
    data: { kind: "left_place", place_name: "Home" },
  });
  await expect(notices.getByRole("listitem").first()).toContainText("Maya left Home", { timeout: 10_000 });
});

test("without a phone report or a location, the panel says so", async ({ page, request }) => {
  await request.post(`${MOCK_URL}/__test/family-panel/reset`, { data: { phone: "none", location: false } });
  await page.goto("/home");
  await expect(page.getByRole("region", { name: /^Maya.s iPhone$/ })).toContainText("No report yet.");
  await expect(page.getByRole("region", { name: "Where Maya is" })).toContainText("No location yet.");
  await expect(page.getByRole("button", { name: "Save where Maya is now" })).toBeDisabled();
});
