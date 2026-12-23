"""Real sources: a folder connector that reads files on this machine.

Adds, without changing existing rows:
- connector kind 'folder' and a per-connector config (path, file types, sensitivity, trust).

Recovery: `alembic downgrade 0002_context_lab` removes folder connectors and their item records. Sources they
imported stay as ordinary sources (history kept).

Revision ID: 0003_real_sources
"""
from alembic import op

revision = "0003_real_sources"
down_revision = "0002_context_lab"
branch_labels = None
depends_on = None


def upgrade():
    op.execute("alter table ingest_connector drop constraint ingest_connector_kind_check")
    op.execute("alter table ingest_connector add constraint ingest_connector_kind_check "
               "check (kind in ('slack','gong','drive','notion','webhook','folder'))")
    op.execute("alter table ingest_connector add column config jsonb not null default '{}'::jsonb")


def downgrade():
    op.execute("delete from ingest_connector where kind='folder'")
    op.execute("alter table ingest_connector drop column config")
    op.execute("alter table ingest_connector drop constraint ingest_connector_kind_check")
    op.execute("alter table ingest_connector add constraint ingest_connector_kind_check "
               "check (kind in ('slack','gong','drive','notion','webhook'))")
