import CortexDomain
import CortexStore
import CortexWriting
import SwiftUI

/// Agent proposals waiting for a person.
struct ProposalsList: View {
    @Environment(AppModel.self) private var model
    @State private var showDecided = false

    var body: some View {
        @Bindable var model = model
        let proposals = { _ = model.revision; return model.perform { try model.store.proposals(status: showDecided ? nil : .pending) } ?? [] }()
        List(selection: $model.selectedProposalID) {
            ForEach(proposals) { p in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Image(systemName: "sparkles").foregroundStyle(.purple)
                        Text(p.action.title).fontWeight(.medium)
                        Spacer()
                        if p.status != .pending { Text(p.status.rawValue).font(.caption).foregroundStyle(.secondary) }
                    }
                    Text(p.payload.title ?? model.record(p.targetID ?? p.payload.to)?.displayTitle ?? "").lineLimit(2)
                    Text("\(p.agent) · \(p.createdAt.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                .tag(p.id)
            }
        }
        .overlay {
            if proposals.isEmpty {
                ContentUnavailableView("No proposals", systemImage: "sparkles",
                                       description: Text("Agents propose changes with `cortex propose`. Nothing changes until you accept."))
            }
        }
        .navigationTitle("Agent Proposals")
        .toolbar { Toggle("Show decided", isOn: $showDecided) }
    }
}

struct ProposalDetail: View {
    @Environment(AppModel.self) private var model
    let proposalID: String
    @State private var note = ""

    var body: some View {
        if let p = { _ = model.revision; return model.perform { try model.store.proposal(proposalID) } ?? nil }() {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Label("\(p.action.title) proposed by \(p.agent)", systemImage: "sparkles").foregroundStyle(.purple)
                        Spacer()
                        Text(p.createdAt.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                    }
                    if !p.rationale.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            SectionHeader("Rationale")
                            Text(p.rationale).font(Theme.serif(15))
                        }
                    }
                    content(p)
                    if p.status == .pending {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Accepted records are marked AI-suggested and unverified until you confirm them.")
                                .font(.caption).foregroundStyle(.secondary)
                            HStack {
                                TextField("Note (optional, kept with a rejection)", text: $note).textFieldStyle(.roundedBorder)
                                Button("Reject") { model.perform { try model.store.reject(p.id, note: note) } }
                                Button("Accept") {
                                    if let id = model.perform({ try model.store.accept(p.id) }), model.record(id) != nil, [.createRecord, .createManuscript].contains(p.action) {
                                        model.open(id)
                                    }
                                }
                                .buttonStyle(.borderedProminent).tint(Theme.accent)
                            }
                        }
                    } else {
                        Text("\(p.status.rawValue.capitalized) \(p.decidedAt?.formatted() ?? "")\(p.result.isEmpty ? "" : " — \(p.result)")")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(26)
                .frame(maxWidth: 860, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func content(_ p: Proposal) -> some View {
        let payload = p.payload
        switch p.action {
        case .createRecord, .updateRecord, .createManuscript:
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(p.action == .createManuscript ? "New manuscript (lands in Publications as a Draft)"
                              : p.action == .createRecord ? "New \(payload.kind.flatMap(RecordKind.init(loose:))?.title ?? "record")"
                              : "Changes to “\(model.record(p.targetID)?.displayTitle ?? "")”")
                if let t = payload.title { Text(t).font(Theme.serif(20, .semibold)) }
                if let e = payload.epistemic.flatMap(Epistemic.init(rawValue:)) { EpistemicBadge(epistemic: e) }
                if let b = payload.body {
                    if p.action == .updateRecord, let current = model.record(p.targetID) {
                        DiffView(lines: TextDiff.lines(from: current.body, to: b)).frame(minHeight: 200)
                    } else {
                        Text(b).font(Theme.serif(14)).textSelection(.enabled)
                    }
                }
                ForEach((payload.fields ?? [:]).sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                    HStack(alignment: .firstTextBaseline) { Text(k).foregroundStyle(.secondary).frame(width: 120, alignment: .trailing); Text(v) }
                        .font(.callout)
                }
                ForEach(payload.links ?? [], id: \.to) { l in
                    Text("→ \(Relation(rawValue: l.relation)?.forward ?? l.relation) \(model.record(l.to)?.displayTitle ?? l.to)").font(.callout)
                }
            }
        case .link, .addEvidence:
            VStack(alignment: .leading, spacing: 6) {
                SectionHeader(p.action == .addEvidence ? "Evidence" : "Connection")
                Text(model.record(payload.from)?.displayTitle ?? "?").font(Theme.serif(15, .medium))
                Text(Relation(rawValue: payload.relation ?? "")?.forward ?? "related to").foregroundStyle(.secondary)
                Text(model.record(payload.to)?.displayTitle ?? "?").font(Theme.serif(15, .medium))
                if let s = payload.strength { Text("Strength: \(s)").font(.callout) }
                if let l = payload.locator { Text("Where: \(l)").font(.callout) }
                if let n = payload.note { Text(n).font(.callout).foregroundStyle(.secondary) }
            }
        case .reviseManuscript:
            if let m = model.record(p.targetID) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionHeader("Revision of “\(m.displayTitle)”")
                    let lines = TextDiff.lines(from: m.body, to: payload.body ?? m.body)
                    let s = TextDiff.summary(lines)
                    Text("+\(s.added) −\(s.removed) lines. Accepting keeps the current text in history; an approved manuscript returns to Review.")
                        .font(.caption).foregroundStyle(.secondary)
                    DiffView(lines: lines).frame(minHeight: 360)
                }
            }
        }
    }
}

struct DeletedList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let deleted = { _ = model.revision; return model.perform { try model.store.deletedRecords() } ?? [] }()
        List(selection: $model.selectedRevisionID) {
            ForEach(deleted) { r in
                VStack(alignment: .leading, spacing: 2) {
                    Label(r.title.isEmpty ? "Untitled" : r.title, systemImage: r.kind.symbol)
                    Text("\(r.kind.title) · deleted \(r.createdAt.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                }
                .tag(r.id)
            }
        }
        .overlay { if deleted.isEmpty { ContentUnavailableView("Nothing deleted", systemImage: "trash") } }
        .navigationTitle("Recently Deleted")
    }
}

struct DeletedDetail: View {
    @Environment(AppModel.self) private var model
    let revisionID: String

    var body: some View {
        if let r = model.perform({ try model.store.revision(revisionID) }) ?? nil {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Label(r.kind.title, systemImage: r.kind.symbol).foregroundStyle(.secondary)
                    Text(r.title).font(Theme.serif(24, .semibold))
                    Button("Restore") {
                        if let restored = model.perform({ try model.store.restore(r.id) }) { model.open(restored.id) }
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                    Text("Restores the record and the connections whose other end still exists.").font(.caption).foregroundStyle(.secondary)
                    MarkdownPreview(text: r.body)
                }
                .padding(26)
                .frame(maxWidth: 820, alignment: .leading)
            }
        }
    }
}
