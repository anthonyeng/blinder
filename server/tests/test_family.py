"""The website sign-up flow for family members: register, add the person they help, demo
checkout, setup survey; and what each kind of account may and may not do."""

from __future__ import annotations

import asyncio
import uuid
from collections.abc import AsyncIterator
from datetime import UTC, datetime, timedelta
from typing import Any

import httpx
import pytest
from sqlalchemy import select, update

from blinder.api.app import create_app
from blinder.db.models import PersonProfile, Subscription
from blinder.family.service import subscription_allows_use

FAMILY = {"name": "Nadia Haddad", "email": "Nadia@Example.com", "password": "family-pass-1"}
PERSON = {
    "name": "Georges Haddad",
    "relationship": "parent",
    "email": "georges@example.com",
    "password": "person-pass-1",
}


@pytest.fixture
async def client(services: Any) -> AsyncIterator[httpx.AsyncClient]:
    app = create_app(services.settings, services=services)
    async with app.router.lifespan_context(app):
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as c:
            yield c


async def _signed_up(client: httpx.AsyncClient) -> str:
    """Register the family member and add the person; returns the person's id."""
    r = await client.post("/api/family/register", json=FAMILY)
    assert r.status_code == 201 and "blinder_family" in r.cookies
    r = await client.post("/api/family/people", json=PERSON)
    assert r.status_code == 201
    return str(r.json()["id"])


async def test_the_whole_sign_up_flow(client: httpx.AsyncClient) -> None:
    person_id = await _signed_up(client)

    r = await client.post(
        f"/api/family/people/{person_id}/checkout", json={"card_brand": "visa", "card_last4": "4242"}
    )
    assert r.status_code == 200
    sub = r.json()["people"][0]["subscription"]
    assert sub["status"] == "trialing" and sub["card_last4"] == "4242" and sub["demo"] is True

    answers = {
        "vision": "light_only",
        "mobility_aid": "white_cane",
        "languages": ["ar", "en"],
        "voice_speed": 1.2,
        "priorities": ["crossings", "doors"],
        "usual_places": [{"name": "Pharmacy", "note": "Hamra"}],
        "complete": True,
    }
    r = await client.patch(f"/api/family/people/{person_id}/profile", json=answers)
    assert r.status_code == 200
    profile = r.json()["people"][0]["profile"]
    assert profile["vision"] == "light_only" and profile["languages"] == ["ar", "en"]
    assert profile["completed_at"] is not None

    me = (await client.get("/api/family/me")).json()
    assert me["user"]["email"] == "nadia@example.com"  # lowercased
    assert [p["name"] for p in me["people"]] == ["Georges Haddad"]
    assert me["people"][0]["relationship"] == "parent"


async def test_the_person_signs_in_on_the_phone_and_the_family_member_cannot(
    client: httpx.AsyncClient,
) -> None:
    await _signed_up(client)
    phone = {"device_name": "iPhone"}
    r = await client.post(
        "/api/account/signin", json={"email": PERSON["email"], "password": PERSON["password"], **phone}
    )
    assert r.status_code == 200 and r.json()["token"]
    r = await client.post(
        "/api/account/signin", json={"email": FAMILY["email"], "password": FAMILY["password"], **phone}
    )
    assert r.status_code == 403


async def test_family_login_rules(client: httpx.AsyncClient) -> None:
    await _signed_up(client)
    client.cookies.clear()
    assert (await client.get("/api/family/me")).status_code == 401
    bad = await client.post(
        "/api/family/login", json={"email": FAMILY["email"], "password": "wrong-password"}
    )
    assert bad.status_code == 401
    # The blind person's account is for the iPhone, not the website.
    person = await client.post(
        "/api/family/login", json={"email": PERSON["email"], "password": PERSON["password"]}
    )
    assert person.status_code == 403
    ok = await client.post(
        "/api/family/login", json={"email": FAMILY["email"], "password": FAMILY["password"]}
    )
    assert ok.status_code == 200 and ok.json()["people"][0]["name"] == "Georges Haddad"
    # The admin dashboard session is not a family session, and the family one is not admin.
    assert (await client.get("/api/auth/me")).status_code == 401


async def test_a_family_member_only_reaches_their_own_people(client: httpx.AsyncClient) -> None:
    person_id = await _signed_up(client)
    client.cookies.clear()
    other = {"name": "Someone Else", "email": "else@example.com", "password": "another-pass-1"}
    assert (await client.post("/api/family/register", json=other)).status_code == 201
    card = {"card_brand": "visa", "card_last4": "4242"}
    assert (await client.post(f"/api/family/people/{person_id}/checkout", json=card)).status_code == 404
    assert (
        await client.patch(f"/api/family/people/{person_id}/profile", json={"vision": "no_light"})
    ).status_code == 404
    assert (await client.get("/api/family/me")).json()["people"] == []


