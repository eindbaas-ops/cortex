import AppKit
import CortexDomain
import CortexStore
import SwiftUI

/// Asking an agent from inside CORTEX. The request carries what the person is looking at
/// (workspace, dossier, path, selected records). An agent answers with proposals through the
/// `cortex` CLI; they appear beside the records they affect and change nothing until accepted.
extension AppModel {
    /// Shell command that answers a request (a database setting shared with the Composer).
    var agentCommand: String {
        get { _ = revision; return AgentRunner.command(store) }
        set { perform { try AgentRunner.setCommand(newValue, store: store) } }
    }

    /// What an agent should know about the current screen.
    func agentContext(view: String = "") -> AgentContext {
        let trailRecords = trail.compactMap { record($0) }
        let selected = (gridSelection.isEmpty ? [selectedRecordID ?? trail.last].compactMap { $0 } : gridSelection).compactMap { record($0) }
        let dossier = (trailRecords + selected).first { $0.kind == .dossier }
            ?? selected.lazy.compactMap { r in self.connections(r.id).first { $0.other.kind == .dossier }?.other }.first
        let scope = selection.map { " · \($0.scopeTitle)" } ?? ""
        return AgentContext(workspace: workspace.title + scope, view: view, dossier: dossier, trail: trailRecords, selection: selected)
    }

    /// Records the request and, if an agent command is set, starts it.
    @discardableResult
    func askAgent(_ instruction: String, view: String = "") -> AgentRequest? {
        guard let r = perform({ try store.createAgentRequest(AgentRequest(instruction: instruction, context: agentContext(view: view))) })
        else { return nil }
        lastAgentRequestID = r.id
        runAgent(for: r)
        return r
    }

    func runAgent(for r: AgentRequest) {
        let started = AgentRunner.start(r, store: store) { status, log in
            Task { @MainActor [weak self] in
                self?.runningAgents.remove(r.id)
                if status != 0 {
                    self?.message = "The agent for “\(r.instruction.prefix(60))” stopped with status \(status). Its log is in \(log.path)."
                }
                self?.refresh()
            }
        }
        if started { runningAgents.insert(r.id) }
    }

    func pendingProposals(touching id: RecordID) -> [Proposal] {
        _ = revision
        return perform { try store.pendingProposals(touching: id) } ?? []
    }
}

/// The command line at the bottom of a workspace: say what you want; the agent sees your context.
struct AgentCommandBar: View {
    @Environment(AppModel.self) private var model
    var view = ""
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let ctx = model.agentContext(view: view)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(.purple)
                TextField(placeholder(ctx), text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...4)
                    .focused($focused)
                    .onSubmit(send)
                Button("Ask", action: send)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline))
            if let id = model.lastAgentRequestID, let r = model.perform({ try model.store.agentRequest(id) }) ?? nil {
                RequestStatusLine(request: r)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func placeholder(_ c: AgentContext) -> String {
        let what = c.selection.count == 1 ? "“\(c.selection[0].title)”" : (c.selection.isEmpty ? "this workspace" : "the \(c.selection.count) selected records")
        return "Ask an agent about \(what)\(c.dossier.map { " in \($0.title)" } ?? "")…  (it proposes; you decide)"
    }

    private func send() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if model.askAgent(t, view: view) != nil { text = "" }
    }
}

struct RequestStatusLine: View {
    @Environment(AppModel.self) private var model
    let request: AgentRequest

    var body: some View {
        let proposals = model.perform { try model.store.proposals(requestID: request.id) } ?? []
        let pending = proposals.filter { $0.status == .pending }.count
        HStack(spacing: 6) {
            if model.runningAgents.contains(request.id) { ProgressView().controlSize(.mini) }
            Text(status(proposals.count, pending)).foregroundStyle(.secondary)
            if model.agentCommand.isEmpty {
                Button("Copy agent instructions") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("cortex request \(request.id.prefix(8))   # then answer with: cortex propose … --request \(request.id.prefix(8))",
                                                   forType: .string)
                }
                .buttonStyle(.link)
            }
            Spacer()
            if pending > 0 {
                Button("Review \(pending)") { model.selection = .proposals; model.setPresentation(.list, for: .review) }.buttonStyle(.link)
            }
        }
        .font(.caption)
        .padding(.horizontal, 4)
    }

    private func status(_ total: Int, _ pending: Int) -> String {
        let head = "Request \(request.id.prefix(8)) · \(request.status.rawValue)"
        if total == 0 { return head + (model.agentCommand.isEmpty ? " · waiting for an agent (`cortex requests`)" : " · agent working") }
        return head + " · \(total) proposal\(total == 1 ? "" : "s"), \(pending) to review" + (request.note.isEmpty ? "" : " · “\(request.note)”")
    }
}

