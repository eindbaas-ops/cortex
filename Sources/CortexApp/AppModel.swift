import AppKit
import CortexCanvas
import CortexDomain
import CortexMarkdown
import CortexStore
import CortexWriting
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum SidebarItem: Hashable {
    case desk
    case inbox
    /// The Knowledge Atlas relationship canvas.
    case atlas
    case kind(RecordKind)
    case library
    case shelf(SourceType.Shelf)
    case publications
    case proposals
    case unverified
    case unconnected
    case deleted
    case strategy
    case tag(String)
    case all

    var title: String {
        switch self {
        case .desk: "Research Desk"
        case .inbox: "Inbox"
        case .atlas: "Knowledge Atlas"
        case .kind(let k): k.pluralTitle
        case .library: "All Sources"
        case .shelf(let s): s.title
        case .publications: "Publications"
        case .proposals: "Agent Proposals"
        case .unverified: "Unverified"
        case .unconnected: "Unconnected"
        case .deleted: "Recently Deleted"
        case .strategy: "Strategy Overview"
        case .tag(let t): "#" + t
        case .all: "All Records"
        }
    }

    var symbol: String {
        switch self {
        case .desk: "rectangle.split.2x1"
        case .inbox: "tray"
        case .atlas: "point.3.connected.trianglepath.dotted"
        case .kind(let k): k.symbol
        case .library: "books.vertical"
        case .shelf(let s): s.symbol
        case .publications: "newspaper"
        case .proposals: "sparkles"
        case .unverified: "exclamationmark.shield"
        case .unconnected: "circle.dashed"
        case .deleted: "trash"
        case .strategy: "scope"
        case .tag: "number"
        case .all: "square.stack.3d.up"
        }
    }

    /// Kind given to records created from this list.
    var newRecordKind: RecordKind {
        switch self {
        case .kind(let k): k
        case .library, .shelf: .source
        case .publications: .manuscript
        case .atlas: .concept
        default: .note
        }
    }

    /// Lists with their own content view instead of the generic record list.
    var isSpecialView: Bool {
        switch self {
        case .desk, .atlas, .publications, .proposals, .deleted, .strategy: true
        default: false
        }
    }
}

enum StudioPane: String, CaseIterable, Identifiable {
    case details, preview, sources, references, history
    var id: String { rawValue }
    var title: String {
        switch self {
        case .details: "Details"
        case .preview: "Preview"
        case .sources: "Sources"
        case .references: "References"
        case .history: "History"
        }
    }
    var symbol: String {
        switch self {
        case .details: "info.circle"
        case .preview: "doc.richtext"
        case .sources: "books.vertical"
        case .references: "text.book.closed"
        case .history: "clock.arrow.circlepath"
        }
    }
}

/// UI state plus the single shared store. Views read `revision` so they re-query after writes.
@MainActor
@Observable
final class AppModel {
    let store: RecordStore
    private(set) var revision = 0

    var selection: SidebarItem? = .desk {
        didSet {
            guard oldValue != selection else { return }
            searchText = ""
            selectedRecordID = nil
            if let selection { lastScope[Workspace(selection)] = selection }
        }
    }
    /// The scope last shown in each workspace, so returning to a workspace restores it.
    private var lastScope: [Workspace: SidebarItem] = [:]
    /// Overview (the workspace's own interface), or list or table as secondary views, per workspace.
    var presentations: [Workspace: Presentation] = [:]
    /// The records entered in each workspace, outermost first: overview › dossier › hypothesis › source.
    private(set) var trails: [Workspace: [RecordID]] = [:]
    /// Canvas state of the Knowledge Atlas. Its layout is stored apart from research content.
    let atlas: AtlasCanvasModel
    var selectedRecordID: RecordID?
    var selectedProposalID: String?
    var selectedRevisionID: String?
    var searchText = ""
    var showCapture = false
    var linkingRecordID: RecordID?
    var evidenceTargetID: RecordID?
    var importRequest: ImportRequest?
    var showPublishingSettings = false
    var message: String?
    /// Writing Studio: hides sidebar, list and side pane.
    var focusMode = false
    var studioPane: StudioPane? = .details
    var showOutline = true
    /// Commands sent to the open manuscript editor (insert citation, figure, …).
    let studio = StudioCommands()
    /// Records selected in the grid, sent as context with agent requests.
    var gridSelection: [RecordID] = []
    var lastAgentRequestID: String?
    var runningAgents: Set<String> = []
    var showAgentSheet = false

