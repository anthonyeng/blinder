"""The admin panel (/api/admin/*, docs/API.md "Admin panel") and the phone's remote feature
switches (GET /api/device/features): team-session only, every write in the audit log, plan
actions the phone feels at once, and "delete" removing an account's images, vectors and danger
snapshots. Real database, fake AI services."""

from __future__ import annotations

import uuid
from collections.abc import AsyncIterator
from datetime import UTC, datetime, timedelta
from decimal import Decimal
from typing import Any

import httpx
import pytest
from sqlalchemy import func, select

from blinder.api.app import create_app
from blinder.db.models import AdminAudit, AiUsage, DangerAlert, Frame, Heartbeat, Subscription, User
from blinder.storage.images import danger_snapshot_key
from blinder.usage import delete_old_rows, record_ai_usage
from tests.conftest import TEST_ACCOUNT, TEST_EMAIL, TEST_PASSWORD

pytestmark = pytest.mark.integration

PHONE_ROUTE = "/api/device/features"  # a phone-only route: the team cookie does not count there

FAMILY = {"name": "Nadia Test", "email": "nadia.admin@example.com", "password": "family-pass-1"}
PERSON = {"name": "Georges Test", "relationship": "parent", "email": "georges.admin@example.com",
          "password": "person-pass-1"}  # fmt: skip


@pytest.fixture
async def client(services: Any) -> AsyncIterator[httpx.AsyncClient]:
    app = create_app(services.settings, services=services)
    async with app.router.lifespan_context(app):
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as c:
            yield c


async def login(client: httpx.AsyncClient) -> None:
    r = await client.post("/api/auth/login", json={"password": "pw-for-tests"})
    assert r.status_code == 200


async def phone(
    client: httpx.AsyncClient, email: str = TEST_EMAIL, password: str = TEST_PASSWORD
) -> dict[str, str]:
    r = await client.post(
        "/api/account/signin", json={"email": email, "password": password, "device_name": "iPhone"}
    )
    assert r.status_code == 200, r.text
    return {"Authorization": f"Bearer {r.json()['token']}"}


async def family_with_person(client: httpx.AsyncClient) -> str:
    """A family member signs up on the website, adds the person and starts the demo trial."""
    assert (await client.post("/api/family/register", json=FAMILY)).status_code == 201
    r = await client.post("/api/family/people", json=PERSON)
    person_id = str(r.json()["id"])
    r = await client.post(
        f"/api/family/people/{person_id}/checkout", json={"card_brand": "visa", "card_last4": "4242"}
    )
    assert r.status_code == 200
    client.cookies.clear()
    return person_id


async def audit_actions(services: Any) -> list[str]:
    async with services.db.session() as s:
        return list((await s.execute(select(AdminAudit.action).order_by(AdminAudit.id))).scalars())


# ---------------------------------------------------------------------- access
async def test_every_admin_route_needs_the_team_session(client: httpx.AsyncClient) -> None:
    some = uuid.uuid4()
    calls = [
        ("GET", "/api/admin/overview"),
        ("GET", "/api/admin/users"),
        ("GET", f"/api/admin/users/{some}"),
        ("POST", f"/api/admin/users/{some}/plan"),
        ("PATCH", f"/api/admin/users/{some}"),
        ("POST", f"/api/admin/users/{some}/password"),
        ("POST", f"/api/admin/users/{some}/signout"),
        ("DELETE", f"/api/admin/users/{some}?confirm=x"),
        ("GET", "/api/admin/usage"),
        ("GET", "/api/admin/health"),
        ("GET", "/api/admin/features"),
        ("POST", "/api/admin/features/depth"),
        ("GET", "/api/admin/audit"),
    ]
    for method, path in calls:
        r = await client.request(method, path, json={})
        assert r.status_code == 401, (method, path, r.status_code)
    # A phone's token is not the team's session.
    headers = await phone(client)
    assert (await client.get("/api/admin/overview", headers=headers)).status_code == 401
    # A family member's website session neither.
    await family_with_person(client)
    await client.post("/api/family/login", json={"email": FAMILY["email"], "password": FAMILY["password"]})
    assert (await client.get("/api/admin/users")).status_code == 401


