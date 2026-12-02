"""Remote feature switches for the phone (docs/API.md "Remote feature switches").

GET /api/device/features -> {"features": {"depth": false, "narration": true}}
Only keys that have a switch row: the account's own row wins over the everyone-row. false = forced
OFF on the phone; true = the phone's own Settings switch decides; a missing key = the phone decides.
The phone asks at start and every 60 s. The admin panel sets the switches (api/routes/admin.py).
"""

from __future__ import annotations

from typing import Any

from fastapi import APIRouter
from sqlalchemy import or_, select

from blinder.api.deps import DeviceAuth, ServicesDep, rate_limit
from blinder.db.models import FeatureFlag

router = APIRouter(prefix="/api/device")


@router.get("/features")
async def device_features(who: DeviceAuth, services: ServicesDep) -> dict[str, Any]:
    rate_limit(services, "device_features", str(who.device_id), per_minute=30, burst=10)
    async with services.db.session() as s:
        rows = (
            await s.execute(
                select(FeatureFlag.key, FeatureFlag.user_id, FeatureFlag.enabled).where(
                    or_(FeatureFlag.user_id.is_(None), FeatureFlag.user_id == who.user_id)
                )
            )
        ).all()
    features: dict[str, bool] = {}
    for key, _user_id, enabled in sorted(rows, key=lambda r: r[1] is not None):  # everyone first
        features[key] = bool(enabled)  # then the account's own row overwrites it
    return {"features": features}
