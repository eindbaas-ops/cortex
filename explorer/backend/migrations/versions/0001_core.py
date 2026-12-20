"""Relational core: workspaces, projects, typed objects and links, revisions, baselines, evidence,
canvas positions, saved views, audit events and the schema catalogue.

Identity, ownership, permissions and lifecycle are ordinary columns with constraints. Type-specific
attributes are JSONB, validated by the application against the type registry (registry.py).
Revisions and baselines are append-only: triggers refuse UPDATE and DELETE.

Revision ID: 0001_core
"""
from alembic import op

revision = "0001_core"
down_revision = None
branch_labels = None
depends_on = None

SQL = r"""
create extension if not exists pgcrypto;

create table app_user (
  id          uuid primary key default gen_random_uuid(),
  handle      text not null unique check (handle ~ '^[a-z][a-z0-9_-]{1,39}$'),
  display_name text not null,
  created_at  timestamptz not null default now()
);

create table workspace (
  id          uuid primary key default gen_random_uuid(),
  slug        text not null unique check (slug ~ '^[a-z0-9][a-z0-9-]{1,62}$'),
  name        text not null,
  kind        text not null check (kind in ('personal','research','venture','client')),
  is_example  boolean not null default false,
  created_at  timestamptz not null default now()
);

create table membership (
  workspace_id uuid not null references workspace(id) on delete cascade,
  user_id      uuid not null references app_user(id) on delete cascade,
  role         text not null check (role in ('owner','editor','viewer')),
  primary key (workspace_id, user_id)
);

create table project (
  id            uuid primary key default gen_random_uuid(),
  workspace_id  uuid not null references workspace(id) on delete cascade,
  key           text not null check (key ~ '^[A-Z][A-Z0-9]{1,11}$'),
  name          text not null,
  purpose       text not null default '',
  next_decision text not null default '',
  archived      boolean not null default false,
  created_by    uuid references app_user(id),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (workspace_id, key),
  unique (id, workspace_id)
);

-- Object types and link types are seeded from the code registry; the table makes them visible to SQL
-- and lets constraints reference them.
create table object_type (
  key         text primary key,
  family      text not null check (family in ('business','engineering','research','automation','data')),
  label       text not null,
  id_prefix   text not null,
  attr_schema jsonb not null
);

create table link_type (
  key            text primary key,
  label          text not null,
  inverse_label  text not null,
  description    text not null,
  source_types   text[] not null,
  target_types   text[] not null,
  acyclic        boolean not null default false
);

create table design_object (
  id            uuid primary key default gen_random_uuid(),
  workspace_id  uuid not null,
  project_id    uuid not null,
  type_key      text not null references object_type(key),
  stable_id     text not null check (stable_id ~ '^[A-Z][A-Z0-9]*-[0-9]{3,}$'),
  title         text not null check (length(title) between 1 and 300),
  status        text not null default 'draft' check (status in ('draft','proposed','open','resolved','retired')),
  design_state  text not null default 'intended' check (design_state in ('intended','observed')),
  visibility    text not null default 'project' check (visibility in ('project','private')),
  owner_label   text not null default '',
  attributes    jsonb not null default '{}'::jsonb check (jsonb_typeof(attributes) = 'object'),
  revision_no   integer not null default 1 check (revision_no >= 1),
  lock_version  integer not null default 1,
  is_example    boolean not null default false,
  retired_at    timestamptz,
  created_by    uuid references app_user(id),
  created_at    timestamptz not null default now(),
  updated_by    uuid references app_user(id),
  updated_at    timestamptz not null default now(),
  foreign key (project_id, workspace_id) references project(id, workspace_id) on delete cascade,
  unique (project_id, stable_id),
  unique (id, workspace_id)
);
create index design_object_project on design_object(project_id) where retired_at is null;
create index design_object_search on design_object using gin (to_tsvector('simple', title || ' ' || stable_id || ' ' || attributes::text));

create table object_revision (
  object_id    uuid not null references design_object(id) on delete cascade,
  revision_no  integer not null,
  title        text not null,
  status       text not null,
  attributes   jsonb not null,
  actor_id     uuid references app_user(id),
  reason       text not null default '',
  created_at   timestamptz not null default now(),
  primary key (object_id, revision_no)
);

create table design_link (
  id            uuid primary key default gen_random_uuid(),
  workspace_id  uuid not null,
  project_id    uuid not null,
  type_key      text not null references link_type(key),
  source_id     uuid not null,
  target_id     uuid not null,
  confidence    text not null default 'confirmed' check (confidence in ('confirmed','inferred')),
  rationale     text not null default '',
  evidence_note text not null default '',
  revision_no   integer not null default 1,
  lock_version  integer not null default 1,
  retired_at    timestamptz,
  created_by    uuid references app_user(id),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  check (source_id <> target_id),
  -- both ends must be in the same workspace as the link: no cross-workspace references, no dangling ends
  foreign key (source_id, workspace_id) references design_object(id, workspace_id) on delete cascade,
  foreign key (target_id, workspace_id) references design_object(id, workspace_id) on delete cascade,
  foreign key (project_id, workspace_id) references project(id, workspace_id) on delete cascade
);
create unique index design_link_unique_live on design_link(type_key, source_id, target_id) where retired_at is null;
create index design_link_source on design_link(source_id) where retired_at is null;
create index design_link_target on design_link(target_id) where retired_at is null;

create table link_revision (
  link_id      uuid not null references design_link(id) on delete cascade,
  revision_no  integer not null,
  type_key     text not null,
  source_id    uuid not null,
  target_id    uuid not null,
  confidence   text not null,
  rationale    text not null,
  retired      boolean not null default false,
  actor_id     uuid references app_user(id),
  reason       text not null default '',
  created_at   timestamptz not null default now(),
  primary key (link_id, revision_no)
);

create table source_ref (
  id           uuid primary key default gen_random_uuid(),
  object_id    uuid not null references design_object(id) on delete cascade,
  system       text not null check (system in ('composer','cortex','orion','convergency','github','paperclip','notion','todoist','explorer','other')),
  workspace    text not null default '',
  external_id  text not null,
  version      text not null default '',
  url          text not null default '',
  note         text not null default '',
  created_at   timestamptz not null default now(),
  unique (object_id, system, workspace, external_id, version)
);

-- Canvas geometry is stored apart from meaning: moving a node never touches design_object.
create table node_position (
  project_id  uuid not null references project(id) on delete cascade,
  view_key    text not null default 'map',
  object_id   uuid not null references design_object(id) on delete cascade,
  x           double precision not null,
  y           double precision not null,
  pinned      boolean not null default false,
  updated_at  timestamptz not null default now(),
  primary key (project_id, view_key, object_id)
);

create table saved_view (
  id          uuid primary key default gen_random_uuid(),
  project_id  uuid not null references project(id) on delete cascade,
  name        text not null,
  view_key    text not null,
  config      jsonb not null default '{}'::jsonb,
  created_by  uuid references app_user(id),
  created_at  timestamptz not null default now(),
  unique (project_id, name)
);

create table user_project_state (
  user_id      uuid not null references app_user(id) on delete cascade,
  project_id   uuid not null references project(id) on delete cascade,
  last_view    text not null default 'map',
  selected_id  uuid,
  viewport     jsonb not null default '{}'::jsonb,
  last_seen_at timestamptz,
  updated_at   timestamptz not null default now(),
  primary key (user_id, project_id)
);

create table baseline (
  id             uuid primary key default gen_random_uuid(),
  workspace_id   uuid not null,
  project_id     uuid not null,
  feature_id     uuid not null,
  version_no     integer not null check (version_no >= 1),
  label          text not null,
  reason         text not null check (length(reason) > 0),
  approved_by    uuid not null references app_user(id),
  approved_at    timestamptz not null,
  supersedes_id  uuid references baseline(id),
  content_sha256 text not null,
  scope_fingerprint text not null,
  omitted_private integer not null default 0,
  export_json    jsonb not null,
  foreign key (feature_id, workspace_id) references design_object(id, workspace_id),
  foreign key (project_id, workspace_id) references project(id, workspace_id),
  unique (feature_id, version_no)
);

create table baseline_object (
  baseline_id uuid not null references baseline(id),
  object_id   uuid not null,
  revision_no integer not null,
  primary key (baseline_id, object_id),
  foreign key (object_id, revision_no) references object_revision(object_id, revision_no)
);

create table baseline_link (
  baseline_id uuid not null references baseline(id),
  link_id     uuid not null,
  revision_no integer not null,
  primary key (baseline_id, link_id),
  foreign key (link_id, revision_no) references link_revision(link_id, revision_no)
);

create table evidence (
  id               uuid primary key default gen_random_uuid(),
  workspace_id     uuid not null references workspace(id),
  project_id       uuid not null references project(id),
  baseline_id      uuid not null references baseline(id),
  criterion_id     uuid not null references design_object(id),
  criterion_stable_id   text not null,
  requirement_stable_id text not null,
  criterion_revision_no integer not null,
  repository       text not null,
  commit_sha       text not null,
  tests            jsonb not null,
  outcome          text not null check (outcome in ('passed','failed','error','skipped')),
  limitations      text not null default '',
  review_status    text not null check (review_status in ('unreviewed','self_reviewed','independently_reviewed')),
  simulated        boolean not null,
  source_label     text not null default '',
  fingerprint      text not null unique,
  imported_by      uuid references app_user(id),
  imported_at      timestamptz not null default now()
);

create table audit_event (
  id           bigserial primary key,
  workspace_id uuid not null references workspace(id) on delete cascade,
  project_id   uuid references project(id) on delete cascade,
  actor_id     uuid references app_user(id),
  action       text not null,
  target_kind  text not null,
  target_id    uuid,
  summary      text not null,
  reason       text not null default '',
  payload      jsonb not null default '{}'::jsonb,
  created_at   timestamptz not null default now()
);
create index audit_event_project on audit_event(project_id, created_at desc);

-- Schema catalogue. A source names where metadata came from; credentials are never stored, only the
-- name of an environment variable that holds a least-privileged DSN.
create table catalog_source (
  id            uuid primary key default gen_random_uuid(),
  workspace_id  uuid not null references workspace(id) on delete cascade,
  name          text not null,
  engine        text not null check (engine in ('postgresql','sqlite','snapshot')),
  environment   text not null default 'development',
  database_name text not null,
  dsn_env       text check (dsn_env is null or dsn_env ~ '^[A-Z][A-Z0-9_]*$'),
  owning_repo   text not null default '',
  description   text not null default '',
  created_at    timestamptz not null default now(),
  unique (workspace_id, name)
);

create table catalog_snapshot (
  id             uuid primary key default gen_random_uuid(),
  source_id      uuid not null references catalog_source(id) on delete cascade,
  label          text not null,
  origin         text not null check (origin in ('observed','intended','imported','synthetic')),
  taken_at       timestamptz not null,
  coverage       jsonb not null,
  content        jsonb not null,
  content_sha256 text not null,
  migration_ref  text not null default '',
  created_by     uuid references app_user(id),
  created_at     timestamptz not null default now(),
  unique (source_id, label)
);

create or replace function refuse_change() returns trigger language plpgsql as $$
begin
  raise exception '% is append-only: % refused', tg_table_name, tg_op using errcode = 'P0001';
end $$;

create trigger object_revision_immutable before update or delete on object_revision for each row
  when (pg_trigger_depth() = 0 and current_setting('explorer.allow_purge', true) is distinct from 'on')
  execute function refuse_change();
create trigger link_revision_immutable before update or delete on link_revision for each row
  when (pg_trigger_depth() = 0 and current_setting('explorer.allow_purge', true) is distinct from 'on')
  execute function refuse_change();
create trigger baseline_immutable before update or delete on baseline for each row
  when (current_setting('explorer.allow_purge', true) is distinct from 'on')
  execute function refuse_change();
create trigger baseline_object_immutable before update or delete on baseline_object for each row
  when (current_setting('explorer.allow_purge', true) is distinct from 'on')
  execute function refuse_change();
create trigger baseline_link_immutable before update or delete on baseline_link for each row
  when (current_setting('explorer.allow_purge', true) is distinct from 'on')
  execute function refuse_change();
create trigger catalog_snapshot_immutable before update on catalog_snapshot for each row
  execute function refuse_change();
"""

def upgrade():
    op.execute(SQL)

def downgrade():
    for t in ["catalog_snapshot", "catalog_source", "audit_event", "evidence", "baseline_link", "baseline_object",
              "baseline", "user_project_state", "saved_view", "node_position", "source_ref", "link_revision",
              "design_link", "object_revision", "design_object", "link_type", "object_type", "project",
              "membership", "workspace", "app_user"]:
        op.execute(f"drop table if exists {t} cascade")
    op.execute("drop function if exists refuse_change()")
