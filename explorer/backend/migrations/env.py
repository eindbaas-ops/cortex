import os
from alembic import context
from sqlalchemy import create_engine

url = os.environ.get("EXPLORER_DATABASE_URL")
if not url:
    raise SystemExit("EXPLORER_DATABASE_URL is not set (use scripts/explorer migrate)")

def run():
    engine = create_engine(url)
    with engine.connect() as conn:
        context.configure(connection=conn, target_metadata=None, transaction_per_migration=True)
        with context.begin_transaction():
            context.run_migrations()

run()