/// Agent suggestions about one record, shown beside it with their reasons and the decision.
struct SuggestionsPanel: View {
    @Environment(AppModel.self) private var model
    let recordID: RecordID

    var body: some View {
        let list = model.pendingProposals(touching: recordID)
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("Agent suggestions (\(list.count))", systemImage: "sparkles")
                    .font(.caption.weight(.semibold)).foregroundStyle(.purple)
                ForEach(list) { p in SuggestionRow(proposal: p, recordID: recordID) }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.purple.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.purple.opacity(0.25)))
        }
    }
}

struct SuggestionRow: View {
    @Environment(AppModel.self) private var model
    let proposal: Proposal
    let recordID: RecordID

    var body: some View {
        let p = proposal
        VStack(alignment: .leading, spacing: 4) {
            Text(summary(p)).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            if !p.rationale.isEmpty {
                Text(p.rationale).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("by \(p.agent)").font(.caption2).foregroundStyle(.tertiary)
                Spacer()
                Button("Details") {
                    model.selection = .proposals
                    model.setPresentation(.list, for: .review)
                    model.selectedProposalID = p.id
                }
                .buttonStyle(.link).font(.caption)
                Button("Reject") { model.perform { try model.store.reject(p.id, note: "") } }.controlSize(.small)
                Button("Accept") { model.perform { try model.store.accept(p.id) } }
                    .controlSize(.small).buttonStyle(.borderedProminent).tint(Theme.accent)
            }
        }
    }

    private func summary(_ p: Proposal) -> String {
        let pl = p.payload
        switch p.action {
        case .createRecord:
            return "New \(pl.kind.flatMap(RecordKind.init(loose:))?.title.lowercased() ?? "note"): “\(pl.title ?? "")”"
        case .updateRecord:
            let parts = [pl.title.map { _ in "title" }, pl.body.map { _ in "text" }, pl.fields.map { "fields " + $0.keys.sorted().joined(separator: ", ") },
                         pl.tags.map { _ in "tags" }].compactMap { $0 }
            return "Change \(parts.joined(separator: ", "))"
        case .link, .addEvidence:
            let rel = Relation(rawValue: pl.relation ?? "")?.forward ?? "related to"
            let from = model.record(pl.from)?.displayTitle ?? "?", to = model.record(pl.to)?.displayTitle ?? "?"
            let strength = pl.strength.map { " (\($0))" } ?? ""
            return "\(from) \(rel) \(to)\(strength)"
        case .reviseManuscript:
            return "Revise the manuscript text"
        case .createManuscript:
            return "New manuscript draft: “\(pl.title ?? "")”"
        }
    }
}

/// ⌘J: ask an agent from anywhere, with the current context.
struct AgentCommandSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var command = ""

    var body: some View {
        let ctx = model.agentContext()
        VStack(alignment: .leading, spacing: 14) {
            Label("Ask an agent", systemImage: "sparkles").font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 3) {
                Text("Context sent with the request").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text("Workspace: \(ctx.workspace)").font(.caption)
                if let d = ctx.dossier { Text("Dossier: \(d.title)").font(.caption) }
                if !ctx.trail.isEmpty { Text("Path: " + ctx.trail.map(\.title).joined(separator: " › ")).font(.caption) }
                Text(ctx.selection.isEmpty ? "No record selected" : "Selected: " + ctx.selection.map(\.title).joined(separator: "; "))
                    .font(.caption).lineLimit(3)
            }
            TextField("What should the agent do?", text: $text, axis: .vertical)
                .lineLimit(3...8).textFieldStyle(.roundedBorder)
            Text("Agents only propose: new notes, evidence links, updates or manuscript revisions. Nothing changes until you accept it. They cannot publish or delete.")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Agent command") {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("e.g. claude -p \"$(cortex request $CORTEX_REQUEST)\" --allowedTools 'Bash(cortex:*)'", text: $command)
                        .textFieldStyle(.roundedBorder).font(.system(.caption, design: .monospaced))
                    Text("Runs in a login shell with CORTEX_REQUEST, CORTEX_DB and CORTEX_AGENT set. Leave empty to let an agent pick requests up with `cortex requests`.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Ask") {
                    model.agentCommand = command
                    if model.askAgent(text) != nil { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { command = model.agentCommand }
    }
}
