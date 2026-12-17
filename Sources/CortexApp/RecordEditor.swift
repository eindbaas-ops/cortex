import CortexDomain
import SwiftUI

/// Edits one record. Every change is saved immediately; there is no Save button.
struct RecordEditor: View {
    @Environment(AppModel.self) private var model
    @State private var draft: Record
    @State private var newTag = ""
    @State private var previewBody = false
    @State private var confirmDelete = false
    @FocusState private var titleFocused: Bool

    init(record: Record) {
        _draft = State(initialValue: record)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                properties
                if !draft.kind.fields.isEmpty || !extraFieldKeys.isEmpty { fieldsSection }
                tagsSection
                connectionsSection
                notesSection
                footer
            }
            .padding(24)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: draft) { _, new in model.save(new) }
        .onAppear { if draft.title.isEmpty { titleFocused = true } }
        .toolbar {
            ToolbarItemGroup {
                Button { draft.pinned.toggle() } label: {
                    Label(draft.pinned ? "Unpin" : "Pin", systemImage: draft.pinned ? "pin.fill" : "pin")
                }
                Button { model.linkingRecordID = draft.id } label: { Label("Connect", systemImage: "link") }
                    .help("Associate with an objective, venture, organisation or opportunity")
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
            }
        }
        .confirmationDialog("Delete “\(draft.title)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { model.delete(draft.id) }
        } message: {
            Text("This removes the record and its relationships. It cannot be undone.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(draft.kind.title, systemImage: draft.kind.symbol)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            TextField("Title", text: $draft.title, axis: .vertical)
                .font(.system(size: 26, weight: .semibold))
                .textFieldStyle(.plain)
                .focused($titleFocused)
        }
    }

    private var properties: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
            GridRow {
                label("Kind")
                KindMenu(kind: Binding(get: { draft.kind }, set: { draft.change(kind: $0) }))
                    .labelsHidden()
                    .frame(maxWidth: 260, alignment: .leading)
            }
            GridRow {
                label("Status")
                Picker("Status", selection: $draft.status) {
                    ForEach(statusOptions, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: 260, alignment: .leading)
            }
            GridRow {
                label("Priority")
                Picker("Priority", selection: $draft.priority) {
                    Text("None").tag(0)
                    Text("Low").tag(1)
                    Text("Medium").tag(2)
                    Text("High").tag(3)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 260, alignment: .leading)
            }
            GridRow {
                label("Due")
                HStack {
                    Toggle("", isOn: Binding(
                        get: { draft.dueDate != nil },
                        set: { draft.dueDate = $0 ? (draft.dueDate ?? Calendar.current.date(byAdding: .day, value: 7, to: Date())) : nil }
                    ))
                    .labelsHidden()
                    if draft.dueDate != nil {
                        DatePicker("", selection: Binding(get: { draft.dueDate ?? Date() }, set: { draft.dueDate = $0 }),
                                   displayedComponents: .date)
                            .labelsHidden()
                            .fixedSize()
                    }
                }
            }
        }
    }

    private var statusOptions: [String] {
        draft.kind.statuses.contains(draft.status) ? draft.kind.statuses : [draft.status] + draft.kind.statuses
    }

    /// Fields that don't belong to the current kind (e.g. kept after re-categorising, or from Obsidian).
    private var extraFieldKeys: [String] {
        let known = Set(draft.kind.fields.map(\.key))
        return draft.fields.keys.filter { !known.contains($0) && !(draft.fields[$0] ?? "").isEmpty }.sorted()
    }

    private var fieldsSection: some View {
        section("Details") {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                ForEach(draft.kind.fields, id: \.key) { spec in
                    GridRow {
                        label(spec.label)
                        HStack {
                            TextField(spec.label, text: fieldBinding(spec.key), axis: .vertical)
                                .textFieldStyle(.roundedBorder)
                            if spec.type == .url, let url = URL(string: draft.fields[spec.key] ?? ""), url.scheme != nil {
                                Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                            }
                        }
                    }
                }
                ForEach(extraFieldKeys, id: \.self) { key in
                    GridRow {
                        label(key).foregroundStyle(.tertiary)
                        TextField(key, text: fieldBinding(key), axis: .vertical).textFieldStyle(.roundedBorder)
                    }
                }
            }
        }
    }

    private func fieldBinding(_ key: String) -> Binding<String> {
        Binding(get: { draft.fields[key] ?? "" }, set: { draft.fields[key] = $0 })
    }

    private var tagsSection: some View {
        section("Tags") {
            FlowLayout {
                ForEach(draft.tags, id: \.self) { tag in
                    TagChip(tag: tag) { draft.tags.removeAll { $0 == tag } }
                }
                TextField("Add tag", text: $newTag)
                    .textFieldStyle(.plain)
                    .frame(width: 120)
                    .onSubmit {
                        draft.tags = Record.normalise(tags: draft.tags + newTag.split(separator: " ").map(String.init))
                        newTag = ""
                    }
            }
        }
    }

    private var connectionsSection: some View {
        let connections = model.connections(draft.id)
        return section("Connections") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(connections) { c in
                    HStack(spacing: 8) {
                        Text(c.label).font(.caption).foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
                        Button { model.open(c.other.id) } label: {
                            Label(c.other.title.isEmpty ? "Untitled" : c.other.title, systemImage: c.other.kind.symbol)
                        }
                        .buttonStyle(.link)
                        Text(c.other.kind.title + " · " + c.other.status).font(.caption).foregroundStyle(.tertiary)
                        Spacer()
                        Button { model.perform { try model.store.unlink(c.link.id) } } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove connection")
                    }
                }
                Button { model.linkingRecordID = draft.id } label: {
                    Label(connections.isEmpty ? "Associate with an objective, venture, organisation or opportunity…" : "Add connection…",
                          systemImage: "link.badge.plus")
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private var notesSection: some View {
        section("Notes", trailing: AnyView(
            Picker("", selection: $previewBody) {
                Text("Edit").tag(false)
                Text("Preview").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 140)
        )) {
            if previewBody {
                MarkdownPreview(text: draft.body)
                    .frame(maxWidth: .infinity, minHeight: 240, alignment: .topLeading)
            } else {
                TextEditor(text: $draft.body)
                    .font(.system(.body, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minHeight: 280)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            }
        }
    }

    private var footer: some View {
        Text("Created \(draft.createdAt.formatted(date: .abbreviated, time: .shortened)) · Updated \(draft.updatedAt.formatted(date: .abbreviated, time: .shortened))")
            .font(.caption)
            .foregroundStyle(.tertiary)
            .textSelection(.enabled)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
    }

    private func section<Content: View>(_ title: String, trailing: AnyView? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                trailing
            }
            content()
        }
    }
}

