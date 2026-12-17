import CortexDomain
import CortexStore
import Foundation

/// Two-way bridge between CORTEX and an Obsidian vault (or any folder of Markdown).
///
/// Export layout: `<folder>/<Area>/<Kind plural>/<Title>.md`, one file per record, with
/// Obsidian properties as YAML frontmatter and relationships as `[[wikilinks]]`.
/// Import accepts those files back (matched by `cortex_id`) and also plain Obsidian notes:
/// kind comes from the `kind` property or the parent folder name, otherwise it becomes a Note;
/// `tags` and inline `#tags` become tags; `[[wikilinks]]` become relationships.
public struct MarkdownBridge {
    public let store: RecordStore

    public init(store: RecordStore) { self.store = store }

    static let connectionsStart = "<!-- cortex:connections -->"
    static let connectionsEnd = "<!-- /cortex:connections -->"
    static let reservedKeys: Set<String> = [
        "cortex_id", "kind", "title", "status", "priority", "due", "pinned", "tags",
        "created", "updated", "cortex_links", "related", "epistemic", "origin", "verified",
    ]

    // MARK: Export

    public struct ExportReport: Sendable {
        public var written = 0
        public var moved = 0
        public var folder: URL
    }

    @discardableResult
    public func export(to folder: URL) throws -> ExportReport {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var report = ExportReport(folder: folder)

        // Files from an earlier export, so renamed records replace rather than duplicate them.
        var existing: [RecordID: URL] = [:]
        for url in Self.markdownFiles(in: folder) {
            if let text = try? String(contentsOf: url, encoding: .utf8),
               let id = Frontmatter.split(text).0["cortex_id"]?.string {
                existing[id] = url
            }
        }

        let records = try store.records()
        let fileNames = Self.uniqueFileNames(for: records)
        let links = try store.links()

        for record in records {
            let dir = folder
                .appendingPathComponent(record.kind.area.title, isDirectory: true)
                .appendingPathComponent(record.kind.pluralTitle, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(fileNames[record.id]! + ".md")

            let outgoing = links.filter { $0.fromID == record.id }
            let incoming = links.filter { $0.toID == record.id }
            let text = render(record, outgoing: outgoing, incoming: incoming, fileNames: fileNames)
            try text.write(to: url, atomically: true, encoding: .utf8)
            report.written += 1

            if let old = existing[record.id], old.standardizedFileURL != url.standardizedFileURL {
                try? fm.removeItem(at: old)
                report.moved += 1
            }
        }
        return report
    }

    public func render(_ r: Record, outgoing: [Link] = [], incoming: [Link] = [],
                       fileNames: [RecordID: String] = [:]) -> String {
        var fm = Frontmatter()
        fm["cortex_id"] = .scalar(r.id)
        fm["kind"] = .scalar(r.kind.rawValue)
        fm["title"] = .scalar(r.title)
        fm["status"] = .scalar(r.status)
        if r.priority > 0 { fm["priority"] = .scalar(String(r.priority)) }
        if let due = r.dueDate { fm["due"] = .scalar(Self.day.string(from: due)) }
        if r.pinned { fm["pinned"] = .scalar("true") }
        if let e = r.epistemic { fm["epistemic"] = .scalar(e.rawValue) }
        if r.origin != "user" { fm["origin"] = .scalar(r.origin) }
        if !r.verified { fm["verified"] = .scalar("false") }
        fm["tags"] = .list(r.tags)
        for spec in r.kind.fields { if let v = r.fields[spec.key], !v.isEmpty { fm[spec.key] = .scalar(v) } }
        for (k, v) in r.fields.sorted(by: { $0.key < $1.key }) where fm[k] == nil && !v.isEmpty && !Self.reservedKeys.contains(k) {
            fm[k] = .scalar(v)
        }
        func wikilink(_ id: RecordID) -> String? { fileNames[id].map { "[[\($0)]]" } }
        let related = (outgoing.map(\.toID) + incoming.map(\.fromID)).compactMap(wikilink)
        if !related.isEmpty { fm["related"] = .list(Array(NSOrderedSet(array: related)) as! [String]) }
        if !outgoing.isEmpty { fm["cortex_links"] = .list(outgoing.map { "\($0.relation.rawValue)|\($0.toID)" }) }
        fm["created"] = .scalar(Self.iso.string(from: r.createdAt))
        fm["updated"] = .scalar(Self.iso.string(from: r.updatedAt))

        let body = r.body.trimmingCharacters(in: .newlines)
        var text = fm.render() + (body.isEmpty ? "" : "\n" + body + "\n")
        let lines = outgoing.compactMap { l in wikilink(l.toID).map { "- \(l.relation.forward):: \($0)" } }
            + incoming.compactMap { l in wikilink(l.fromID).map { "- \(l.relation.inverse):: \($0)" } }
        if !lines.isEmpty {
            text += "\n\(Self.connectionsStart)\n## Connections\n" + lines.joined(separator: "\n") + "\n\(Self.connectionsEnd)\n"
        }
        return text
    }

    // MARK: Import

    public struct ImportReport: Sendable {
        public var created = 0
        public var updated = 0
        public var links = 0
        public var skipped: [String] = []
        public var titles: [String] = []
        public init() {}
    }

    /// How imported notes are classified and attached.
    public struct ImportOptions: Sendable {
        /// Kind for notes that say nothing about their kind (no `kind` property, no matching folder name).
        public var defaultKind: RecordKind = .note
        /// Connect every imported record to this record (e.g. a dossier or a course).
        public var linkTo: RecordID?
        public var relation: Relation = .partOf
        public var tags: [String] = []
        /// Report what would happen without writing anything.
        public var dryRun = false
        /// BibTeX: the person confirms the entries were checked against the originals.
        public var sourcesVerified = false
        public init(defaultKind: RecordKind = .note, linkTo: RecordID? = nil, relation: Relation = .partOf,
                    tags: [String] = [], dryRun: Bool = false, sourcesVerified: Bool = false) {
            self.sourcesVerified = sourcesVerified
            self.defaultKind = defaultKind
            self.linkTo = linkTo
            self.relation = relation
            self.tags = tags
            self.dryRun = dryRun
        }
    }

    @discardableResult
    public func importFolder(_ folder: URL, options: ImportOptions = ImportOptions()) throws -> ImportReport {
        let files = Self.markdownFiles(in: folder)
        var report = ImportReport()
        var parsed: [(record: Record, cortexLinks: [String], wikilinks: [String])] = []
        var idByFileName: [String: RecordID] = [:]

        try store.db.transaction {
            for url in files {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                    report.skipped.append(url.lastPathComponent)
                    continue
                }
                let relative = url.path.replacingOccurrences(of: folder.path, with: "")
                var item = parse(text, fileName: url.deletingPathExtension().lastPathComponent,
                                 folderName: url.deletingLastPathComponent().lastPathComponent,
                                 fallbackID: "md:" + relative.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased(),
                                 defaultKind: options.defaultKind)
                item.record.tags = Record.normalise(tags: item.record.tags + options.tags)
                if try store.record(item.record.id) != nil { report.updated += 1 } else { report.created += 1 }
                report.titles.append(item.record.title)
                guard !options.dryRun else { continue }
                try coerceWorkflowStatus(&item.record)
                try store.save(item.record, touch: false, reason: "import")
                if let target = options.linkTo, try store.link(item.record.id, to: target, as: options.relation) != nil {
                    report.links += 1
                }
                parsed.append(item)
                idByFileName[url.deletingPathExtension().lastPathComponent.lowercased()] = item.record.id
            }

            if options.dryRun { return }
            let titles = Dictionary(try store.records().map { ($0.title.lowercased(), $0.id) }, uniquingKeysWith: { a, _ in a })
            for item in parsed {
                for entry in item.cortexLinks {
                    let parts = entry.split(separator: "|", maxSplits: 1).map(String.init)
                    guard parts.count == 2, try store.record(parts[1]) != nil else { continue }
                    if try store.link(item.record.id, to: parts[1], as: Relation(rawValue: parts[0]) ?? .related) != nil {
                        report.links += 1
                    }
                }
                for target in item.wikilinks {
                    let key = target.lowercased()
                    guard let to = idByFileName[key] ?? titles[key], to != item.record.id else { continue }
                    if try store.link(item.record.id, to: to, as: .related) != nil { report.links += 1 }
                }
            }
        }
        store.onChange?()
        return report
    }