# ---------------------------------------------------------------------- overview + users
async def test_overview_counts_families_people_plans_and_demo_revenue(
    client: httpx.AsyncClient, services: Any
) -> None:
    await family_with_person(client)  # one family, one person on a trial ($9.99, demo)
    await phone(client)  # the test account's phone: its first call starts the automatic trial
    async with services.db.session() as s:
        s.add(DangerAlert(person_user_id=TEST_ACCOUNT, kind="sos", trigger="voice"))
    await login(client)
    data = (await client.get("/api/admin/overview")).json()
    assert data["families"] == 1 and data["people"] == 2
    assert data["plans"]["trialing"] >= 1 and sum(data["plans"].values()) == 2
    assert data["demo_revenue"]["mrr_cents"] == 999 * data["plans"]["trialing"]
    assert "never charged" in data["demo_revenue"]["note"]
    assert len(data["signups_per_day"]) == 14 and data["signups_per_day"][-1]["families"] == 1
    assert data["danger_alerts_per_day"][-1]["count"] == 1
    assert data["phones_live"]["count"] == 1  # signed in a moment ago
    assert data["phones_live"]["phones"][0]["email"] == TEST_EMAIL


async def test_search_and_detail_show_devices_care_links_and_plan(client: httpx.AsyncClient) -> None:
    person_id = await family_with_person(client)
    await phone(client, PERSON["email"], PERSON["password"])
    await login(client)

    found = (await client.get("/api/admin/users", params={"q": "GEORGES"})).json()
    assert found["total"] == 1 and found["items"][0]["id"] == person_id
    assert found["items"][0]["plan_state"] == "trialing" and found["items"][0]["devices"] == 1
    families = (await client.get("/api/admin/users", params={"role": "family"})).json()
    assert [u["email"] for u in families["items"]] == [FAMILY["email"]]

    detail = (await client.get(f"/api/admin/users/{person_id}")).json()
    assert detail["user"]["role"] == "person" and detail["user"]["sign_in"] == ["password"]
    assert detail["plan"]["status"] == "trialing" and detail["plan"]["demo"] is True
    assert detail["devices"][0]["name"] == "iPhone" and detail["devices"][0]["live"] is True
    assert [c["email"] for c in detail["cared_for_by"]] == [FAMILY["email"]]
    assert detail["cared_for_by"][0]["relationship"] == "parent"
    family_id = families["items"][0]["id"]
    family = (await client.get(f"/api/admin/users/{family_id}")).json()
    assert [c["id"] for c in family["cares_for"]] == [person_id]
    assert family["paying_for"][0]["plan"]["card_last4"] == "4242"
    assert (await client.get(f"/api/admin/users/{uuid.uuid4()}")).status_code == 404


