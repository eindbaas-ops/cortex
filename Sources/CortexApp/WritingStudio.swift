import AppKit
import CortexDomain
import CortexPublish
import CortexStore
import CortexWriting
import SwiftUI
import UniformTypeIdentifiers

/// The manuscript editor: outline, a calm serif writing column and a contextual side pane
/// for details, live preview, source consultation, references and version history.
struct WritingStudio: View {
    @Environment(AppModel.self) private var model
    @State private var ctrl: DraftController
    @State private var cursor = 0
    @State private var showCitationPicker = false

    init(record: Record, model: AppModel) {
        _ctrl = State(initialValue: DraftController(record: record, model: model))
    }

    var body: some View {
        @Bindable var model = model
        GeometryReader { geo in
            // Columns give way in order (outline first, then the side pane) so the text never gets cramped.
            let width = geo.size.width
            let pane = model.focusMode ? nil : model.studioPane
            let showPane = pane != nil && width >= 700
            let showOutline = model.showOutline && !model.focusMode && width >= (showPane ? 960 : 640)
            HSplitView {
                if showOutline {
                    OutlinePane(text: ctrl.draft.body, cursor: cursor) { model.studio.scrollTo?($0) }
                        .frame(minWidth: 150, idealWidth: 200, maxWidth: 300)
                }
                editor.frame(minWidth: 400, maxWidth: .infinity)
                if showPane, let pane {
                    StudioSidePane(pane: pane, ctrl: ctrl, showCitationPicker: $showCitationPicker)
                        .frame(minWidth: 280, idealWidth: 380, maxWidth: 680)
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onChange(of: model.revision) { _, _ in ctrl.reloadIfChangedElsewhere() }
        .toolbar { toolbar }
        .sheet(isPresented: $showCitationPicker) { CitationPicker { model.studio.insert?($0) } }
        .navigationTitle(ctrl.draft.displayTitle)
        .navigationSubtitle(ctrl.draft.status)
    }

    private var editor: some View {
        VStack(spacing: 0) {
            ConflictBanner(controller: ctrl).padding(ctrl.conflict == nil ? 0 : 10)
            VStack(alignment: .leading, spacing: 4) {
                TextField("Title", text: ctrl.binding(\.title), axis: .vertical)
                    .font(Theme.serif(30, .semibold))
                    .textFieldStyle(.plain)
                TextField("Subtitle", text: ctrl.field("subtitle"))
                    .font(Theme.serif(17)).italic()
                    .foregroundStyle(.secondary)
                    .textFieldStyle(.plain)
            }
            .frame(maxWidth: 660, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.top, 30)
            ManuscriptTextView(text: ctrl.binding(\.body), commands: model.studio) { cursor = $0 }
            statusBar
        }
    }

    private var statusBar: some View {
        let words = WordCount.count(ctrl.draft.body)
        let target = Int(ctrl.draft.fields["targetWords"] ?? "") ?? 0
        let section = Outline.items(ctrl.draft.body).last { $0.offset <= cursor }
        return HStack(spacing: 14) {
            Text("\(words.formatted()) words" + (target > 0 ? " of \(target.formatted())" : ""))
            if target > 0 {
                ProgressView(value: min(Double(words), Double(target)), total: Double(target))
                    .frame(width: 80).controlSize(.mini).tint(Theme.accent)
            }
            if let section { Text("§ \(section.title) · \(section.words) words").lineLimit(1) }
            Spacer()
            Text("\(max(1, words / 230)) min read")
            StatusPill(status: ctrl.draft.status)
            if let e = ctrl.lastError { Text(e).foregroundStyle(.red).lineLimit(1) } else { Text("Saved").foregroundStyle(.tertiary) }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.bar)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        @Bindable var model = model
        ToolbarItemGroup(placement: .navigation) {
            Button { model.showOutline.toggle() } label: { Label("Outline", systemImage: "list.bullet.indent") }
                .help("Show or hide the outline")
        }
        ToolbarItemGroup {
            Menu {
                Button("Citation…") { showCitationPicker = true }.keyboardShortcut("c", modifiers: [.command, .shift])
                Button("Figure…") { insertFigure() }
                Button("Table") { model.studio.insert?("\n| Column | Column |\n|---|---|\n|  |  |\n") }
                Button("Section Heading") { model.studio.insert?("\n## ") }
                Button("Block Quotation") { model.studio.insert?("\n> ") }
                Button("Private Note") { model.studio.insert?("%%  %%") }
                    .help("Text between %% marks is never exported or published")
            } label: { Label("Insert", systemImage: "text.badge.plus") }
            Button { model.perform { try model.store.checkpoint(ctrl.id, label: "") } } label: {
                Label("Save Version", systemImage: "bookmark")
            }
            .keyboardShortcut("s", modifiers: .command)
            .help("Keep this state in the version history (⌘S)")
            Menu {
                Button("Markdown…") { model.exportManuscript(ctrl.id, html: false) }
                Button("Publication-ready HTML…") { model.exportManuscript(ctrl.id, html: true) }
                Divider()
                Button("Open in Publications") { model.selection = .publications; model.selectedRecordID = ctrl.id }
            } label: { Label("Export", systemImage: "square.and.arrow.up") }
            Button { model.focusMode.toggle() } label: {
                Label("Focus", systemImage: model.focusMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .keyboardShortcut("f", modifiers: [.command, .control])
            .help("Distraction-free writing (⌃⌘F)")
            Picker("Pane", selection: $model.studioPane) {
                ForEach(StudioPane.allCases) { Label($0.title, systemImage: $0.symbol).tag(StudioPane?.some($0)) }
                Label("Hide", systemImage: "rectangle").tag(StudioPane?.none)
            }
            .pickerStyle(.segmented)
            .help("Side pane: details, live preview, sources, references, history")
        }
    }

    private func insertFigure() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose an image. It is kept with this manuscript and published only if the text uses it."
        guard panel.runModal() == .OK, let url = panel.url,
              let a = model.perform({ try model.store.addAttachment(from: url, to: ctrl.id) }) else { return }
        model.studio.insert?("\n![Caption](attachment:\(a.id))\n")
    }
}

/// Headings of the manuscript with words per section; click to jump.
struct OutlinePane: View {
    let text: String
    let cursor: Int
    let jump: (Int) -> Void

    var body: some View {
        let items = Outline.items(text)
        let current = items.last { $0.offset <= cursor }?.offset
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader("Outline").padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 8)
            if items.isEmpty {
                Text("Start a line with ## to add a section.").font(.caption).foregroundStyle(.tertiary).padding(.horizontal, 14)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(items) { item in
                        Button { jump(item.offset) } label: {
                            HStack {
                                Text(item.title).lineLimit(2)
                                    .font(item.level <= 2 ? .callout.weight(.medium) : .callout)
                                Spacer(minLength: 4)
                                Text("\(item.words)").font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                            }
                            .padding(.leading, CGFloat(max(0, item.level - 2)) * 12)
                            .padding(.vertical, 4).padding(.horizontal, 8)
                            .background(item.offset == current ? Theme.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6)
            }
        }
        .background(.background.opacity(0.4))
    }
}

struct StudioSidePane: View {
    @Environment(AppModel.self) private var model
    let pane: StudioPane
    let ctrl: DraftController
    @Binding var showCitationPicker: Bool

    var body: some View {
        VStack(spacing: 0) {
            switch pane {
            case .details: ManuscriptDetails(ctrl: ctrl)
            case .preview: ManuscriptPreview(record: ctrl.draft)
            case .sources: SourceConsultation(manuscript: ctrl.draft, showCitationPicker: $showCitationPicker)
            case .references: ReferencesPane(record: ctrl.draft)
            case .history: HistoryView(recordID: ctrl.id, current: ctrl.draft).padding(14)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// Manuscript metadata (used for publication) and its place in the research.
struct ManuscriptDetails: View {
    @Environment(AppModel.self) private var model
    let ctrl: DraftController

    var body: some View {
        let d = ctrl.draft
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeader("Status")
                HStack {
                    Picker("", selection: ctrl.binding(\.status)) {
                        ForEach(Workflow.statuses, id: \.self) { s in
                            Text(s).tag(s).selectionDisabled(!Workflow.manual.contains(s))
                        }
                    }
                    .labelsHidden().frame(width: 140)
                    Button("Publications…") { model.selection = .publications; model.selectedRecordID = d.id }
                        .buttonStyle(.link)
                }
                Text("Approval and publication happen in Publications. Editing approved text sends it back to Review.")
                    .font(.caption).foregroundStyle(.tertiary)

                SectionHeader("Abstract")
                TextField("A short summary for readers", text: ctrl.field("abstract"), axis: .vertical)
                    .font(Theme.serif(14)).textFieldStyle(.roundedBorder).lineLimit(4...12)

                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    row("Slug") {
                        HStack {
                            TextField("make-buy-or-prompt", text: ctrl.field("slug")).textFieldStyle(.roundedBorder)
                            Button("Suggest") { ctrl.field("slug").wrappedValue = PublicationService.suggestSlug(d.title) }
                        }
                    }
                    row("Collection") { TextField("Thematic collection", text: ctrl.field("collection")).textFieldStyle(.roundedBorder) }
                    row("Keywords") { TextField("comma, separated", text: ctrl.field("keywords")).textFieldStyle(.roundedBorder) }
                    row("Byline") { TextField("Author name as published", text: ctrl.field("byline")).textFieldStyle(.roundedBorder) }
                    row("Target") { TextField("Words", text: ctrl.field("targetWords")).textFieldStyle(.roundedBorder).frame(width: 90) }
                }

                SectionHeader("Research")
                let conns = model.connections(d.id)
                ForEach(conns) { c in
                    HStack {
                        Text(c.label).font(.caption).foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
                        Button(c.other.displayTitle) { model.open(c.other.id) }.buttonStyle(.link).lineLimit(1)
                    }
                }
                let dossiers = model.dossiers()
                if !dossiers.isEmpty {
                    Menu("Add to Dossier") {
                        ForEach(dossiers) { dossier in Button(dossier.displayTitle) { model.addToDossier(d, dossier: dossier) } }
                    }
                    .fixedSize()
                }
            }
            .padding(16)
        }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        GridRow {
            Text(title).font(.callout).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            content()
        }
    }
}

/// Live, typeset preview using the same renderer as export and publication.
struct ManuscriptPreview: View {
    @Environment(AppModel.self) private var model
    let record: Record
    @State private var html = ""

    var body: some View {
        HTMLView(html: html)
            .task(id: record.body + record.title + (record.fields["abstract"] ?? "") + "\(model.revision)") {
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                if let rendered = model.perform({ try model.embeddedRenderer().render(record) }) {
                    html = HTMLDocument.standalone(rendered)
                }
            }
    }
}

/// Consult sources next to the text: details, annotations and the PDF; cite with one click.
struct SourceConsultation: View {
    @Environment(AppModel.self) private var model
    let manuscript: Record
    @Binding var showCitationPicker: Bool
    @State private var query = ""
    @State private var selected: RecordID?
    @State private var reader: Attachment?

    var body: some View {
        let cited = Set(Citations.keys(in: manuscript.body).map { $0.lowercased() })
        let sources: [Record] = {
            _ = model.revision
            let all = query.isEmpty ? (try? model.store.records(kind: .source)) ?? [] : (try? model.store.search(query, kinds: [.source])) ?? []
            return all.sorted { a, b in
                let ca = cited.contains((a.fields["citekey"] ?? "").lowercased()), cb = cited.contains((b.fields["citekey"] ?? "").lowercased())
                return ca != cb ? ca : a.title < b.title
            }
        }()
        VSplitView {
            VStack(spacing: 6) {
                TextField("Search the library", text: $query).textFieldStyle(.roundedBorder).padding([.horizontal, .top], 10)
                List(sources, selection: $selected) { s in
                    HStack {
                        RecordRow(record: s, showKind: false)
                        if cited.contains((s.fields["citekey"] ?? "").lowercased()) {
                            Image(systemName: "quote.bubble").foregroundStyle(Theme.accent).help("Cited in this manuscript")
                        }
                    }
                    .tag(s.id)
                }
            }
            .frame(minHeight: 160)
            if let s = sources.first(where: { $0.id == selected }) ?? selected.flatMap({ model.record($0) }) {
                SourceCard(source: s, reader: $reader).frame(minHeight: 220)
            } else {
                Text("Select a source to read its details and annotations beside your text.")
                    .font(.callout).foregroundStyle(.tertiary).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(item: $reader) { a in
            if let s = model.record(a.recordID) { SourceReader(attachment: a, source: s).frame(minWidth: 980, minHeight: 720) }
        }
    }
}

struct SourceCard: View {
    @Environment(AppModel.self) private var model
    let source: Record
    @Binding var reader: Attachment?

    var body: some View {
        let entry = Bibliography.entry(for: source)
        let annotations = model.connections(source.id).filter { !$0.outgoing && $0.link.relation == .annotates }.map(\.other)
        let pdfs = model.attachments(source.id).filter(\.isPDF)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack { VerificationBadge(record: source); Spacer() }
                Text(entry.formatted).font(Theme.serif(14)).textSelection(.enabled)
                HStack {
                    Button("Cite") { cite("") }.buttonStyle(.borderedProminent).tint(Theme.accent)
                    ForEach(pdfs) { a in Button("Read PDF") { reader = a } }
                    Button("Open") { model.open(source.id) }.buttonStyle(.link)
                }
                if !annotations.isEmpty { SectionHeader("Annotations") }
                ForEach(annotations) { a in
                    VStack(alignment: .leading, spacing: 4) {
                        if let q = a.fields["quote"], !q.isEmpty {
                            Text("“\(q)”").font(Theme.serif(13)).italic().fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(a.body.isEmpty ? a.title : a.body).font(Theme.serif(13)).fixedSize(horizontal: false, vertical: true)
                        }
                        HStack {
                            Text(a.fields["locator"] ?? "").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            if let q = a.fields["quote"], !q.isEmpty {
                                Button("Quote") { cite(a.fields["locator"] ?? "", quote: q) }.buttonStyle(.link).font(.caption)
                            }
                            Button("Cite page") { cite(a.fields["locator"] ?? "") }.buttonStyle(.link).font(.caption)
                        }
                    }
                    .padding(8)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(12)
        }
    }

    private func cite(_ locator: String, quote: String? = nil) {
        guard let key = ensureCitekey(source, model: model) else { return }
        let loc = locator.replacingOccurrences(of: "PDF ", with: "")
        let citation = "[@\(key)\(loc.isEmpty ? "" : ", \(loc)")]"
        model.studio.insert?(quote.map { "“\($0)” \(citation)" } ?? citation)
    }
}

/// Returns the source's citation key, creating one from its metadata if it has none.
@MainActor
func ensureCitekey(_ source: Record, model: AppModel) -> String? {
    if let k = source.fields["citekey"], !k.isEmpty { return k }
    let existing = Set((try? model.store.records(kind: .source))?.compactMap { $0.fields["citekey"] } ?? [])
    var r = source
    r.fields["citekey"] = Citekey.suggest(authors: r.fields["authors"] ?? "", year: r.fields["year"] ?? "", title: r.title, existing: existing)
    return model.perform { try model.store.save(r) }?.fields["citekey"]
}

/// Bibliography generated from the citations, with anything that blocks publication.
struct ReferencesPane: View {
    @Environment(AppModel.self) private var model
    let record: Record
    @State private var confirmVerify: Record?

    var body: some View {
        let rendered = { _ = model.revision; return model.perform { try ManuscriptRenderer(store: model.store).render(record) } }()
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let r = rendered {
                    if !r.unresolvedKeys.isEmpty {
                        SectionHeader("Unresolved citations")
                        ForEach(r.unresolvedKeys, id: \.self) { k in
                            Label("@\(k) matches no source. Add the source to the Library with this citation key.", systemImage: "xmark.octagon")
                                .font(.callout).foregroundStyle(.red)
                        }
                    }
                    if !r.unverifiedSources.isEmpty {
                        SectionHeader("Unverified sources")
                        ForEach(r.unverifiedSources) { s in
                            HStack {
                                Label(s.displayTitle, systemImage: "exclamationmark.shield").foregroundStyle(.orange).lineLimit(2)
                                Spacer()
                                Button("Check…") { confirmVerify = s }
                            }
                            .font(.callout)
                        }
                    }
                    SectionHeader("References (\(r.bibliography.count))")
                    if r.bibliography.isEmpty { Text("Cite a source with [@citekey] (⇧⌘C) and it appears here.").font(.callout).foregroundStyle(.tertiary) }
                    ForEach(r.bibliography, id: \.sourceID) { e in
                        Button { model.open(e.sourceID) } label: {
                            Text(e.formatted).font(Theme.serif(13)).multilineTextAlignment(.leading).foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)
                    }
                    if !r.figures.isEmpty || !r.missingFigures.isEmpty {
                        SectionHeader("Figures")
                        ForEach(Array(r.figures.enumerated()), id: \.offset) { i, f in Text("Figure \(i + 1): \(f.filename)").font(.callout) }
                        ForEach(r.missingFigures, id: \.self) { Label("Missing image: \($0)", systemImage: "photo.badge.exclamationmark").foregroundStyle(.red) }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog("Verify “\(confirmVerify?.displayTitle ?? "")”?", isPresented: Binding(get: { confirmVerify != nil }, set: { if !$0 { confirmVerify = nil } })) {
            Button("I Checked It Against the Original") { if let s = confirmVerify { model.setVerified(s, true) } }
            Button("Open Source") { if let s = confirmVerify { model.open(s.id) } }
        } message: {
            Text(confirmVerify.map { Bibliography.entry(for: $0).formatted } ?? "")
        }
    }
}

/// ⇧⌘C: pick a source and an optional page; inserts `[@key, p. 12]`.
struct CitationPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let insert: (String) -> Void
    @State private var query = ""
    @State private var selected: RecordID?
    @State private var locator = ""
    @FocusState private var focused: Bool

    var body: some View {
        let sources = (query.isEmpty ? (try? model.store.records(kind: .source)) : (try? model.store.search(query, kinds: [.source]))) ?? []
        VStack(alignment: .leading, spacing: 12) {
            Text("Insert Citation").font(Theme.serif(18, .semibold))
            TextField("Author, title, year or citation key", text: $query).textFieldStyle(.roundedBorder).focused($focused)
            List(sources, selection: $selected) { s in
                VStack(alignment: .leading, spacing: 2) {
                    RecordRow(record: s, showKind: false)
                    Text(s.fields["citekey"].map { "@" + $0 } ?? "no key yet").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                .tag(s.id)
            }
            .frame(minHeight: 260)
            HStack {
                Text("Page").foregroundStyle(.secondary)
                TextField("e.g. 112 or 110–115", text: $locator).textFieldStyle(.roundedBorder).frame(width: 160)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Insert") {
                    guard let id = selected, let s = model.record(id), let key = ensureCitekey(s, model: model) else { return }
                    let loc = locator.trimmingCharacters(in: .whitespaces)
                    insert("[@\(key)\(loc.isEmpty ? "" : ", " + (loc.first?.isNumber == true ? "p. " + loc : loc))]")
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(selected == nil)
            }
            Text("Only sources in your library can be cited. Unverified sources must be checked before publication.")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .padding(20)
        .frame(width: 560, height: 520)
        .onAppear { focused = true }
    }
}
