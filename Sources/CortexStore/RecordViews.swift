import CortexDomain
import Foundation

/// A column of the record grid, written as a short id so saved views stay readable:
/// `title`, `status`, `tags`… for record properties, `f:<key>` for a kind's field,
/// `l:<relation>` for linked records.
public enum GridColumn: Hashable, Sendable, Identifiable {
    case title, kind, status, tags, priority, due, updated, verified, epistemic, origin
    case field(String)
    case links(Relation)

    public init?(id: String) {
        if id.hasPrefix("f:") { self = .field(String(id.dropFirst(2))); return }
        if id.hasPrefix("l:") { guard let r = Relation(rawValue: String(id.dropFirst(2))) else { return nil }; self = .links(r); return }
        switch id {
        case "title": self = .title
        case "kind": self = .kind
        case "status": self = .status
        case "tags": self = .tags
        case "priority": self = .priority
        case "due": self = .due
        case "updated": self = .updated
        case "verified": self = .verified
        case "epistemic": self = .epistemic
        case "origin": self = .origin
        default: return nil
        }
    }

    public var id: String {
        switch self {
        case .title: "title"
        case .kind: "kind"
        case .status: "status"
        case .tags: "tags"
        case .priority: "priority"
        case .due: "due"
        case .updated: "updated"
        case .verified: "verified"
        case .epistemic: "epistemic"
        case .origin: "origin"
        case .field(let k): "f:" + k
        case .links(let r): "l:" + r.rawValue
        }
    }

    public static let core: [GridColumn] = [.title, .kind, .status, .tags, .priority, .due, .updated, .verified, .epistemic, .origin]

    /// The columns that make sense for these kinds: properties, their fields, and the relations.
    public static func available(for kinds: [RecordKind]) -> [GridColumn] {
        var seen = Set<String>()
        var fields: [GridColumn] = []
        for k in kinds { for f in k.fields where seen.insert(f.key).inserted { fields.append(.field(f.key)) } }
        return core + fields + Relation.research.map { .links($0) } + [.links(.involves), .links(.validates)]
    }

    public static func defaults(for kinds: [RecordKind]) -> [GridColumn] {
        let fields = kinds.count == 1 ? kinds[0].fields.prefix(3).map { GridColumn.field($0.key) } : []
        return [.title, .status] + (kinds.count > 1 ? [.kind] : []) + fields + [.tags, .links(.partOf), .updated]
    }

    public func title(for kinds: [RecordKind]) -> String {
        switch self {
        case .title: "Title"
        case .kind: "Kind"
        case .status: "Status"
        case .tags: "Tags"
        case .priority: "Priority"
        case .due: "Due"
        case .updated: "Updated"
        case .verified: "Verified"
        case .epistemic: "Classification"
        case .origin: "Origin"
        case .field(let k): kinds.lazy.flatMap(\.fields).first { $0.key == k }?.label ?? k
        case .links(let r): r.forward.prefix(1).uppercased() + r.forward.dropFirst()
        }
    }

    public var isEditable: Bool {
        switch self {
        case .kind, .updated, .origin: false
        default: true
        }
    }
}

/// A saved way of looking at records: columns, filter, grouping, sorting and layout.
public struct SavedView: Codable, Hashable, Sendable, Identifiable {
    public enum Layout: String, Codable, Sendable, CaseIterable, Identifiable {
        case grid, gallery, kanban
        public var id: String { rawValue }
        public var title: String { rawValue.capitalized }
        public var symbol: String {
            switch self {
            case .grid: "tablecells"
            case .gallery: "square.grid.3x2"
            case .kanban: "rectangle.split.3x1"
            }
        }
    }

    public struct Condition: Codable, Hashable, Sendable, Identifiable {
        public enum Op: String, Codable, Sendable, CaseIterable, Identifiable {
            case contains, notContains, equals, notEquals, isEmpty, isNotEmpty
            public var id: String { rawValue }
            public var title: String {
                switch self {
                case .contains: "contains"
                case .notContains: "does not contain"
                case .equals: "is"
                case .notEquals: "is not"
                case .isEmpty: "is empty"
                case .isNotEmpty: "is not empty"
                }
            }
            public var needsValue: Bool { self != .isEmpty && self != .isNotEmpty }
        }
        public var id = UUID().uuidString
        public var column: String
        public var op: Op
        public var value: String

        public init(column: String, op: Op, value: String = "") {
            self.column = column
            self.op = op
            self.value = value
        }
    }

    public struct Sort: Codable, Hashable, Sendable {
        public var column: String
        public var ascending: Bool
        public init(column: String, ascending: Bool = true) { self.column = column; self.ascending = ascending }
    }

    public var id: String
    public var name: String
    public var layout: Layout
    public var columns: [String]
    public var filters: [Condition]
    /// true: every condition must hold; false: any one.
    public var matchAll: Bool
    public var groupBy: String?
    public var sort: [Sort]

