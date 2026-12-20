from __future__ import annotations

import json
import os
from contextlib import contextmanager
from typing import Any, Iterator

from sqlalchemy import create_engine, text
from sqlalchemy.engine import Connection, Engine

_engine: Engine | None = None


def database_url() -> str:
    url = os.environ.get("EXPLORER_DATABASE_URL")
    if not url:
        raise RuntimeError("EXPLORER_DATABASE_URL is not set; start through scripts/explorer")
    return url


def engine() -> Engine:
    global _engine
    if _engine is None:
        _engine = create_engine(database_url(), pool_pre_ping=True, pool_size=5, max_overflow=5,
                                json_serializer=lambda o: json.dumps(o, default=str))
    return _engine


def reset_engine() -> None:
    global _engine
    if _engine is not None:
        _engine.dispose()
    _engine = None


@contextmanager
def tx() -> Iterator[Connection]:
    with engine().begin() as conn:
        yield conn


def rows(conn: Connection, sql: str, **params: Any) -> list[dict]:
    return [dict(r._mapping) for r in conn.execute(text(sql), params)]


def row(conn: Connection, sql: str, **params: Any) -> dict | None:
    r = conn.execute(text(sql), params).first()
    return dict(r._mapping) if r else None


def scalar(conn: Connection, sql: str, **params: Any) -> Any:
    return conn.execute(text(sql), params).scalar()


def execute(conn: Connection, sql: str, **params: Any) -> None:
    conn.execute(text(sql), params)


def jsonb(value: Any) -> str:
    return json.dumps(value, default=str)
