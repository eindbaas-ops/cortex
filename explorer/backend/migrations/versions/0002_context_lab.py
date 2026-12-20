"""Context-engineering lab and model library.

Adds, without changing existing rows:
- the 'knowledge' and 'modeling' object families, a 'restricted' visibility and per-object grants;
- service identities and simulated personas on app_user;
- source passages (per source revision), retrieval runs, saved comparisons and saved answers;
- guided-practice attempts and lab events (learning records, separate from approval);
- fixture ingestion connectors, runs and items;
- a held-out evaluation key in its own schema (lab_key), never read by retrieval;
- onboarding sessions (solo simulation vs observed, with consent);
- model approvals for the model library (append-only).

Recovery: `alembic downgrade 0001_core` drops only what this revision added. Tested on a disposable database
(tests/test_migrations.py).

Revision ID: 0002_context_lab
"""
from alembic import op

revision = "0002_context_lab"
down_revision = "0001_core"
branch_labels = None
depends_on = None

SQL = r"""
alter table object_type drop constraint object_type_family_check;
alter table object_type add constraint object_type_family_check
  check (family in ('business','engineering','research','automation','data','knowledge','modeling'));

alter table design_object drop constraint design_object_visibility_check;
alter table design_object add constraint design_object_visibility_check
  check (visibility in ('project','private','restricted'));

alter table app_user add column kind text not null default 'person' check (kind in ('person','service'));
alter table app_user add column simulated boolean not null default false;
alter table app_user add column role_label text not null default '';

-- Grants make a restricted object readable by a named user or service identity.
create table object_grant (
  id          uuid primary key default gen_random_uuid(),
  object_id   uuid not null references design_object(id) on delete cascade,
  user_id     uuid not null references app_user(id),
  purpose     text not null default '',
  granted_by  uuid references app_user(id),
  granted_at  timestamptz not null default now(),
  revoked_at  timestamptz,
  revoked_by  uuid references app_user(id),
  revoke_reason text not null default ''
);
create unique index object_grant_live on object_grant(object_id, user_id) where revoked_at is null;

-- Passages belong to one revision of a source object; older revisions stay resolvable.
create table source_passage (
  id           uuid primary key default gen_random_uuid(),
  object_id    uuid not null references design_object(id) on delete cascade,
  revision_no  integer not null,
  ordinal      integer not null,
  locator      text not null default '',
  heading      text not null default '',
  body         text not null,
  lang         text not null default 'en' check (lang in ('en','nl')),
  content_sha256 text not null,
  ingestion_run_id uuid,
  created_at   timestamptz not null default now(),
  unique (object_id, revision_no, ordinal)
);
create index source_passage_obj on source_passage(object_id, revision_no);

create table retrieval_run (
  id          uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references workspace(id) on delete cascade,
  project_id  uuid not null references project(id) on delete cascade,
  actor_id    uuid references app_user(id),
  as_user_id  uuid references app_user(id),
  query       text not null,
  as_of       date not null,
  label       text not null default '',
  config      jsonb not null default '{}'::jsonb,
  result      jsonb not null,
  latency_ms  numeric not null default 0,
  created_at  timestamptz not null default now()
);
create index retrieval_run_project on retrieval_run(project_id, created_at desc);

create table retrieval_comparison (
  id          uuid primary key default gen_random_uuid(),
  project_id  uuid not null references project(id) on delete cascade,
  before_run_id uuid not null references retrieval_run(id) on delete cascade,
  after_run_id  uuid not null references retrieval_run(id) on delete cascade,
  note        text not null default '',
  created_by  uuid references app_user(id),
  created_at  timestamptz not null default now()
);

-- A saved answer cites exact source revisions; staleness is computed against current revisions and access.
create table answer_record (
  id          uuid primary key default gen_random_uuid(),
  project_id  uuid not null references project(id) on delete cascade,
  question    text not null,
  as_user_id  uuid references app_user(id),
  run_id      uuid references retrieval_run(id) on delete set null,
  answer      jsonb not null,
  cited       jsonb not null default '[]'::jsonb,
  workflow    text not null default '',
  validated_at timestamptz not null default now(),
  validated_by uuid references app_user(id),
  created_at  timestamptz not null default now()
);

create table exercise_attempt (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references workspace(id) on delete cascade,
  project_id   uuid not null references project(id) on delete cascade,
  user_id      uuid not null references app_user(id),
  exercise_key text not null,
  scenario_key text not null default 'primary',
  status       text not null default 'in_progress' check (status in ('in_progress','submitted','reviewed')),
  started_at   timestamptz not null default now(),
  submitted_at timestamptz,
  rationale    text not null default '',
  hints_used   integer[] not null default '{}',
  assistance   text not null default '',
  next_improvement text not null default '',
  checks       jsonb not null default '[]'::jsonb,
  artefacts    jsonb not null default '[]'::jsonb,
  critique     jsonb,
  reviewer_id  uuid references app_user(id),
  review       jsonb,
  reviewed_at  timestamptz
);
create index exercise_attempt_user on exercise_attempt(project_id, user_id, exercise_key);

create table lab_event (
  id          uuid primary key default gen_random_uuid(),
  project_id  uuid not null references project(id) on delete cascade,
  user_id     uuid references app_user(id),
  attempt_id  uuid references exercise_attempt(id) on delete set null,
  kind        text not null,
  payload     jsonb not null default '{}'::jsonb,
  created_at  timestamptz not null default now()
);
create index lab_event_kind on lab_event(project_id, kind, created_at desc);

create table ingest_connector (
  id          uuid primary key default gen_random_uuid(),
  project_id  uuid not null references project(id) on delete cascade,
  kind        text not null check (kind in ('slack','gong','drive','notion','webhook')),
  label       text not null,
  credential_state text not null default 'valid' check (credential_state in ('valid','revoked')),
  faults      jsonb not null default '{}'::jsonb,
  cursor      text not null default '',
  fixture     text not null default '',
  simulated   boolean not null default true,
  created_at  timestamptz not null default now(),
  unique (project_id, kind, label)
);

create table ingest_run (
  id          uuid primary key default gen_random_uuid(),
  connector_id uuid not null references ingest_connector(id) on delete cascade,
  mode        text not null check (mode in ('preview','sync','replay')),
  started_at  timestamptz not null default now(),
  finished_at timestamptz,
  stats       jsonb not null default '{}'::jsonb,
  log         jsonb not null default '[]'::jsonb,
  actor_id    uuid references app_user(id)
);

create table ingest_item (
  id          uuid primary key default gen_random_uuid(),
  connector_id uuid not null references ingest_connector(id) on delete cascade,
  external_id text not null,
  external_revision text not null,
  content_sha256 text not null default '',
  object_id   uuid references design_object(id) on delete set null,
  status      text not null check (status in ('imported','duplicate','conflict','deleted','failed','skipped')),
  error_code  text not null default '',
  error       text not null default '',
  attempts    integer not null default 0,
  payload     jsonb not null default '{}'::jsonb,
  last_run_id uuid references ingest_run(id) on delete set null,
  updated_at  timestamptz not null default now(),
  unique (connector_id, external_id, external_revision)
);

create schema if not exists lab_key;
create table lab_key.eval_question (
  id          uuid primary key default gen_random_uuid(),
  project_id  uuid not null references public.project(id) on delete cascade,
  key         text not null,
  question    text not null,
  lang        text not null default 'en',
  category    text not null,
  as_user     text not null,
  as_of       date,
  expected_source_ids text[] not null default '{}',
  forbidden_source_ids text[] not null default '{}',
  expect_abstain boolean not null default false,
  expected_answer text not null default '',
  rubric      text not null default '',
  unique (project_id, key)
);

create table eval_run (
  id          uuid primary key default gen_random_uuid(),
  project_id  uuid not null references project(id) on delete cascade,
  label       text not null,
  config      jsonb not null default '{}'::jsonb,
  metrics     jsonb not null,
  results     jsonb not null,
  created_by  uuid references app_user(id),
  created_at  timestamptz not null default now()
);

create table onboarding_session (
  id          uuid primary key default gen_random_uuid(),
  project_id  uuid not null references project(id) on delete cascade,
  mode        text not null check (mode in ('solo_simulation','observed')),
  consent     boolean not null default false,
  participant_code text not null default '',
  started_at  timestamptz not null default now(),
  duration_s  integer,
  completed   boolean not null default false,
  errors      integer not null default 0,
  questions   text[] not null default '{}',
  assistance  text[] not null default '{}',
  tasks       jsonb not null default '[]'::jsonb,
  recorded_by uuid references app_user(id),
  check (mode = 'solo_simulation' or consent)
);

-- Manual diagram layouts per model and perspective. Geometry only: never a revision of meaning.
create table model_layout (
  object_id   uuid not null references design_object(id) on delete cascade,
  perspective text not null,
  positions   jsonb not null default '{}'::jsonb,
  updated_by  uuid references app_user(id),
  updated_at  timestamptz not null default now(),
  primary key (object_id, perspective)
);

-- Approval of a model library revision. Append-only.
create table model_approval (
  id          uuid primary key default gen_random_uuid(),
  object_id   uuid not null references design_object(id) on delete cascade,
  revision_no integer not null,
  content_sha256 text not null,
  reason      text not null check (length(reason) > 0),
  approved_by uuid references app_user(id),
  approved_at timestamptz not null default now(),
  unique (object_id, revision_no)
);
create trigger model_approval_immutable before update or delete on model_approval for each row
  when (pg_trigger_depth() = 0 and current_setting('explorer.allow_purge', true) is distinct from 'on')
  execute function refuse_change();
"""


