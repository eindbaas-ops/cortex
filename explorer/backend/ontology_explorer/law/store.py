"""The law database: separate from the Explorer's own data.

It holds only public material that can be downloaded again, it can grow large, and other projects may want to read
it. So it is its own PostgreSQL database on the same server: an Explorer backup stays small, and restoring one leaves
the law alone.

Versions are kept on two time axes, as the official source does. `valid_*` is when a version applied. `visible_*` is
when that version was the published one: a retroactive change replaces an earlier version for the same days, and the
replaced version is still needed to know what a reader could have known at the time.

An article's text is stored once per distinct content. `expression_article` says which text each version of the law
contains, so 245 versions of the Awb share almost all their articles.
"""
from __future__ import annotations

from contextlib import contextmanager
from typing import Iterator

from sqlalchemy import create_engine, text
from sqlalchemy.engine import Connection, Engine, make_url

from ..db import database_url

SCHEMA_VERSION = 1
DDL = """
create table if not exists law_meta (key text primary key, value text not null);

create table if not exists regulation (
  id text primary key,                       -- BWBR0005537 or 32016R0679
  system text not null check (system in ('bwb','celex')),
  type text not null default '',
  title text not null default '',
  short_title text not null default '',
  abbreviations text[] not null default '{}',
  authority text not null default '',
  areas text[] not null default '{}',
  source_url text not null,
  notes jsonb not null default '{}'::jsonb,
  checked_at timestamptz not null default now()
);
create index if not exists regulation_abbr on regulation using gin (abbreviations);

create table if not exists expression (
  id bigint generated always as identity primary key,
  regulation_id text not null references regulation(id) on delete cascade,
  label text not null,                       -- 2026-12-17_0 (BWB) or 02016R0679-20160504 (consolidated EU text)
  valid_from date not null, valid_to date not null,
  visible_from date not null, visible_to date not null,
  authentic boolean not null default true,
  sha512 text not null default '', bytes bigint, url text not null,
  verified boolean,                          -- the download matched the checksum the source publishes; null: it cannot be compared
  loaded_at timestamptz,                     -- null: known to exist, text not downloaded yet
  coverage real,                             -- share of the source's text that ended up in an article or other part
  unique (regulation_id, label)
);
create index if not exists expression_dates on expression (regulation_id, valid_from, valid_to);

create table if not exists article (
  id bigint generated always as identity primary key,
  regulation_id text not null references regulation(id) on delete cascade,
  content_hash text not null,
  kind text not null,                        -- artikel, bijlage, overweging, aanhef, tekst ...
  number text not null default '',
  label text not null default '', heading text not null default '',
  status text not null default 'goed',       -- goed, vervallen (repealed), ...
  since date,                                -- the source's own date for this wording
  published_in text not null default '',     -- Stb.2020-262
  parts jsonb not null,                      -- [{ref:"1/a", label:"a.", text, level}] or {cells:[...]} for table rows
  body text not null,
  refs jsonb not null default '[]'::jsonb,   -- links the legislator made: [{ref, text}]
  compounds text not null default '',        -- 'bezwaar- of beroepschrift' also has to be found as bezwaarschrift
  tsv tsvector generated always as (to_tsvector('dutch', heading || ' ' || body || ' ' || compounds)) stored,
  unique (regulation_id, content_hash)
);
create index if not exists article_number on article (regulation_id, number);
create index if not exists article_tsv on article using gin (tsv);
create index if not exists article_refs on article using gin (refs jsonb_path_ops);

create table if not exists section (id bigint generated always as identity primary key, path text not null unique);

create table if not exists expression_article (
  expression_id bigint not null references expression(id) on delete cascade,
  position integer not null,
  article_id bigint not null references article(id) on delete cascade,
  section_id bigint references section(id),
  primary key (expression_id, position)
);
create index if not exists expression_article_article on expression_article (article_id);

create table if not exists decision (
  ecli text primary key, title text not null default '', court text not null default '', decided date, published date,
  case_number text not null default '', procedure text not null default '', areas text[] not null default '{}',
  summary text not null default '', body text not null default '', url text not null, modified text not null default '',
  loaded_at timestamptz not null default now(),
  tsv tsvector generated always as (to_tsvector('dutch', left(summary || ' ' || body, 400000))) stored
);
create index if not exists decision_tsv on decision using gin (tsv);
create index if not exists decision_decided on decision (decided desc);
create table if not exists decision_ref (
  ecli text not null references decision(ecli) on delete cascade,
  regulation_id text not null, number text not null default '',
  origin text not null check (origin in ('metadata','text')),  -- given by the court, or recognised in the text by us
  quote text not null default '',
  primary key (ecli, regulation_id, number)
);
create index if not exists decision_ref_law on decision_ref (regulation_id, number);
"""

_engine: Engine | None = None
_ready = False


def _url():
    u = make_url(database_url())
    return u.set(database=(u.database or "explorer") + "_law")


def engine() -> Engine:
    global _engine
    if _engine is None:
        _engine = create_engine(_url(), pool_pre_ping=True, pool_size=5, max_overflow=5)
    return _engine


def reset() -> None:
    global _engine, _ready
    if _engine is not None:
        _engine.dispose()
    _engine, _ready = None, False


def ensure() -> None:
    """Create the database and its tables when they are missing. Safe to call every time."""
    global _ready
    if _ready:
        return
    u = _url()
    admin = create_engine(u.set(database="postgres"), isolation_level="AUTOCOMMIT")
    try:
        with admin.connect() as c:
            if not c.execute(text("select 1 from pg_database where datname=:n"), {"n": u.database}).first():
                c.execute(text(f'create database "{u.database}"'))
    finally:
        admin.dispose()
    with engine().begin() as c:
        c.execute(text("select pg_advisory_xact_lock(71042)"))
        c.exec_driver_sql(DDL)
        c.execute(text("insert into law_meta(key, value) values ('schema_version', :v) on conflict (key) do nothing"),
                  {"v": str(SCHEMA_VERSION)})
    _ready = True


@contextmanager
def tx() -> Iterator[Connection]:
    ensure()
    with engine().begin() as conn:
        yield conn