async def test_a_disabled_family_member_can_no_longer_change_the_persons_plan_or_profile(
    client: httpx.AsyncClient, services: Any
) -> None:
    """The team disables a family account (admin panel): its website session, still valid for up
    to 30 days, must not cancel the person's plan, start one or rewrite the survey any more."""
    person_id = await _signed_up(client)
    card = {"card_brand": "visa", "card_last4": "4242"}
    assert (await client.post(f"/api/family/people/{person_id}/checkout", json=card)).status_code == 200
    family_id = (await client.get("/api/family/me")).json()["user"]["id"]

    # The team signs in next to it (the family cookie stays in this browser) and disables it.
    assert (await client.post("/api/auth/login", json={"password": "pw-for-tests"})).status_code == 200
    r = await client.patch(f"/api/admin/users/{family_id}", json={"disabled": True})
    assert r.status_code == 200 and r.json()["user"]["disabled"] is True

    url = f"/api/family/people/{person_id}"
    assert (await client.get("/api/family/me")).status_code == 401
    assert (await client.post(f"{url}/cancel")).status_code == 401
    assert (await client.post(f"{url}/checkout", json=card)).status_code == 401
    assert (await client.patch(f"{url}/profile", json={"vision": "no_light"})).status_code == 401
    # Nothing changed behind the 401s.
    async with services.db.session() as s:
        sub = (await s.execute(select(Subscription))).scalar_one()
        profile = await s.get(PersonProfile, uuid.UUID(person_id))
    assert sub.status == "trialing" and sub.canceled_at is None
    assert profile is None or profile.vision != "no_light"


async def test_bad_input_is_refused(client: httpx.AsyncClient) -> None:
    person_id = await _signed_up(client)
    assert (await client.post("/api/family/register", json=FAMILY)).status_code == 409  # email taken
    url = f"/api/family/people/{person_id}"
    assert (
        await client.post(f"{url}/checkout", json={"card_brand": "visa", "card_last4": "42"})
    ).status_code == 422
    # The full card number is never accepted, only the last four digits.
    full = {"card_brand": "visa", "card_last4": "4242", "card_number": "4242424242424242"}
    assert (await client.post(f"{url}/checkout", json=full)).status_code == 422
    assert (await client.patch(f"{url}/profile", json={"voice_speed": 9})).status_code == 422
    assert (await client.patch(f"{url}/profile", json={"languages": []})).status_code == 422


async def test_a_canceled_plan_stops_the_phone_after_the_paid_period(
    client: httpx.AsyncClient, services: Any
) -> None:
    person_id = await _signed_up(client)
    await client.post(
        f"/api/family/people/{person_id}/checkout", json={"card_brand": "visa", "card_last4": "4242"}
    )
    phone = await client.post(
        "/api/account/signin",
        json={"email": PERSON["email"], "password": PERSON["password"], "device_name": "iPhone"},
    )
    headers = {"Authorization": f"Bearer {phone.json()['token']}"}
    assert (await client.get("/api/config", headers=headers)).status_code == 200

    r = await client.post(f"/api/family/people/{person_id}/cancel")
    assert r.json()["people"][0]["subscription"]["status"] == "canceled"
    assert (await client.get("/api/config", headers=headers)).status_code == 200  # until the trial ends

    async with services.db.session() as s:
        past = datetime.now(UTC) - timedelta(minutes=1)
        await s.execute(update(Subscription).values(current_period_end=past, trial_ends_at=past))
    assert (await client.get("/api/config", headers=headers)).status_code == 402


def test_who_may_use_the_phone() -> None:
    now = datetime.now(UTC)
    later, earlier = now + timedelta(days=1), now - timedelta(days=1)
    allows = subscription_allows_use
    assert allows(None, now)  # no plan yet: the caller starts the automatic trial at once
    # A trial ends at trial_ends_at, whatever the status says.
    assert allows(Subscription(status="trialing", trial_ends_at=later, current_period_end=later), now)
    assert not allows(Subscription(status="trialing", trial_ends_at=earlier, current_period_end=earlier), now)
    assert not allows(Subscription(status="trialing"), now)  # a trial with no end is not a plan
    # An active plan runs until the end of the period, when there is one.
    assert allows(Subscription(status="active", current_period_end=later), now)
    assert not allows(Subscription(status="active", current_period_end=earlier), now)
    assert allows(Subscription(status="active"), now)
    # A canceled plan runs until the end of what was paid (or of the trial).
    assert allows(Subscription(status="canceled", current_period_end=later), now)
    assert allows(Subscription(status="canceled", trial_ends_at=later), now)
    assert not allows(Subscription(status="canceled", current_period_end=earlier), now)
    assert not allows(Subscription(status="canceled"), now)
    assert not allows(Subscription(status="past_due", current_period_end=later), now)


async def _phone_headers(client: httpx.AsyncClient, email: str, password: str) -> dict[str, str]:
    r = await client.post(
        "/api/account/signin", json={"email": email, "password": password, "device_name": "iPhone"}
    )
    assert r.status_code == 200, r.text
    return {"Authorization": f"Bearer {r.json()['token']}"}