    public func importFile(_ url: URL) throws -> Record {
        let text = try String(contentsOf: url, encoding: .utf8)
        let item = parse(text, fileName: url.deletingPathExtension().lastPathComponent,
                         folderName: url.deletingLastPathComponent().lastPathComponent,
                         fallbackID: UUID().uuidString.lowercased())
        var record = item.record
        try coerceWorkflowStatus(&record)
        return try store.save(record, touch: false, reason: "import")
    }

    /// Imported files cannot approve or publish a manuscript: a locked status is only kept if the
    /// stored manuscript already has it (and then editing rules apply), otherwise it becomes Review.
    func coerceWorkflowStatus(_ r: inout Record) throws {
        guard r.kind == .manuscript, !Workflow.manual.contains(r.status) else { return }
        let existing = try store.record(r.id)
        if existing?.status != r.status { r.status = existing?.status ?? Workflow.review }
    }

    func parse(_ text: String, fileName: String, folderName: String, fallbackID: String, defaultKind: RecordKind = .note)
        -> (record: Record, cortexLinks: [String], wikilinks: [String]) {
        let (fm, rawBody) = Frontmatter.split(text)
        var body = Self.stripConnections(rawBody)

        let kind = fm["kind"]?.string.flatMap { RecordKind(rawValue: $0) ?? RecordKind(loose: $0) }
            ?? RecordKind(loose: folderName)
            ?? defaultKind
        let title = fm["title"]?.string ?? fileName
        if let first = body.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first,
           first.trimmingCharacters(in: .whitespaces) == "# \(title)" {
            body = String(body.dropFirst(first.count)).trimmingCharacters(in: .newlines)
        }
        body = body.trimmingCharacters(in: .newlines)

        var fields: [String: String] = [:]
        for key in fm.keys where !Self.reservedKeys.contains(key) {
            if let v = fm[key] {
                switch v {
                case .scalar(let s): fields[key] = s
                case .list(let l): fields[key] = l.joined(separator: ", ")
                }
            }
        }

        let status = fm["status"]?.string.flatMap { s in kind.statuses.first { $0.lowercased() == s.lowercased() } }
        var record = Record(
            id: fm["cortex_id"]?.string ?? fallbackID,
            kind: kind,
            title: title,
            body: body,
            status: status,
            priority: fm["priority"]?.string.flatMap { Int($0) }.map { min(max($0, 0), 3) } ?? 0,
            dueDate: fm["due"]?.string.flatMap { QuickCapture.parseDate(String($0.prefix(10))) },
            fields: fields,
            tags: (fm["tags"]?.list ?? []) + QuickCapture.inlineTags(in: body),
            pinned: fm["pinned"]?.string?.lowercased() == "true",
            createdAt: fm["created"]?.string.flatMap(Self.parseISO) ?? Date(),
            updatedAt: fm["updated"]?.string.flatMap(Self.parseISO) ?? Date(),
            epistemic: fm["epistemic"]?.string.map { Epistemic(rawValue: $0) },
            origin: fm["origin"]?.string ?? "import",
            verified: fm["verified"]?.string?.lowercased() != "false"
        )
        if record.kind == .manuscript, !Workflow.statuses.contains(record.status) { record.status = Workflow.draft }
        return (record, fm["cortex_links"]?.list ?? [], Self.wikilinks(in: body))
    }