# ---------------------------------------------------------------------- plan actions
async def test_plan_actions_reach_the_phone_and_are_audited(client: httpx.AsyncClient, services: Any) -> None:
    headers = await phone(client)
    assert (await client.get(PHONE_ROUTE, headers=headers)).status_code == 200  # automatic 7-day trial
    await login(client)
    url = f"/api/admin/users/{TEST_ACCOUNT}/plan"

    trial_end = datetime.fromisoformat(
        (await client.get(f"/api/admin/users/{TEST_ACCOUNT}")).json()["plan"]["trial_ends_at"]
    )
    extended = (await client.post(url, json={"action": "extend_trial", "days": 30})).json()
    new_end = datetime.fromisoformat(extended["plan"]["trial_ends_at"])
    assert timedelta(days=29, hours=23) < new_end - trial_end < timedelta(days=30, minutes=1)
    assert (await client.post(url, json={"action": "extend_trial", "days": 5})).status_code == 422

    ended = (await client.post(url, json={"action": "end_trial"})).json()
    assert ended["plan_state"] == "ended" and ended["plan"]["allows_use"] is False
    assert (await client.get(PHONE_ROUTE, headers=headers)).status_code == 402

    active = (await client.post(url, json={"action": "reactivate"})).json()
    assert active["plan"]["status"] == "active" and active["plan"]["allows_use"] is True
    assert (await client.get(PHONE_ROUTE, headers=headers)).status_code == 200
    assert (await client.post(url, json={"action": "end_trial"})).status_code == 409  # not a trial

    canceled = (await client.post(url, json={"action": "cancel"})).json()
    assert canceled["plan"]["status"] == "canceled" and canceled["plan"]["allows_use"] is False
    assert (await client.get(PHONE_ROUTE, headers=headers)).status_code == 402

    again = (await client.post(url, json={"action": "extend_trial", "days": 7})).json()
    assert again["plan"]["status"] == "trialing" and again["plan"]["allows_use"] is True
    assert (await client.get(PHONE_ROUTE, headers=headers)).status_code == 200

    assert await audit_actions(services) == [
        "plan.extend_trial",
        "plan.end_trial",
        "plan.reactivate",
        "plan.cancel",
        "plan.extend_trial",
    ]
    log = (await client.get("/api/admin/audit", params={"action": "plan.cancel"})).json()["items"]
    assert log[0]["target_email"] == TEST_EMAIL and log[0]["details"]["to"]["status"] == "canceled"


async def test_trial_days_never_shorten_a_plan_that_still_runs(
    client: httpx.AsyncClient, services: Any
) -> None:
    """ "Trial +7 days" on a paid month with 30 days left used to turn it into a 7-day trial from
    now (23 days lost, no confirmation); on a canceled plan with paid days left, the same."""
    headers = await phone(client)
    assert (await client.get(PHONE_ROUTE, headers=headers)).status_code == 200  # automatic trial
    await login(client)
    url = f"/api/admin/users/{TEST_ACCOUNT}/plan"
    paid = (await client.post(url, json={"action": "reactivate"})).json()["plan"]
    r = await client.post(url, json={"action": "extend_trial", "days": 7})
    assert r.status_code == 409  # a paid month is not a trial
    plan = (await client.get(f"/api/admin/users/{TEST_ACCOUNT}")).json()["plan"]
    assert plan["status"] == "active" and plan["current_period_end"] == paid["current_period_end"]

    # Canceled by the family with 20 paid days left: the trial starts where those days end.
    paid_until = datetime.now(UTC) + timedelta(days=20)
    async with services.db.session() as s:
        sub = (await s.execute(select(Subscription))).scalar_one()
        sub.status, sub.canceled_at, sub.current_period_end = "canceled", datetime.now(UTC), paid_until
    extended = (await client.post(url, json={"action": "extend_trial", "days": 7})).json()["plan"]
    assert extended["status"] == "trialing" and extended["allows_use"] is True
    assert datetime.fromisoformat(extended["trial_ends_at"]) >= paid_until + timedelta(days=7) - timedelta(
        seconds=1
    )


async def test_plans_are_for_people_not_family_accounts(client: httpx.AsyncClient) -> None:
    await family_with_person(client)
    await login(client)
    family_id = (await client.get("/api/admin/users", params={"role": "family"})).json()["items"][0]["id"]
    r = await client.post(f"/api/admin/users/{family_id}/plan", json={"action": "extend_trial", "days": 7})
    assert r.status_code == 409


