import AppKit
import CortexDomain
import CortexMarkdown
import CortexStore
import Observation
import SwiftUI

enum SidebarItem: Hashable {
    case dashboard
    case all
    case unconnected
    case kind(RecordKind)
    case tag(String)

    var title: String {
        switch self {
        case .dashboard: "Dashboard"
        case .all: "All Records"
        case .unconnected: "Unconnected"
        case .kind(let k): k == .note ? "Inbox" : k.pluralTitle
        case .tag(let t): "#" + t
        }
    }

    /// Kind given to records created from this list.
    var newRecordKind: RecordKind {
        if case .kind(let k) = self { return k }
        return .note
    }
}

/// UI state plus the single shared store. Views read `revision` so they re-query after writes.
@MainActor
@Observable
final class AppModel {
    let store: RecordStore
    private(set) var revision = 0

    var selection: SidebarItem? = .dashboard { didSet { searchText = "" } }
    var selectedRecordID: RecordID?
    var searchText = ""
    var showCapture = false
    var linkingRecordID: RecordID?
    var message: String?

    init(store: RecordStore) {
        self.store = store
        store.onChange = { [weak self] in
            Task { @MainActor in self?.revision += 1 }
        }
    }

    static func live() -> AppModel {
        do {
            return AppModel(store: try RecordStore(path: try RecordStore.defaultPath()))
        } catch {
            let model = AppModel(store: try! RecordStore.inMemory())
            model.message = "Could not open the database, using a temporary one.\n\(error)"
            return model
        }
    }

    func refresh() { revision += 1 }

    /// Runs a store operation, surfacing any error as an alert.
    @discardableResult
    func perform<T>(_ work: () throws -> T) -> T? {
        do { return try work() } catch {
            message = "\(error)"
            return nil
        }
    }

    // MARK: Queries (each reads `revision` so SwiftUI tracks it)

    func records(for item: SidebarItem?) -> [Record] {
        _ = revision
        let query = searchText.trimmingCharacters(in: .whitespaces)
        return perform {
            switch item ?? .all {
            case .dashboard, .all:
                return query.isEmpty ? try store.records() : try store.search(query)
            case .unconnected:
                let base = try store.unconnected(limit: 500)
                guard !query.isEmpty else { return base }
                let ids = Set(try store.search(query).map(\.id))
                return base.filter { ids.contains($0.id) }
            case .kind(let k):
                return query.isEmpty ? try store.records(kind: k) : try store.search(query, kinds: [k])
            case .tag(let t):
                return try store.search("#\(t) \(query)")
            }
        } ?? []
    }

    func record(_ id: RecordID?) -> Record? {
        _ = revision
        guard let id else { return nil }
        return perform { try store.record(id) } ?? nil
    }

    func connections(_ id: RecordID) -> [Connection] {
        _ = revision
        return perform { try store.connections(of: id) } ?? []
    }

    func dashboard() -> RecordStore.Dashboard {
        _ = revision
        return perform { try store.dashboard() } ?? .init()
    }

    func tags() -> [(name: String, count: Int)] {
        _ = revision
        return perform { try store.allTags() } ?? []
    }

    func count(_ kind: RecordKind) -> Int {
        _ = revision
        return perform { try store.count(kind: kind) } ?? 0
    }

    // MARK: Commands

    @discardableResult
    func capture(_ text: String, defaultKind: RecordKind = .note, open: Bool = false) -> Record? {
        guard let parsed = QuickCapture.parse(text, defaultKind: defaultKind),
              let saved = perform({ try store.save(parsed) }) else { return nil }
        if open { selectedRecordID = saved.id }
        return saved
    }

    func newRecord() {
        let kind = selection?.newRecordKind ?? .note
        var r = Record(kind: kind, title: "")
        if case .tag(let t) = selection { r.tags = [t] }
        if let saved = perform({ try store.save(r) }) {
            if selection == .dashboard || selection == .unconnected { selection = .kind(kind) }
            selectedRecordID = saved.id
        }
    }

    func save(_ record: Record) { perform { try store.save(record) } }

    func delete(_ id: RecordID) {
        perform { try store.delete(id) }
        if selectedRecordID == id { selectedRecordID = nil }
    }

    func setStatus(_ record: Record, _ status: String) {
        var r = record
        r.status = status
        save(r)
    }

    func open(_ id: RecordID) { selectedRecordID = id }

    // MARK: Markdown

    func exportMarkdown() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Choose a folder, e.g. a folder inside your Obsidian vault. CORTEX writes one Markdown file per record."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let report = perform({ try MarkdownBridge(store: store).export(to: url) }) {
            message = "Exported \(report.written) records to \(url.path)."
        }
    }

    func importMarkdown() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Import"
        panel.message = "Choose a folder of Markdown files (an Obsidian vault or a previous CORTEX export)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let r = perform({ try MarkdownBridge(store: store).importFolder(url) }) {
            message = "Imported \(r.created) new and \(r.updated) updated records, \(r.links) relationships."
                + (r.skipped.isEmpty ? "" : "\nSkipped: \(r.skipped.joined(separator: ", "))")
        }
    }

    func revealDatabase() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: store.db.path)])
    }
}