    // MARK: Helpers

    static func stripConnections(_ body: String) -> String {
        guard let start = body.range(of: connectionsStart),
              let end = body.range(of: connectionsEnd, range: start.upperBound..<body.endIndex) else { return body }
        var out = body
        out.removeSubrange(start.lowerBound..<end.upperBound)
        return out
    }

    /// Targets of `[[Target]]`, `[[Target|alias]]` and `[[Target#heading]]`.
    public static func wikilinks(in text: String) -> [String] {
        var result: [String] = []
        var rest = text[...]
        while let open = rest.range(of: "[["), let close = rest.range(of: "]]", range: open.upperBound..<rest.endIndex) {
            let inner = rest[open.upperBound..<close.lowerBound]
            let target = inner.split(whereSeparator: { $0 == "|" || $0 == "#" }).first.map(String.init) ?? ""
            let name = (target as NSString).lastPathComponent.replacingOccurrences(of: ".md", with: "")
            if !name.isEmpty, !result.contains(name) { result.append(name) }
            rest = rest[close.upperBound...]
        }
        return result
    }

    static func markdownFiles(in folder: URL) -> [URL] {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles]) else { return [] }
        return e.compactMap { $0 as? URL }
            .filter { $0.pathExtension.lowercased() == "md" }
            .sorted { $0.path < $1.path }
    }

    static func uniqueFileNames(for records: [Record]) -> [RecordID: String] {
        var used = Set<String>()
        var names: [RecordID: String] = [:]
        for r in records.sorted(by: { $0.createdAt < $1.createdAt }) {
            var base = sanitise(r.title)
            if base.isEmpty { base = "Untitled" }
            var name = base
            if used.contains(name.lowercased()) { name = "\(base) (\(r.id.prefix(6)))" }
            used.insert(name.lowercased())
            names[r.id] = name
        }
        return names
    }

    public static func sanitise(_ title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|#^[]")
        return String(title.unicodeScalars.map { forbidden.contains($0) ? " " : Character($0) })
            .split(separator: " ").joined(separator: " ")
            .prefix(120).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }

    static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static let iso: ISO8601DateFormatter = ISO8601DateFormatter()

    static func parseISO(_ s: String) -> Date? {
        iso.date(from: s) ?? QuickCapture.parseDate(String(s.prefix(10)))
    }
}