async def test_a_person_without_a_plan_gets_a_trial_from_the_admin(
    client: httpx.AsyncClient, services: Any
) -> None:
    await login(client)
    detail = (await client.get(f"/api/admin/users/{TEST_ACCOUNT}")).json()
    assert detail["plan"] is None and detail["plan_state"] == "none"
    r = await client.post(f"/api/admin/users/{TEST_ACCOUNT}/plan", json={"action": "cancel"})
    assert r.status_code == 409
    given = (
        await client.post(f"/api/admin/users/{TEST_ACCOUNT}/plan", json={"action": "extend_trial", "days": 7})
    ).json()
    assert given["plan"]["status"] == "trialing" and given["plan"]["price_cents"] == 999
    async with services.db.session() as s:
        assert (await s.execute(select(func.count()).select_from(Subscription))).scalar_one() == 1


# ---------------------------------------------------------------------- account actions
async def test_disable_password_signout(client: httpx.AsyncClient) -> None:
    headers = await phone(client)
    await login(client)
    disabled = (await client.patch(f"/api/admin/users/{TEST_ACCOUNT}", json={"disabled": True})).json()
    assert disabled["user"]["disabled"] is True and all(d["revoked_at"] for d in disabled["devices"])
    client.cookies.clear()
    assert (await client.get("/api/config", headers=headers)).status_code == 401  # signed out
    r = await client.post(
        "/api/account/signin", json={"email": TEST_EMAIL, "password": TEST_PASSWORD, "device_name": "x"}
    )
    assert r.status_code == 403

    await login(client)
    assert (await client.patch(f"/api/admin/users/{TEST_ACCOUNT}", json={"disabled": False})).json()["user"][
        "disabled"
    ] is False
    headers = await phone(client)
    await login(client)
    reset = (await client.post(f"/api/admin/users/{TEST_ACCOUNT}/password")).json()
    assert len(reset["password"]) == 14 and reset["phones_signed_out"] == 1
    client.cookies.clear()
    assert (await client.get("/api/config", headers=headers)).status_code == 401
    headers = await phone(client, TEST_EMAIL, reset["password"])  # the new password works

    await login(client)
    assert (await client.post(f"/api/admin/users/{TEST_ACCOUNT}/signout")).json() == {"phones_signed_out": 1}
    client.cookies.clear()
    assert (await client.get("/api/config", headers=headers)).status_code == 401

    await login(client)
    actions = [a["action"] for a in (await client.get("/api/admin/audit")).json()["items"]]
    assert actions == ["account.signout_all", "account.password_reset", "account.enable", "account.disable"]
    # The password itself is never in the log.
    audit = (await client.get("/api/admin/audit", params={"user": TEST_EMAIL[:6]})).json()["items"]
    assert len(audit) == 4 and reset["password"] not in str(audit)


async def test_delete_removes_frames_images_vectors_and_danger_snapshots(
    client: httpx.AsyncClient, services: Any, make_frame: Any
) -> None:
    frame_id = await make_frame(seconds_ago=1, label="door")
    alert_id = uuid.uuid4()
    snapshot = danger_snapshot_key(TEST_ACCOUNT, alert_id)
    await services.images.put(snapshot, b"jpeg")
    async with services.db.session() as s:
        s.add(DangerAlert(id=alert_id, person_user_id=TEST_ACCOUNT, kind="fall", snapshot_key=snapshot))
        image_key = (await s.get(Frame, frame_id)).image_key  # type: ignore[union-attr]
    record_ai_usage(provider="anthropic", model="claude-sonnet-5-5", purpose="answer",
                    user_id=TEST_ACCOUNT, input_tokens=1000, output_tokens=100, db=services.db)  # fmt: skip
    await login(client)
    r = await client.delete(f"/api/admin/users/{TEST_ACCOUNT}", params={"confirm": "someone@else.com"})
    assert r.status_code == 422
    assert (await services.images.get(image_key)) is not None

    r = await client.delete(f"/api/admin/users/{TEST_ACCOUNT}", params={"confirm": TEST_EMAIL.upper()})
    assert r.status_code == 204
    import blinder.usage as usage_module

    await usage_module.drain()
    assert await services.images.get(image_key) is None
    assert await services.images.get(snapshot) is None
    assert await services.vectors.count() == 0
    async with services.db.session() as s:
        assert await s.get(User, TEST_ACCOUNT) is None
        assert (await s.execute(select(func.count()).select_from(DangerAlert))).scalar_one() == 0
        # The AI cost stays (the month's bill does not change), without the account.
        usage = (await s.execute(select(AiUsage))).scalars().all()
        assert len(usage) == 1 and usage[0].user_id is None
    entry = (await client.get("/api/admin/audit", params={"action": "account."})).json()["items"][0]
    assert entry["action"] == "account.delete" and entry["target_email"] == TEST_EMAIL
    assert entry["details"]["user_id"] == str(TEST_ACCOUNT) and entry["details"]["frames"] == 1
    assert (await client.get(f"/api/admin/users/{TEST_ACCOUNT}")).status_code == 404


