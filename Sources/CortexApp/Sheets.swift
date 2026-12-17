import CortexDomain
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
            Text("Quick Capture").font(.title2.bold())
            TextField("What's on your mind?", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
                .lineLimit(1...6)
                .focused($focused)
                .onSubmit(save)
            HStack {
                Text("Default kind").foregroundStyle(.secondary)
                KindMenu(kind: $kind).labelsHidden().frame(width: 200)
                Spacer()
            }
            Text("Prefix with a kind to override (idea:, tender:, todo:, venture:, course: …). #tags, !1–!3 priority, due:YYYY-MM-DD. First line is the title.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !captured.isEmpty {
                Divider()
                ForEach(captured.suffix(5).reversed()) { r in
                    Label("\(r.kind.title): \(r.title)", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Capture", action: save).keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear {
            if case .kind(let k) = model.selection { kind = k }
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
    @State private var newKind: RecordKind = .objective
    @FocusState private var focused: Bool

    /// The anchors the design asks for come first when nothing is typed.
    private static let anchorKinds: [RecordKind] = [.objective, .venture, .organisation, .opportunity, .project, .tender]

    var body: some View {
        let source = model.record(sourceID)
        let existing = Set(model.connections(sourceID).map(\.other.id))
        let results: [Record] = {
            _ = model.revision
            let found = query.isEmpty
                ? ((try? model.store.records(.init(kinds: Self.anchorKinds, includeDone: false))) ?? [])
                : ((try? model.store.search(query, limit: 60)) ?? [])
            return found.filter { $0.id != sourceID }
        }()

        VStack(alignment: .leading, spacing: 12) {
            Text("Connect “\(source?.title ?? "")”").font(.title3.bold()).lineLimit(1)
            HStack {
                Text("This record").foregroundStyle(.secondary)
                Picker("", selection: $relation) {
                    ForEach(Relation.allCases) { Text($0.forward).tag($0) }
                }
                .labelsHidden()
                .frame(width: 140)
                Text("…").foregroundStyle(.secondary)
            }
            TextField("Search objectives, ventures, organisations, opportunities…", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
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
                    KindMenu(kind: $newKind).labelsHidden().frame(width: 190)
                    Button("Create & connect") {
                        if let r = model.perform({ try model.store.save(Record(kind: newKind, title: query)) }) {
                            connect(to: r.id)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 520)
        .onAppear { focused = true }
    }

    private func connect(to id: RecordID) {
        model.perform { try model.store.link(sourceID, to: id, as: relation) }
        dismiss()
    }
}