    init(store: RecordStore) {
        self.store = store
        self.atlas = AtlasCanvasModel(layouts: CanvasLayoutStore(supportDirectory: store.supportDirectory))
        if let raw = UserDefaults.standard.string(forKey: "shell.workspace"), let w = Workspace(rawValue: raw) {
            selection = w.defaultScope
        }
        store.onChange = { [weak self] in
            Task { @MainActor in self?.revision += 1 }
        }
        watchExternalChanges()
    }

    /// Picks up writes made through other connections to the same database: the web Composer's
    /// server (which has its own connection), `cortex serve`, the CLI and agents.
    @ObservationIgnored private var externalToken: Int?
    @ObservationIgnored private var externalTimer: Timer?
    private func watchExternalChanges() {
        externalToken = store.externalChangeToken()
        externalTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let token = self.store.externalChangeToken(), token != self.externalToken else { return }
                self.externalToken = token
                self.revision += 1
            }
        }
    }

    static func live() -> AppModel {
        do {
            let store = try RecordStore(path: try RecordStore.defaultPath())
            let model = AppModel(store: store)
            if let backup = store.migrationBackup {
                model.message = "CORTEX updated your database to the 2.0 format. A copy of the previous version is in \(backup.path)."
            }
            return model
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
        func searched(_ base: [Record]) throws -> [Record] {
            guard !query.isEmpty else { return base }
            let ids = Set(try store.search(query, limit: 2000).map(\.id))
            return base.filter { ids.contains($0.id) }
        }
        return perform {
            switch item ?? .all {
            case .inbox:
                return try searched(try store.records(.init(kinds: Area.inbox.kinds)))
            case .kind(let k):
                return query.isEmpty ? try store.records(kind: k) : try store.search(query, kinds: [k])
            case .library:
                return query.isEmpty ? try store.records(kind: .source) : try store.search(query, kinds: [.source])
            case .shelf(let shelf):
                return try searched(try store.records(.init(kinds: [.source], sourceTypes: shelf.types)))
            case .unverified:
                return try searched(try store.records(.init(unverifiedOnly: true)))
            case .unconnected:
                return try searched(try store.unconnected(limit: 500))
            case .tag(let t):
                return try store.search("#\(t) \(query)")
            case .all, .desk, .atlas, .publications, .proposals, .deleted, .strategy:
                return query.isEmpty ? try store.records() : try store.search(query)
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

    func evidence(_ id: RecordID) -> [EvidenceItem] {
        _ = revision
        return perform { try store.evidence(for: id) } ?? []
    }

    func attachments(_ id: RecordID) -> [Attachment] {
        _ = revision
        return perform { try store.attachments(of: id) } ?? []
    }

    func tags() -> [(name: String, count: Int)] {
        _ = revision
        return perform { try store.allTags() } ?? []
    }

    func count(_ kind: RecordKind) -> Int {
        _ = revision
        return perform { try store.count(kind: kind) } ?? 0
    }

    func count(_ item: SidebarItem) -> Int {
        _ = revision
        return perform { () -> Int in
            switch item {
            case .inbox: return try store.records(.init(kinds: Area.inbox.kinds, includeDone: false)).count
            case .library: return try store.count(kind: .source)
            case .shelf(let s): return try store.records(.init(kinds: [.source], sourceTypes: s.types)).count
            case .proposals: return try store.proposals(status: .pending).count
            case .unverified: return try store.count(where: "verified = 0")
            case .kind(let k): return try store.count(kind: k)
            default: return 0
            }
        } ?? 0
    }

    func dossiers() -> [Record] {
        _ = revision
        return perform { try store.records(.init(kinds: [.dossier], includeDone: false)) } ?? []
    }

    // MARK: Workspaces

    var workspace: Workspace { Workspace(selection ?? .desk) }

    /// Shows a workspace in the scope it was last left in.
    func go(to w: Workspace) {
        UserDefaults.standard.set(w.rawValue, forKey: "shell.workspace")
        guard w != workspace else { return }
        selection = lastScope[w] ?? w.defaultScope
    }

    func presentation(_ w: Workspace) -> Presentation { presentations[w] ?? .overview }

    func setPresentation(_ p: Presentation, for w: Workspace) {
        presentations[w] = p
        guard p != .overview, w == workspace, let sel = selection else { return }
        // Lists need a record scope; the desk and the canvas are overviews of their own.
        if sel == .atlas { selection = .kind(.theory) }
        if sel == .desk { selection = .kind(.dossier) }
    }

    /// List or table, for the record-list views (outside the overview).
    func mode(_ w: Workspace) -> RecordViewMode { presentation(w) == .table ? .table : .list }

    var trail: [RecordID] { trails[workspace] ?? [] }

    /// Opens a record as a place of its own inside the current workspace. Entering a record that is
    /// already on the trail goes back to it, so the trail never loops.
    func enter(_ id: RecordID) {
        var t = trail
        if let i = t.firstIndex(of: id) { t = Array(t.prefix(i + 1)) } else { t.append(id) }
        trails[workspace] = t
        selectedRecordID = id
    }

    /// Back to a point on the trail: 0 is the workspace's overview.
    func back(to depth: Int) {
        trails[workspace] = Array(trail.prefix(max(depth, 0)))
        selectedRecordID = trail.last
    }

    var atlasCanvasShown: Bool { workspace == .atlas && presentation(.atlas) == .overview && trail.isEmpty }

    // MARK: Commands

    @discardableResult
    func capture(_ text: String, defaultKind: RecordKind = .note, open: Bool = false) -> Record? {
        guard let parsed = QuickCapture.parse(text, defaultKind: defaultKind),
              let saved = perform({ try store.save(parsed) }) else { return nil }
        if open { self.open(saved.id) }
        return saved
    }

    func newRecord(kind: RecordKind? = nil) {
        let kind = kind ?? selection?.newRecordKind ?? .note
        var r = Record(kind: kind, title: "")
        if case .tag(let t) = selection { r.tags = [t] }
        if case .shelf(let s) = selection { r.fields["sourceType"] = s.types[0].rawValue }
        if kind == .source, r.fields["sourceType"] == nil { r.fields["sourceType"] = SourceType.paper.rawValue }
        if let saved = perform({ try store.save(r) }) { open(saved.id) }
    }

    /// Capture opens the web Composer in the browser; ⇧⌘K keeps the capture sheet here.
    func capture() {
        if !WebComposer.shared.open(store: store, context: [("mode", "quick")]) { showCapture = true }
    }

    func openInComposer(_ id: RecordID) {
        WebComposer.shared.open(store: store, context: [("open", id)])
    }

    func newManuscript() {
        let r = Record(kind: .manuscript, title: "Untitled manuscript", body: "## Introduction\n\n")
        if let saved = perform({ try store.save(r) }) {
            selection = .kind(.manuscript)
            if presentation(.writing) == .overview { enter(saved.id) } else { selectedRecordID = saved.id }
        }
    }

    func delete(_ id: RecordID) {
        perform { try store.delete(id) }
        if selectedRecordID == id { selectedRecordID = nil }
    }

    func setStatus(_ record: Record, _ status: String) {
        var r = record
        r.status = status
        perform { try store.save(r) }
    }

    func change(_ record: Record, to kind: RecordKind) {
        var r = record
        r.change(kind: kind)
        perform { try store.save(r) }
    }

    /// Shows a record, switching list if the current one does not contain it.
    func open(_ id: RecordID) {
        guard let r = record(id) else { return }
        if atlasCanvasShown {   // stay on the canvas: bring the record into view instead
            atlas.reveal(id)
            selectedRecordID = id
            return
        }
        if presentation(workspace) == .overview {   // go deeper without leaving the workspace
            enter(id)
            return
        }
        if let sel = selection, !sel.isSpecialView, records(for: sel).contains(where: { $0.id == id }) {
            selectedRecordID = id
            return
        }
        selection = r.kind.area == .library ? .library : (r.kind.area == .inbox ? .inbox : .kind(r.kind))
        if presentation(workspace) == .overview { enter(id) } else { selectedRecordID = id }
    }

    func addToDossier(_ record: Record, dossier: Record) {
        let relation: Relation = [.theory, .framework, .concept, .author, .organisation, .industry, .market,
                                  .technology, .regulation, .process].contains(record.kind) ? .appliesTo : .partOf
        perform { try store.link(record.id, to: dossier.id, as: relation) }
    }

    func setVerified(_ record: Record, _ verified: Bool) {
        var r = record
        r.verified = verified
        perform { try store.save(r) }
    }

    func attachFile(to recordID: RecordID) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = "Choose files to keep with this record (PDFs are indexed for search)."
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { perform { try store.addAttachment(from: url, to: recordID) } }
    }

    func openReader(_ attachment: Attachment) {
        NSWorkspace.shared.open(store.fileURL(for: attachment))
    }

    // MARK: Import / export

    struct ImportRequest: Identifiable {
        enum Format: String { case markdown = "Markdown / Obsidian", notion = "Notion export", bibtex = "BibTeX" }
        let id = UUID()
        var format: Format
        var url: URL
    }

    func beginImport(_ format: ImportRequest.Format) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = format != .bibtex
        panel.canChooseFiles = format == .bibtex
        if format == .bibtex { panel.allowedContentTypes = [UTType(filenameExtension: "bib") ?? .plainText, .plainText] }
        panel.prompt = "Choose"
        panel.message = switch format {
        case .markdown: "Choose a folder of Markdown files (an Obsidian vault, a course folder or a CORTEX export)."
        case .notion: "Choose the unzipped folder of a Notion “Markdown & CSV” export."
        case .bibtex: "Choose a .bib file exported from Zotero, Mendeley or another reference manager."
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importRequest = ImportRequest(format: format, url: url)
    }

    func runImport(_ request: ImportRequest, options: MarkdownBridge.ImportOptions) -> MarkdownBridge.ImportReport? {
        perform {
            switch request.format {
            case .markdown: try MarkdownBridge(store: store).importFolder(request.url, options: options)
            case .notion: try NotionImporter(store: store).importExport(request.url, options: options)
            case .bibtex: try BibTeX.importFile(request.url, into: store, options: options)
            }
        }
    }

    func exportMarkdown() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Exports your whole private workspace as Markdown (one file per record). Use Publications to publish articles."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let report = perform({ try MarkdownBridge(store: store).export(to: url) }) {
            message = "Exported \(report.written) records to \(url.path)."
        }
    }

    func exportManuscript(_ id: RecordID, html: Bool) {
        guard let m = record(id) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (m.fields["slug"].flatMap { $0.isEmpty ? nil : $0 } ?? MarkdownBridge.sanitise(m.title)) + (html ? ".html" : ".md")
        panel.message = html ? "Standalone HTML with figures embedded and references formatted." : "Markdown with citations resolved and a References section."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform {
            let rendered = try embeddedRenderer().render(m)
            let text = html ? HTMLDocument.standalone(rendered) : "# \(m.title)\n\n" + rendered.resolvedMarkdown
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Renderer whose figures are inlined as data URIs (for previews and single-file exports).
    func embeddedRenderer() -> ManuscriptRenderer {
        var r = ManuscriptRenderer(store: store)
        let store = self.store
        r.mediaURL = { a in
            (try? Data(contentsOf: store.fileURL(for: a))).map { "data:\(a.mime);base64,\($0.base64EncodedString())" } ?? ""
        }
        return r
    }

    func revealDatabase() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: store.db.path)])
    }

    func loadExampleDossier() {
        if let d = perform({ try ResearchFixtures.load(into: store) }) {
            go(to: .research)
            if presentation(.research) == .overview { enter(d.id) } else { selection = .kind(.dossier); selectedRecordID = d.id }
        }
    }
}


