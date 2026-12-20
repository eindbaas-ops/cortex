import CortexDomain
import Foundation

extension RecordStore {
    /// Brings the schema up to `schemaVersion`. An existing database is copied to
    /// `Backups/` before it is changed, so a migration can always be undone by hand.
    func migrate() throws {
        let version = try db.query("PRAGMA user_version").first?["user_version"]?.int ?? 0
        guard version < Self.schemaVersion else { return }

        if version >= 1, db.path != ":memory:" {
            let dir = supportDirectory.appendingPathComponent("Backups", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
            let url = dir.appendingPathComponent("cortex-v\(version)-before-migration-\(stamp).sqlite")
            try db.execute("VACUUM INTO ?", [.text(url.path)])
            migrationBackup = url
        }

        try db.transaction {
            if version < 1 { try migrateToV1() }
            if version < 2 { try migrateToV2() }
            if version < 3 { try migrateToV3() }
            try db.execute("PRAGMA user_version = \(Self.schemaVersion)")
        }
    }

    private func migrateToV1() throws {
        try db.executeScript("""
        CREATE TABLE IF NOT EXISTS records (
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            title TEXT NOT NULL,
            body TEXT NOT NULL DEFAULT '',
            status TEXT NOT NULL DEFAULT '',
            priority INTEGER NOT NULL DEFAULT 0,
            due_date REAL,
            fields TEXT NOT NULL DEFAULT '{}',
            pinned INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS records_kind ON records(kind, updated_at DESC);
        CREATE INDEX IF NOT EXISTS records_due ON records(due_date) WHERE due_date IS NOT NULL;
        CREATE TABLE IF NOT EXISTS tags (
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL UNIQUE COLLATE NOCASE
        );
        CREATE TABLE IF NOT EXISTS record_tags (
            record_id TEXT NOT NULL REFERENCES records(id) ON DELETE CASCADE,
            tag_id INTEGER NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
            PRIMARY KEY (record_id, tag_id)
        );
        CREATE TABLE IF NOT EXISTS links (
            id TEXT PRIMARY KEY,
            from_id TEXT NOT NULL REFERENCES records(id) ON DELETE CASCADE,
            to_id TEXT NOT NULL REFERENCES records(id) ON DELETE CASCADE,
            relation TEXT NOT NULL,
            created_at REAL NOT NULL,
            UNIQUE (from_id, to_id, relation)
        );
        CREATE INDEX IF NOT EXISTS links_to ON links(to_id);
        CREATE VIRTUAL TABLE IF NOT EXISTS records_fts USING fts5(
            record_id UNINDEXED, title, body, extra,
            tokenize = 'unicode61 remove_diacritics 2'
        );
        """)
    }

    /// CORTEX 2.0: evidence model, revision history, attachments, agent proposals, publishing.
    /// v3: publication receipts and confirmation, agent requests. Adds tables and nullable
    /// columns only; no existing row changes.
    private func migrateToV3() throws {
        try db.executeScript("""
        CREATE TABLE publication_receipts (
            receipt_id TEXT PRIMARY KEY,
            record_id TEXT NOT NULL,
            article_id TEXT NOT NULL,
            revision INTEGER NOT NULL,
            payload_sha256 TEXT NOT NULL,
            status TEXT NOT NULL,
            url TEXT NOT NULL DEFAULT '',
            received_at TEXT NOT NULL DEFAULT '',
            persisted INTEGER NOT NULL DEFAULT 0,
            via TEXT NOT NULL DEFAULT '',
            confirmed_at REAL NOT NULL
        );
        CREATE INDEX publication_receipts_record ON publication_receipts(record_id, revision DESC);
        ALTER TABLE publications ADD COLUMN pending_key TEXT;
        ALTER TABLE publications ADD COLUMN pending_sha TEXT;
        ALTER TABLE publications ADD COLUMN pending_revision INTEGER;
        ALTER TABLE publications ADD COLUMN pending_since REAL;
        CREATE TABLE agent_requests (
            id TEXT PRIMARY KEY,
            instruction TEXT NOT NULL,
            context TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT 'open',
            agent TEXT NOT NULL DEFAULT '',
            note TEXT NOT NULL DEFAULT '',
            created_at REAL NOT NULL,
            closed_at REAL
        );
        CREATE INDEX agent_requests_status ON agent_requests(status, created_at DESC);
        ALTER TABLE proposals ADD COLUMN request_id TEXT;
        """)
    }

    private func migrateToV2() throws {
        try db.executeScript("""
        ALTER TABLE records ADD COLUMN version INTEGER NOT NULL DEFAULT 1;
        ALTER TABLE records ADD COLUMN epistemic TEXT;
        ALTER TABLE records ADD COLUMN origin TEXT NOT NULL DEFAULT 'user';
        ALTER TABLE records ADD COLUMN verified INTEGER NOT NULL DEFAULT 1;
        ALTER TABLE links ADD COLUMN strength TEXT;
        ALTER TABLE links ADD COLUMN locator TEXT NOT NULL DEFAULT '';
        ALTER TABLE links ADD COLUMN note TEXT NOT NULL DEFAULT '';
        ALTER TABLE links ADD COLUMN origin TEXT NOT NULL DEFAULT 'user';

        CREATE TABLE revisions (
            id TEXT PRIMARY KEY,
            record_id TEXT NOT NULL,
            version INTEGER NOT NULL,
            kind TEXT NOT NULL,
            title TEXT NOT NULL,
            body TEXT NOT NULL,
            status TEXT NOT NULL,
            fields TEXT NOT NULL DEFAULT '{}',
            reason TEXT NOT NULL,
            label TEXT NOT NULL DEFAULT '',
            author TEXT NOT NULL DEFAULT 'user',
            word_count INTEGER NOT NULL DEFAULT 0,
            links TEXT,
            created_at REAL NOT NULL
        );
        CREATE INDEX revisions_record ON revisions(record_id, created_at DESC);

        CREATE TABLE attachments (
            id TEXT PRIMARY KEY,
            record_id TEXT NOT NULL REFERENCES records(id) ON DELETE CASCADE,
            filename TEXT NOT NULL,
            mime TEXT NOT NULL,
            bytes INTEGER NOT NULL,
            sha256 TEXT NOT NULL,
            extracted_text TEXT,
            created_at REAL NOT NULL
        );
        CREATE INDEX attachments_record ON attachments(record_id);

        CREATE TABLE proposals (
            id TEXT PRIMARY KEY,
            agent TEXT NOT NULL,
            action TEXT NOT NULL,
            target_id TEXT,
            payload TEXT NOT NULL,
            rationale TEXT NOT NULL DEFAULT '',
            status TEXT NOT NULL DEFAULT 'pending',
            created_at REAL NOT NULL,
            decided_at REAL,
            result TEXT NOT NULL DEFAULT ''
        );
        CREATE INDEX proposals_status ON proposals(status, created_at);

        CREATE TABLE publications (
            record_id TEXT PRIMARY KEY REFERENCES records(id) ON DELETE CASCADE,
            approved_revision TEXT,
            approved_at REAL,
            revision_number INTEGER NOT NULL DEFAULT 0,
            published_revision TEXT,
            published_at REAL,
            public_url TEXT,
            first_published_at REAL
        );

        CREATE TABLE publication_events (
            id TEXT PRIMARY KEY,
            record_id TEXT NOT NULL,
            revision_number INTEGER NOT NULL,
            action TEXT NOT NULL,
            mode TEXT NOT NULL,
            idempotency_key TEXT NOT NULL,
            payload_sha256 TEXT NOT NULL,
            http_status INTEGER,
            message TEXT NOT NULL DEFAULT '',
            created_at REAL NOT NULL
        );
        CREATE INDEX publication_events_record ON publication_events(record_id, created_at DESC);

        CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        """)
        for kind in RecordKind.allCases {
            guard let e = kind.defaultEpistemic else { continue }
            try db.execute("UPDATE records SET epistemic = ? WHERE kind = ? AND epistemic IS NULL",
                           [.text(e.rawValue), .text(kind.rawValue)])
        }
        // Rebuild the search index so it includes the evidence classification.
        try db.execute("DELETE FROM records_fts")
        for r in try fetch("SELECT * FROM records") { try reindex(r) }
    }
}
