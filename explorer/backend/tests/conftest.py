"""Test fixtures: a disposable database (explorer_test) rebuilt from migrations and the seed for each run."""
import os
import sys
import subprocess
from pathlib import Path

import psycopg
import pytest

BACKEND = Path(__file__).resolve().parents[1]


@pytest.fixture(scope="session", autouse=True)
def fresh_database():
    url = os.environ.get("EXPLORER_DATABASE_URL", "")
    if not url.endswith("/explorer_test"):
        pytest.exit("Run tests through scripts/explorer test (uses the disposable explorer_test database).")
    port = os.environ.get("EXPLORER_PG_PORT", "54329")
    with psycopg.connect(f"postgresql://explorer_admin@127.0.0.1:{port}/postgres", autocommit=True) as c:
        c.execute("drop database if exists explorer_test with (force)")
        c.execute("create database explorer_test")
        c.execute("drop database if exists explorer_test_law with (force)")
    os.environ["EXPLORER_DB_NAME"] = "explorer_test"
    os.environ["EXPLORER_CATALOG_DSN"] = f"postgresql://explorer_catalog_ro@127.0.0.1:{port}/explorer_test"
    subprocess.run([sys.executable, "-m", "alembic", "upgrade", "head"], cwd=BACKEND, check=True)
    from ontology_explorer import seed
    seed.run()
    yield


@pytest.fixture(scope="session")
def client(fresh_database):
    from fastapi.testclient import TestClient
    from ontology_explorer.app import app
    with TestClient(app) as c:
        c.headers["X-Explorer-Actor"] = "ramon"
        yield c


@pytest.fixture(scope="session")
def auditor(fresh_database):
    from fastapi.testclient import TestClient
    from ontology_explorer.app import app
    with TestClient(app) as c:
        c.headers["X-Explorer-Actor"] = "auditor"
        yield c


@pytest.fixture(scope="session")
def cmp(client):
    home = client.get("/api/home").json()
    ws = next(w for w in home["workspaces"] if w["slug"] == "example-cortex")
    p = ws["projects"][0]
    g = client.get(f"/api/projects/{p['id']}/graph").json()
    return {"ws": ws, "project": p, "ids": {o["stable_id"]: o["id"] for o in g["objects"]}}


def obj(client, oid):
    return client.get(f"/api/objects/{oid}").json()