# ---------------------------------------------------------------------- feature switches
async def test_feature_switches_follow_the_contract(client: httpx.AsyncClient, services: Any) -> None:
    headers = await phone(client)
    assert (await client.get("/api/device/features", headers=headers)).json() == {"features": {}}
    assert (await client.get("/api/device/features")).status_code == 401

    await login(client)
    r = await client.post("/api/admin/features/depth", json={"user_id": None, "state": "off", "note": "demo"})
    assert r.json()["everyone"]["depth"]["enabled"] is False
    await client.post("/api/admin/features/narration", json={"user_id": None, "state": "off"})
    await client.post(
        "/api/admin/features/narration", json={"user_id": str(TEST_ACCOUNT), "state": "allowed"}
    )
    await client.post("/api/admin/features/pointing", json={"user_id": str(TEST_ACCOUNT), "state": "off"})
    assert (await client.post("/api/admin/features/nope", json={"state": "off"})).status_code == 404
    assert (await client.post("/api/admin/features/depth", json={"state": "maybe"})).status_code == 422
    other = str(uuid.uuid4())
    assert (
        await client.post("/api/admin/features/depth", json={"user_id": other, "state": "off"})
    ).status_code == 404

    client.cookies.clear()
    got = (await client.get("/api/device/features", headers=headers)).json()
    # The account's own row wins over the everyone-row; keys without a row are left out.
    assert got == {"features": {"depth": False, "narration": True, "pointing": False}}

    await login(client)
    await client.post(
        "/api/admin/features/narration", json={"user_id": str(TEST_ACCOUNT), "state": "default"}
    )
    await client.post("/api/admin/features/depth", json={"user_id": None, "state": "default"})
    await client.post(
        "/api/admin/features/depth", json={"user_id": None, "state": "default"}
    )  # no-op, not logged
    listing = (await client.get("/api/admin/features")).json()
    assert len(listing["features"]) == 13 and set(listing["everyone"]) == {"narration"}  # + personMode
    assert [(a["key"], a["state"]) for a in listing["accounts"]] == [("pointing", "off")]
    assert listing["accounts"][0]["email"] == TEST_EMAIL
    assert [h["details"]["key"] for h in listing["history"]] == [
        "depth",
        "narration",
        "pointing",
        "narration",
        "narration",
        "depth",
    ]
    detail = (await client.get(f"/api/admin/users/{TEST_ACCOUNT}")).json()
    assert [f["key"] for f in detail["features"]] == ["pointing"]
    client.cookies.clear()
    got = (await client.get("/api/device/features", headers=headers)).json()
    assert got == {"features": {"narration": False, "pointing": False}}


