"""Settings used on AWS (infra/aws): the database built from parts, S3 through the container's
IAM role, Amazon MSK over TLS, and empty secrets meaning "not configured"."""

from __future__ import annotations

from typing import Any

from pydantic import SecretStr

from blinder.config import Settings


def _settings(**kw: Any) -> Settings:
    return Settings(_env_file=None, **kw)  # type: ignore[call-arg]


def test_database_url_is_built_from_parts_with_the_password_encoded() -> None:
    s = _settings(
        db_host="blinder.x.eu-central-1.rds.amazonaws.com", db_password="p@ss/w:rd%", db_ssl="require"
    )
    assert s.database_url == (
        "postgresql+asyncpg://blinder:p%40ss%2Fw%3Ard%25"
        "@blinder.x.eu-central-1.rds.amazonaws.com:5432/blinder?ssl=require"
    )


def test_without_db_host_database_url_is_used_as_is() -> None:
    assert (
        _settings(database_url="postgresql+asyncpg://a:b@h:1/d").database_url
        == "postgresql+asyncpg://a:b@h:1/d"
    )


def test_an_empty_key_means_not_configured() -> None:
    s = _settings(anthropic_api_key=SecretStr("  "), elevenlabs_api_key=SecretStr(""))
    assert s.anthropic_api_key is None and s.elevenlabs_api_key is None


def test_s3_uses_the_container_role_on_aws() -> None:
    from minio.credentials import IamAwsProvider

    from blinder.storage.images import MinioImageStore, create_image_store

    # Explicit backend and mode: CI exports STORAGE_BACKEND=local, which Settings() would read.
    store = create_image_store(
        _settings(
            mode="full",
            storage_backend="s3",
            s3_endpoint="https://s3.eu-central-1.amazonaws.com",
            s3_region="eu-central-1",
            s3_credentials="iam",
        )
    )
    assert isinstance(store, MinioImageStore)
    assert isinstance(store.client._provider, IamAwsProvider)  # no access key anywhere


def test_kafka_talks_tls_to_msk() -> None:
    from blinder.bus.kafka import KafkaBus

    msk = KafkaBus("b-1.msk:9094,b-2.msk:9094", security_protocol="SSL", replication_factor=2)
    assert msk._connection["security_protocol"] == "SSL" and "ssl_context" in msk._connection
    local = KafkaBus("localhost:19092")
    assert local._connection == {"bootstrap_servers": "localhost:19092", "security_protocol": "PLAINTEXT"}


def test_public_host_auto_and_stale_follow_the_current_address(monkeypatch: Any) -> None:
    """The Mac's Wi-Fi address changes; `auto` or an address it no longer has becomes the
    current one at start, so /api/config never hands the phone a dead LiveKit URL."""
    from blinder import config

    monkeypatch.setattr(config, "current_lan_ip", lambda: "192.168.7.42")
    monkeypatch.setattr(config, "_in_container", lambda: False)
    auto = _settings(public_host="auto")
    assert auto.public_host == "192.168.7.42" and auto.public_host_note["how"] == "auto"
    assert auto.livekit_url_for_clients == "ws://192.168.7.42:7880"
    # 203.0.113.0/24 is a documentation range: never an address of this machine.
    stale = _settings(public_host="203.0.113.9")
    assert stale.public_host == "192.168.7.42"
    assert stale.public_host_note == {
        "public_host": "192.168.7.42",
        "how": "stale",
        "configured": "203.0.113.9",
    }
    for kept in ("127.0.0.1", "blinder.example.com"):
        assert _settings(public_host=kept).public_host == kept


def test_current_lan_ip_is_an_address() -> None:
    import ipaddress

    from blinder.config import current_lan_ip

    ipaddress.IPv4Address(current_lan_ip())
