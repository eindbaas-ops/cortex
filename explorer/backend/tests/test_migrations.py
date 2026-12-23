"""Migration recovery: 0002 downgrades to 0001 and upgrades again on a separate disposable database."""
import os
import subprocess
import sys
from pathlib import Path

import psycopg

BACKEND = Path(__file__).resolve().parents[1]


def test_downgrade_and_upgrade_on_a_disposable_database():
    port = os.environ.get("EXPLORER_PG_PORT", "54329")
    name = "explorer_migtest"
    with psycopg.connect(f"postgresql://explorer_admin@127.0.0.1:{port}/postgres", autocommit=True) as c:
        c.execute(f"drop database if exists {name} with (force)")
        c.execute(f"create database {name}")
    env = dict(os.environ, EXPLORER_DATABASE_URL=f"postgresql+psycopg://explorer_admin@127.0.0.1:{port}/{name}",
               EXPLORER_DB_NAME=name)

    def alembic(*args):
        r = subprocess.run([sys.executable, "-m", "alembic", *args], cwd=BACKEND, env=env, capture_output=True, text=True)
        assert r.returncode == 0, r.stderr[-2000:]
        return r.stdout

    try:
        alembic("upgrade", "head")
        # Populate it like a real install (example, Delta case, transfer project) so the downgrade meets real rows.
        r = subprocess.run([sys.executable, "-m", "ontology_explorer.seed"], cwd=BACKEND, env=env, capture_output=True, text=True)
        assert r.returncode == 0, r.stderr[-2000:]
        with psycopg.connect(f"postgresql://explorer_admin@127.0.0.1:{port}/{name}") as c:
            assert c.execute("select to_regclass('source_passage') is not null").fetchone()[0]
            assert c.execute("select count(*) from design_link where type_key='extracted_from'").fetchone()[0] > 0
        alembic("downgrade", "0001_core")
        with psycopg.connect(f"postgresql://explorer_admin@127.0.0.1:{port}/{name}") as c:
            assert c.execute("select to_regclass('source_passage') is null").fetchone()[0]
            assert c.execute("select to_regclass('design_object') is not null").fetchone()[0], "0001 tables survive"
        alembic("upgrade", "head")
        with psycopg.connect(f"postgresql://explorer_admin@127.0.0.1:{port}/{name}") as c:
            assert c.execute("select version_num from alembic_version").fetchone()[0] == "0003_real_sources"
    finally:
        with psycopg.connect(f"postgresql://explorer_admin@127.0.0.1:{port}/postgres", autocommit=True) as c:
            c.execute(f"drop database if exists {name} with (force)")