    public init(id: String = UUID().uuidString.lowercased(), name: String, layout: Layout = .grid, columns: [String],
                filters: [Condition] = [], matchAll: Bool = true, groupBy: String? = nil, sort: [Sort] = []) {
        self.id = id
        self.name = name
        self.layout = layout
        self.columns = columns
        self.filters = filters
        self.matchAll = matchAll
        self.groupBy = groupBy
        self.sort = sort
    }

    public static func standard(for kinds: [RecordKind]) -> SavedView {
        SavedView(id: "default", name: "All records", columns: GridColumn.defaults(for: kinds).map(\.id),
                  sort: [Sort(column: "updated", ascending: false)])
    }

    public var gridColumns: [GridColumn] { columns.compactMap(GridColumn.init(id:)) }
}

/// Reads column values and applies a view's filter, grouping and sorting.
public struct ViewEngine {
    public var links: (RecordID) -> [Connection]

    public init(links: @escaping (RecordID) -> [Connection]) { self.links = links }

    public static func linked(_ connections: [Connection], _ relation: Relation) -> [Connection] {
        connections.filter { $0.link.relation == relation }
    }

    /// The column's value as text, for filtering, grouping and sorting.
    public func text(_ c: GridColumn, of r: Record) -> String {
        switch c {
        case .title: r.displayTitle
        case .kind: r.kind.title
        case .status: r.status
        case .tags: r.tags.joined(separator: ", ")
        case .priority: r.priority == 0 ? "" : String(r.priority)
        case .due: r.dueDate.map { ISO8601DateFormatter().string(from: $0) } ?? ""
        case .updated: ISO8601DateFormatter().string(from: r.updatedAt)
        case .verified: r.verified ? "yes" : "no"
        case .epistemic: r.epistemic?.title ?? ""
        case .origin: r.origin
        case .field(let k): r.fields[k] ?? ""
        case .links(let rel): Self.linked(links(r.id), rel).map { $0.other.displayTitle }.joined(separator: ", ")
        }
    }

    public func matches(_ r: Record, _ c: SavedView.Condition) -> Bool {
        guard let column = GridColumn(id: c.column) else { return true }
        let v = text(column, of: r).lowercased(), q = c.value.lowercased().trimmingCharacters(in: .whitespaces)
        switch c.op {
        case .contains: return q.isEmpty || v.contains(q)
        case .notContains: return q.isEmpty || !v.contains(q)
        case .equals:
            if case .tags = column { return r.tags.map { $0.lowercased() }.contains(q) }
            return v == q
        case .notEquals:
            if case .tags = column { return !r.tags.map { $0.lowercased() }.contains(q) }
            return v != q
        case .isEmpty: return v.isEmpty
        case .isNotEmpty: return !v.isEmpty
        }
    }

    public func filter(_ records: [Record], _ view: SavedView) -> [Record] {
        guard !view.filters.isEmpty else { return records }
        return records.filter { r in
            view.matchAll ? view.filters.allSatisfy { matches(r, $0) } : view.filters.contains { matches(r, $0) }
        }
    }

    public func sort(_ records: [Record], _ view: SavedView) -> [Record] {
        let keys = view.sort.compactMap { s in GridColumn(id: s.column).map { ($0, s.ascending) } }
        guard !keys.isEmpty else { return records }
        return records.sorted { a, b in
            for (c, asc) in keys {
                let order: ComparisonResult
                switch c {
                case .updated: order = a.updatedAt == b.updatedAt ? .orderedSame : (a.updatedAt < b.updatedAt ? .orderedAscending : .orderedDescending)
                case .priority: order = a.priority == b.priority ? .orderedSame : (a.priority < b.priority ? .orderedAscending : .orderedDescending)
                default: order = text(c, of: a).localizedStandardCompare(text(c, of: b))
                }
                if order != .orderedSame { return asc ? order == .orderedAscending : order == .orderedDescending }
            }
            return false
        }
    }

    /// Groups in a stable order: a status column follows the kind's workflow, anything else sorts by name.
    /// A record with several tags or links appears in each of their groups.
    public func group(_ records: [Record], by columnID: String?, kinds: [RecordKind]) -> [(key: String, records: [Record])] {
        guard let columnID, let c = GridColumn(id: columnID) else { return [("", records)] }
        var groups: [String: [Record]] = [:]
        for r in records {
            let keys: [String]
            switch c {
            case .tags: keys = r.tags.isEmpty ? [""] : r.tags
            case .links(let rel): let l = Self.linked(links(r.id), rel).map { $0.other.displayTitle }; keys = l.isEmpty ? [""] : l
            default: keys = [text(c, of: r)]
            }
            for k in keys { groups[k, default: []].append(r) }
        }
        var order = groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if case .status = c {
            let workflow = kinds.flatMap(\.statuses)
            order = order.sorted { (workflow.firstIndex(of: $0) ?? .max, $0) < (workflow.firstIndex(of: $1) ?? .max, $1) }
        }
        if let i = order.firstIndex(of: "") { order.append(order.remove(at: i)) }
        return order.map { ($0, groups[$0]!) }
    }