/// Lightweight Markdown rendering: headings, bullets and inline styles.
struct MarkdownPreview: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                render(line)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func render(_ line: String) -> some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("### ") {
            inline(String(trimmed.dropFirst(4))).font(.headline)
        } else if trimmed.hasPrefix("## ") {
            inline(String(trimmed.dropFirst(3))).font(.title3.bold())
        } else if trimmed.hasPrefix("# ") {
            inline(String(trimmed.dropFirst(2))).font(.title2.bold())
        } else if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("- [x] ") {
            Label { inline(String(trimmed.dropFirst(6))) } icon: {
                Image(systemName: trimmed.hasPrefix("- [x]") ? "checkmark.square" : "square")
            }
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            HStack(alignment: .firstTextBaseline, spacing: 6) { Text("•"); inline(String(trimmed.dropFirst(2))) }
                .padding(.leading, CGFloat(line.prefix { $0 == " " }.count) * 6)
        } else if trimmed.isEmpty {
            Spacer().frame(height: 4)
        } else {
            inline(line)
        }
    }

    private func inline(_ s: String) -> Text {
        let withLinks = s.replacingOccurrences(of: "[[", with: "⟦").replacingOccurrences(of: "]]", with: "⟧")
        if let attributed = try? AttributedString(markdown: withLinks,
                                                  options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(attributed)
        }
        return Text(s)
    }
}