def upgrade():
    op.execute(SQL)


def downgrade():
    op.execute("drop table if exists model_layout, model_approval, onboarding_session, eval_run, ingest_item, ingest_run, "
               "ingest_connector, lab_event, exercise_attempt, answer_record, retrieval_comparison, retrieval_run, "
               "source_passage, object_grant cascade")
    op.execute("drop schema if exists lab_key cascade")
    op.execute("alter table app_user drop column if exists role_label, drop column if exists simulated, "
               "drop column if exists kind")
    op.execute("set local explorer.allow_purge = 'on'")
    op.execute("delete from design_object where visibility='restricted' or type_key in "
               "(select key from object_type where family in ('knowledge','modeling'))")
    op.execute("alter table design_object drop constraint design_object_visibility_check")
    op.execute("alter table design_object add constraint design_object_visibility_check "
               "check (visibility in ('project','private'))")
    lab_links = ("('broader','related','classified_as','extracted_from','cites','supersedes_source','duplicate_of',"
                 "'owned_by','stewarded_by','located_in','supplied_by','requires_approval_from','evidenced_by','governs',"
                 "'model_depends_on','models','answers_from')")
    # Links of these types exist once the lab or the library has been used; they go before their types do.
    op.execute(f"delete from design_link where type_key in {lab_links}")
    op.execute(f"delete from link_type where key in {lab_links}")
    op.execute("delete from object_type where family in ('knowledge','modeling')")
    op.execute("alter table object_type drop constraint object_type_family_check")
    op.execute("alter table object_type add constraint object_type_family_check "
               "check (family in ('business','engineering','research','automation','data'))")
