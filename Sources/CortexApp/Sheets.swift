import CortexDomain
import CortexMarkdown
import CortexStore
import CortexWriting
import SwiftUI

/// ⌘K: type, press Return, keep going.
struct CaptureSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var kind: RecordKind = .note
    @State private var captured: [Record] = []
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Capture").font(Theme.serif(22, .semibold))
            TextField("An idea, a quotation, a link…", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
                .lineLimit(1...8)
                .focused($focused)
                .onSubmit(save)
            HStack {
                Text("Default kind").foregroundStyle(.secondary)
                KindMenu(kind: $kind).labelsHidden().frame(width: 220)
                Spacer()
            }
            Text("Prefix to classify: theory:, concept:, q:, hyp:, quote:, source:, finding:, link:, idea:  ·  #tags  ·  the first line is the title. A bare URL becomes a link. Everything can be classified later.")
                .font(.caption).foregroundStyle(.secondary)
            if !captured.isEmpty {
                Divider()
                ForEach(captured.suffix(5).reversed()) { r in
                    Label("\(r.kind.title): \(r.displayTitle)", systemImage: "checkmark.circle.fill")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Capture", action: save).keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 580)
        .onAppear {
            if case .kind(let k) = model.selection, k != .manuscript { kind = k }
            focused = true
        }
    }

    private func save() {
        guard let r = model.capture(text, defaultKind: kind) else { return }
        captured.append(r)
        text = ""
        focused = true
    }
}

/// Relate a record to another one, or create the target on the fly.
struct LinkPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let sourceID: RecordID
    @State private var query = ""
    @State private var relation: Relation = .related
    @State private var newKind: RecordKind = .theory
    @FocusState private var focused: Bool

    private static let anchorKinds: [RecordKind] = [.dossier, .researchHypothesis, .question, .theory, .framework, .organisation, .course]

    var body: some View {
        let source = model.record(sourceID)
        let existing = Set(model.connections(sourceID).map(\.other.id))
        let results: [Record] = {
            _ = model.revision
            let found = query.isEmpty
                ? ((try? model.store.records(.init(kinds: Self.anchorKinds, includeDone: false, limit: 60))) ?? [])
                : ((try? model.store.search(query, limit: 60)) ?? [])
            return found.filter { $0.id != sourceID }
        }()

        VStack(alignment: .leading, spacing: 12) {
            Text("Connect “\(source?.displayTitle ?? "")”").font(Theme.serif(18, .semibold)).lineLimit(1)
            HStack {
                Text("This record").foregroundStyle(.secondary)
                Picker("", selection: $relation) {
                    ForEach(Relation.research) { Text($0.forward).tag($0) }
                    Divider()
                    ForEach(Relation.allCases.filter { !Relation.research.contains($0) }) { Text($0.forward).tag($0) }
                }
                .labelsHidden().frame(width: 160)
                Text("…").foregroundStyle(.secondary)
            }
            TextField("Search dossiers, hypotheses, theories, sources, organisations…", text: $query)
                .textFieldStyle(.roundedBorder).focused($focused)
            List(results) { r in
                Button { connect(to: r.id) } label: {
                    HStack {
                        RecordRow(record: r)
                        Spacer()
                        if existing.contains(r.id) { Image(systemName: "link").foregroundStyle(.secondary) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(minHeight: 260)
            .overlay { if results.isEmpty { Text("No matches").foregroundStyle(.secondary) } }
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                HStack {
                    Text("Or create “\(query)” as").foregroundStyle(.secondary)
                    KindMenu(kind: $newKind).labelsHidden().frame(width: 200)
                    Button("Create & Connect") {
                        if let r = model.perform({ try model.store.save(Record(kind: newKind, title: query)) }) { connect(to: r.id) }
                    }
                }
            }
            HStack {
                Text("Evidence (supports / contradicts) is best added from the hypothesis, with strength and page.")
                    .font(.caption).foregroundStyle(.tertiary)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 600, height: 560)
        .onAppear { focused = true }
    }

    private func connect(to id: RecordID) {
        model.perform { try model.store.link(sourceID, to: id, as: relation) }
        dismiss()
    }
}

/// Options for bringing in a dossier, coursework or a reference library.
struct ImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: AppModel.ImportRequest
    @State private var defaultKind: RecordKind = .note
    @State private var anchorID: RecordID?
    @State private var tags = ""
    @State private var preview: MarkdownBridge.ImportReport?
    @State private var checked = false

    var body: some View {
        let anchors = (try? model.store.records(.init(kinds: [.dossier, .course, .studyUnit, .project], includeDone: false))) ?? []
        VStack(alignment: .leading, spacing: 14) {
            Text("Import \(request.format.rawValue)").font(Theme.serif(20, .semibold))
            Text(request.url.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                if request.format != .bibtex {
                    GridRow {
                        Text("Unclassified notes become").foregroundStyle(.secondary)
                        KindMenu(kind: $defaultKind).labelsHidden().frame(width: 240)
                    }
                }
                GridRow {
                    Text("Connect everything to").foregroundStyle(.secondary)
                    Picker("", selection: $anchorID) {
                        Text("Nothing").tag(RecordID?.none)
                        ForEach(anchors) { Text("\($0.kind.title): \($0.displayTitle)").tag(RecordID?.some($0.id)) }
                    }
                    .labelsHidden().frame(width: 320)
                }
                GridRow {
                    Text("Add tags").foregroundStyle(.secondary)
                    TextField("e.g. ou thesis", text: $tags).textFieldStyle(.roundedBorder).frame(width: 240)
                }
            }
            if request.format == .bibtex {
                Toggle("I have checked these entries against the original publications", isOn: $checked)
                    .toggleStyle(.checkbox)
                    .help("Leave off to mark them unverified; a manuscript citing an unverified source cannot be approved.")
            }
            Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let p = preview {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(p.created) new · \(p.updated) updated").font(.callout.weight(.medium))
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(p.titles.prefix(200).enumerated()), id: \.offset) { Text($0.element).font(.caption) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 140)
                }
                .padding(10)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Preview") { preview = model.runImport(request, options: options(dryRun: true)) }
                Button("Import") {
                    if let r = model.runImport(request, options: options(dryRun: false)) {
                        model.message = "Imported \(r.created) new and \(r.updated) updated records, \(r.links) connections."
                            + (r.skipped.isEmpty ? "" : "\nSkipped: \(r.skipped.joined(separator: ", "))")
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 620)
        .onAppear { if request.format == .markdown, case .kind(let k) = model.selection { defaultKind = k } }
    }

    private var hint: String {
        switch request.format {
        case .markdown: "Notes keep their kind from a `kind:` property or their folder name (e.g. a folder called Theories). Importing again updates instead of duplicating."
        case .notion: "Page properties such as Type, Tags, Status, Authors and Year are mapped; links between pages become connections and sub-pages become parts of their parent."
        case .bibtex: "Each entry becomes a source with its citation key, so it can be cited as [@key]. Only what the file contains is stored."
        }
    }

    private func options(dryRun: Bool) -> MarkdownBridge.ImportOptions {
        MarkdownBridge.ImportOptions(defaultKind: defaultKind, linkTo: anchorID,
                                     relation: request.format == .bibtex ? .related : .partOf,
                                     tags: tags.split(separator: " ").map(String.init), dryRun: dryRun,
                                     sourcesVerified: checked)
    }
}

/// From a course or study unit: record a theory and connect it to a research dossier in one step.
struct TheoryFromStudySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let origin: Record
    @State private var title = ""
    @State private var kind: RecordKind = .theory
    @State private var originator = ""
    @State private var year = ""
    @State private var idea = ""
    @State private var dossierID: RecordID?
    @State private var hypothesisID: RecordID?

    var body: some View {
        let dossiers = model.dossiers()
        let hypotheses = dossierID.map { id in
            (model.perform { try model.store.dossierSummary(id) }?.hypotheses.map(\.hypothesis)) ?? []
        } ?? []
        VStack(alignment: .leading, spacing: 14) {
            Text("New theory from “\(origin.displayTitle)”").font(Theme.serif(19, .semibold)).lineLimit(2)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Name").foregroundStyle(.secondary)
                    TextField("e.g. Transaction cost economics", text: $title).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Kind").foregroundStyle(.secondary)
                    Picker("", selection: $kind) {
                        Text("Theory").tag(RecordKind.theory)
                        Text("Theoretical framework").tag(RecordKind.framework)
                        Text("Concept").tag(RecordKind.concept)
                    }
                    .labelsHidden().frame(width: 220)
                }
                GridRow {
                    Text("Originator").foregroundStyle(.secondary)
                    HStack {
                        TextField("Author(s)", text: $originator).textFieldStyle(.roundedBorder)
                        TextField("Year", text: $year).textFieldStyle(.roundedBorder).frame(width: 70)
                    }
                }
                GridRow {
                    Text("Core idea").foregroundStyle(.secondary)
                    TextField("In your own words", text: $idea, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(2...5)
                }
                GridRow {
                    Text("Apply to dossier").foregroundStyle(.secondary)
                    Picker("", selection: $dossierID) {
                        Text("None").tag(RecordID?.none)
                        ForEach(dossiers) { Text($0.displayTitle).tag(RecordID?.some($0.id)) }
                    }
                    .labelsHidden()
                }
                if !hypotheses.isEmpty {
                    GridRow {
                        Text("Informs hypothesis").foregroundStyle(.secondary)
                        Picker("", selection: $hypothesisID) {
                            Text("None").tag(RecordID?.none)
                            ForEach(hypotheses) { Text($0.displayTitle).tag(RecordID?.some($0.id)) }
                        }
                        .labelsHidden()
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create & Connect") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 600)
        .onAppear { dossierID = dossiers.first?.id }
    }

    private func create() {
        model.perform {
            var fields: [String: String] = ["originator": originator, "year": year]
            fields[kind == .concept ? "definition" : "coreIdea"] = idea
            let theory = try model.store.save(Record(kind: kind, title: title, fields: fields))
            try model.store.link(origin.id, to: theory.id, as: .informs)
            if let d = dossierID { try model.store.link(theory.id, to: d, as: .appliesTo) }
            if let h = hypothesisID { try model.store.link(theory.id, to: h, as: .informs) }
            model.open(theory.id)
        }
        dismiss()
    }
}

/// Earlier states of a record, compared with the current text, and restorable.
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    let recordID: RecordID
    let current: Record
    var onRestore: (() -> Void)?
    @State private var selected: String?
    @State private var label = ""

    var body: some View {
        let revisions = { _ = model.revision; return model.perform { try model.store.revisions(of: recordID) } ?? [] }()
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Name this version (optional)", text: $label).textFieldStyle(.roundedBorder)
                Button("Save Version") {
                    model.perform { try model.store.checkpoint(recordID, label: label) }
                    label = ""
                }
            }
            List(revisions, selection: $selected) { rev in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(rev.label.isEmpty ? reasonTitle(rev.reason) : "“\(rev.label)”").fontWeight(.medium)
                        Spacer()
                        Text("\(rev.wordCount) words").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Text("\(rev.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(rev.author)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .tag(rev.id)
            }
            .frame(minHeight: 140)
            if let id = selected, let rev = revisions.first(where: { $0.id == id }) {
                let lines = TextDiff.lines(from: rev.body, to: current.body)
                let s = TextDiff.summary(lines)
                HStack {
                    Text("Compared with now: +\(s.added) −\(s.removed) lines").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Restore This Version") {
                        model.perform { try model.store.restore(rev.id) }
                        onRestore?()
                    }
                    .help("The current text is kept in history first, so this can be undone.")
                }
                DiffView(lines: lines)
            } else {
                Text("Select a version to compare it with the current text.").font(.callout).foregroundStyle(.tertiary)
                Spacer()
            }
        }
    }

    private func reasonTitle(_ r: String) -> String {
        switch r {
        case "autosave": "Autosaved"
        case "checkpoint": "Saved version"
        case "approved": "Approved for publication"
        case "before-restore": "Before restore"
        case "agent": "Before agent revision"
        case "conflict": "Overwritten in conflict"
        case "import": "Before import"
        case "deleted": "Deleted"
        default: r.capitalized
        }
    }
}

struct DiffView: View {
    let lines: [TextDiff.Line]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines) { line in
                    HStack(alignment: .top, spacing: 6) {
                        Text(line.change == .added ? "+" : line.change == .removed ? "−" : " ")
                            .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).frame(width: 10)
                        Text(line.text.isEmpty ? " " : line.text)
                            .font(Theme.serif(13))
                            .strikethrough(line.change == .removed)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 1)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(line.change == .added ? Theme.supports.opacity(0.12)
                                : line.change == .removed ? Theme.contradicts.opacity(0.10) : .clear)
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct HistorySheet: View {
    @Environment(\.dismiss) private var dismiss
    let recordID: RecordID
    let current: Record

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("History of “\(current.displayTitle)”").font(Theme.serif(18, .semibold))
            HistoryView(recordID: recordID, current: current) { dismiss() }
            HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(20)
        .frame(width: 720, height: 640)
    }
}
