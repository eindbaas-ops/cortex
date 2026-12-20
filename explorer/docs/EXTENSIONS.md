# Extending the Explorer

## Add an object type

1. In `backend/ontology_explorer/registry.py`, add an `ObjectType` to `OBJECT_TYPES`: key, family
   (business / engineering / data / research / automation), label, ID prefix (e.g. `RSK`), a JSON Schema
   for `attributes` built with `schema({...})` (which merges `COMMON`: description, reason, open questions,
   illustrative/simulated flags, tags; `additionalProperties: false`), and the inspector's primary fields.
2. Add the new key to the `source_types` / `target_types` of each `LinkType` it may take part in.
3. Restart. `sync_registry` writes the registry to the database at start. No migration is needed.
4. Exports follow the link types in `SPEC_LINKS` from the feature; impact follows the `INBOUND`/`OUTBOUND`
   sets in `core.impact`. Add to those only if the new type should travel with a spec or carry impact.

## Add a link type

Add a `LinkType` to `LINK_TYPES` with label, inverse label, description, permitted source and target
types, and `acyclic=True` if cycles must be flagged. The map only offers link types permitted between the
two types being connected, and the server refuses anything else (`link_not_permitted`).

## Add a catalogue adapter

Implement `inspect_<engine>(…) -> (content, meta, migration_ref)` in `catalog.py` returning the normalised
snapshot shape in `examples/metadata-snapshot-example.json`. Rules: read-only connection, metadata only,
no row sampling, credentials only from an environment variable named in `catalog_source.dsn_env`.

## Planned, not built

- **Custodian**: an agent submits objects/links with `status='proposed'` and `source_ref` entries; the
  Review view lists them; acceptance is an ordinary revision by the person. No agent writes `open` or
  approves a baseline.
- **Model settings**: per-workspace provider choice, off by default, Ollama local first. The core must keep
  working with every model stopped.
- **iPad import**: a file contract (`explorer.capture/v1`: title, type, text, source, captured_at) imported
  as draft objects through the same validation as the API.
- **Composer**: replace the fixture contract with Composer's real selection payload once its code is in Git.