    public func apply(_ records: [Record], _ view: SavedView) -> [Record] { sort(filter(records, view), view) }
}

/// A change to many records at once. `preview` shows every record's before and after;
/// `apply` saves them in one transaction, so a record changed elsewhere in the meantime
/// cancels the whole edit instead of overwriting it.
public enum BulkOperation: Hashable, Sendable {
    case setStatus(String)
    case setField(key: String, value: String)
    case addTag(String)
    case removeTag(String)
    case link(to: RecordID, relation: Relation)

    public var title: String {
        switch self {
        case .setStatus(let s): "Set status to “\(s)”"
        case .setField(let k, let v): v.isEmpty ? "Clear \(k)" : "Set \(k) to “\(v)”"
        case .addTag(let t): "Add #\(t)"
        case .removeTag(let t): "Remove #\(t)"
        case .link(_, let rel): "Connect: \(rel.forward)"
        }
    }
}

public struct BulkChange: Hashable, Sendable, Identifiable {
    public var record: Record
    public var before: String
    public var after: String
    /// Why it is skipped, if it is: no change, or not allowed (e.g. a manuscript's workflow).
    public var skipped: String?
    public var id: RecordID { record.id }
}

extension RecordStore {
    public func preview(_ op: BulkOperation, on records: [Record]) throws -> [BulkChange] {
        try records.map { r in
            switch op {
            case .setStatus(let s):
                if !r.kind.statuses.contains(s) { return BulkChange(record: r, before: r.status, after: r.status, skipped: "\(r.kind.title) has no status “\(s)”") }
                if r.kind == .manuscript, !Workflow.manual.contains(s) {
                    return BulkChange(record: r, before: r.status, after: r.status, skipped: "Approval and publication happen in the publishing panel")
                }
                return BulkChange(record: r, before: r.status, after: s, skipped: r.status == s ? "Already \(s)" : nil)
            case .setField(let k, let v):
                let old = r.fields[k] ?? ""
                return BulkChange(record: r, before: old, after: v, skipped: old == v ? "Unchanged" : nil)
            case .addTag(let t):
                let tag = (Record.normalise(tags: [t]).first ?? t)
                return BulkChange(record: r, before: r.tags.joined(separator: ", "), after: (r.tags + [tag]).joined(separator: ", "),
                                  skipped: r.tags.contains(tag) ? "Already tagged" : nil)
            case .removeTag(let t):
                let tag = (Record.normalise(tags: [t]).first ?? t)
                return BulkChange(record: r, before: r.tags.joined(separator: ", "), after: r.tags.filter { $0 != tag }.joined(separator: ", "),
                                  skipped: r.tags.contains(tag) ? nil : "Not tagged")
            case .link(let to, let rel):
                let target = try record(to)?.displayTitle ?? to
                let exists = try connections(of: r.id).contains { $0.outgoing && $0.other.id == to && $0.link.relation == rel }
                return BulkChange(record: r, before: "", after: "\(rel.forward) \(target)",
                                  skipped: r.id == to ? "Same record" : (exists ? "Already connected" : nil))
            }
        }
    }

    /// Applies a previewed bulk edit. Each changed record keeps its previous state in its history.
    @discardableResult
    public func apply(_ op: BulkOperation, to changes: [BulkChange]) throws -> Int {
        try db.transaction {
            var n = 0
            for c in changes where c.skipped == nil {
                var r = c.record
                switch op {
                case .setStatus(let s): r.status = s
                case .setField(let k, let v): if v.isEmpty { r.fields[k] = nil } else { r.fields[k] = v }
                case .addTag(let t): r.tags.append((Record.normalise(tags: [t]).first ?? t))
                case .removeTag(let t): r.tags.removeAll { $0 == (Record.normalise(tags: [t]).first ?? t) }
                case .link(let to, let rel):
                    if try link(r.id, to: to, as: rel) != nil { n += 1 }
                    continue
                }
                try save(r, reason: "bulk edit: \(op.title)")
                n += 1
            }
            return n
        }
    }

    // MARK: Saved views (kept in settings, apart from research content)

    public func savedViews(scope: String) throws -> [SavedView] {
        guard let raw = try setting("views." + scope), let data = raw.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([SavedView].self, from: data)) ?? []
    }

    public func setSavedViews(_ views: [SavedView], scope: String) throws {
        try setSetting("views." + scope, String(data: try JSONEncoder().encode(views), encoding: .utf8))
    }
}