# ---------------------------------------------------------------------- AI cost + health
async def test_usage_page_adds_up_cost_characters_and_latency(
    client: httpx.AsyncClient, services: Any
) -> None:
    for latency in (800, 1000, 1200, 3000):
        record_ai_usage(provider="anthropic", model="claude-sonnet-5-5", purpose="answer",
                        input_tokens=1_000_000, output_tokens=100_000, latency_ms=latency,
                        db=services.db)  # fmt: skip
    record_ai_usage(provider="anthropic", model="claude-haiku-5-5", purpose="understand",
                    input_tokens=2000, output_tokens=50, db=services.db)  # fmt: skip
    record_ai_usage(provider="elevenlabs", model="eleven_flash_v2_5", purpose="tts", characters=8_500,
                    latency_ms=300, db=services.db)  # fmt: skip
    record_ai_usage(provider="elevenlabs", model="eleven_flash_v2_5", purpose="tts", characters=999,
                    ok=False, db=services.db)  # fmt: skip
    import blinder.usage as usage_module

    await usage_module.drain()
    await login(client)
    data = (await client.get("/api/admin/usage")).json()
    sonnet = 4 * (2.00 + 1.00)  # 1M input at $2 + 100k output at $10, four times
    haiku = (2000 * 0.10 + 50 * 0.50) / 1e6
    assert data["totals"]["today_usd"] == pytest.approx(sonnet + haiku, abs=1e-6)
    anthropic = next(p for p in data["by_provider"] if p["provider"] == "anthropic")
    assert anthropic["month_usd"] == pytest.approx(sonnet + haiku, abs=1e-6)
    answer = next(r for r in data["by_purpose"] if r["purpose"] == "answer")
    assert answer["calls_week"] == 4
    lat = next(r for r in data["latency"] if r["purpose"] == "answer")
    assert lat["p50_ms"] == 1100 and lat["p90_ms"] == 2460
    assert data["elevenlabs"]["characters_month"] == 8_500  # the failed call is not counted
    assert data["elevenlabs"]["warning"] is True and data["elevenlabs"]["over"] is False
    assert data["daily"][-1]["anthropic"] == pytest.approx(sonnet + haiku, abs=1e-6)
    assert data["prices"]["claude-opus-5-5"]["output"] == 20.0


async def test_health_shows_heartbeats_checks_disk_and_frames(
    client: httpx.AsyncClient, services: Any, make_frame: Any
) -> None:
    await make_frame()
    async with services.db.session() as s:
        s.add(Heartbeat(name="ingest", last_seen_at=datetime.now(UTC), info={"phones": []}))
        s.add(Heartbeat(name="worker-ocr", last_seen_at=datetime.now(UTC) - timedelta(minutes=10), info={}))
    await login(client)
    data = (await client.get("/api/admin/health")).json()
    beats = {b["name"]: b for b in data["services"]}
    assert beats["ingest"]["up"] is True and beats["worker-ocr"]["up"] is False
    assert beats["worker-ocr"]["age_seconds"] >= 599
    assert data["api"]["checks"]["db"] is True and data["frames_stored"] == 1
    assert data["disk"]["free_bytes"] > 0 and data["db_size_bytes"] > 0
    assert data["load"] is None or len(data["load"]) == 3


async def test_retention_drops_old_usage_and_audit_rows(services: Any) -> None:
    now = datetime.now(UTC)
    async with services.db.session() as s:
        s.add(
            AiUsage(
                at=now - timedelta(days=91), provider="anthropic", purpose="answer", cost_usd=Decimal("0.1")
            )
        )
        s.add(
            AiUsage(
                at=now - timedelta(days=89), provider="anthropic", purpose="answer", cost_usd=Decimal("0.1")
            )
        )
        s.add(AdminAudit(at=now - timedelta(days=181), actor="admin", action="plan.cancel"))
        s.add(AdminAudit(at=now - timedelta(days=170), actor="admin", action="plan.cancel"))
    assert await delete_old_rows(services.db, now) == (1, 1)
    async with services.db.session() as s:
        assert (await s.execute(select(func.count()).select_from(AiUsage))).scalar_one() == 1
        assert (await s.execute(select(func.count()).select_from(AdminAudit))).scalar_one() == 1