async def _plan_of(services: Any, person_id: Any) -> Subscription | None:
    async with services.db.session() as s:
        return (
            await s.execute(select(Subscription).where(Subscription.person_user_id == person_id))
        ).scalar_one_or_none()


async def test_a_trial_ends_on_its_date(client: httpx.AsyncClient, services: Any) -> None:
    person_id = await _signed_up(client)
    card = {"card_brand": "visa", "card_last4": "4242"}
    await client.post(f"/api/family/people/{person_id}/checkout", json=card)
    headers = await _phone_headers(client, PERSON["email"], PERSON["password"])
    assert (await client.get("/api/config", headers=headers)).status_code == 200

    async with services.db.session() as s:
        past = datetime.now(UTC) - timedelta(minutes=1)
        await s.execute(update(Subscription).values(trial_ends_at=past, current_period_end=past))
    assert (await client.get("/api/config", headers=headers)).status_code == 402

    # The family member starts the plan again on the website: active for a month, no new trial.
    r = await client.post(f"/api/family/people/{person_id}/checkout", json=card)
    sub = r.json()["people"][0]["subscription"]
    assert sub["status"] == "active"
    assert datetime.fromisoformat(sub["current_period_end"]) > datetime.now(UTC) + timedelta(days=29)
    assert (await client.get("/api/config", headers=headers)).status_code == 200


async def test_an_active_plan_ends_with_its_period(client: httpx.AsyncClient, services: Any) -> None:
    person_id = await _signed_up(client)
    await client.post(
        f"/api/family/people/{person_id}/checkout", json={"card_brand": "visa", "card_last4": "4242"}
    )
    headers = await _phone_headers(client, PERSON["email"], PERSON["password"])
    async with services.db.session() as s:
        await s.execute(
            update(Subscription).values(
                status="active", current_period_end=datetime.now(UTC) + timedelta(days=3)
            )
        )
    assert (await client.get("/api/config", headers=headers)).status_code == 200
    async with services.db.session() as s:
        await s.execute(
            update(Subscription).values(current_period_end=datetime.now(UTC) - timedelta(seconds=1))
        )
    assert (await client.get("/api/config", headers=headers)).status_code == 402


async def test_an_account_without_a_plan_gets_a_seven_day_trial_once(
    client: httpx.AsyncClient, services: Any
) -> None:
    """The phone's own "Create an account" (and accounts older than the family website) have no
    plan: the first call starts a 7-day trial, and when it is over the phone gets 402."""
    from tests.conftest import TEST_ACCOUNT, TEST_EMAIL, TEST_PASSWORD

    assert await _plan_of(services, TEST_ACCOUNT) is None
    headers = await _phone_headers(client, TEST_EMAIL, TEST_PASSWORD)
    before = datetime.now(UTC)
    assert (await client.get("/api/config", headers=headers)).status_code == 200
    plan = await _plan_of(services, TEST_ACCOUNT)
    assert plan is not None and plan.status == "trialing" and plan.payer_user_id is None
    assert plan.trial_ends_at is not None
    assert (
        timedelta(days=7) - timedelta(minutes=1) < plan.trial_ends_at - before < timedelta(days=7, minutes=1)
    )

    # Calls running at the same moment start one trial, and a later call does not restart it.
    codes = await asyncio.gather(*(client.get("/api/config", headers=headers) for _ in range(5)))
    assert {r.status_code for r in codes} == {200}
    again = await _plan_of(services, TEST_ACCOUNT)
    assert again is not None and again.id == plan.id and again.trial_ends_at == plan.trial_ends_at

    async with services.db.session() as s:
        past = datetime.now(UTC) - timedelta(seconds=1)
        await s.execute(update(Subscription).values(trial_ends_at=past, current_period_end=past))
    assert (await client.get("/api/config", headers=headers)).status_code == 402
    assert (await client.post("/api/livekit/token", headers=headers)).status_code == 402
    # Signing out and deleting the account always work (Apple requires in-app deletion).
    assert (await client.get("/api/account", headers=headers)).status_code == 200
    assert (await client.delete("/api/account", headers=headers)).status_code == 204
    assert await _plan_of(services, TEST_ACCOUNT) is None  # gone with the account


async def test_signing_out_works_after_the_plan_ended(client: httpx.AsyncClient, services: Any) -> None:
    from tests.conftest import TEST_EMAIL, TEST_PASSWORD

    headers = await _phone_headers(client, TEST_EMAIL, TEST_PASSWORD)
    assert (await client.get("/api/config", headers=headers)).status_code == 200  # trial starts
    async with services.db.session() as s:
        await s.execute(
            update(Subscription).values(status="canceled", current_period_end=None, trial_ends_at=None)
        )
    assert (await client.get("/api/config", headers=headers)).status_code == 402
    assert (await client.post("/api/account/signout", headers=headers)).status_code == 204
    assert (await client.get("/api/config", headers=headers)).status_code == 401
