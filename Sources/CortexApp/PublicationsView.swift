import AppKit
import CortexDomain
import CortexPublish
import CortexStore
import CortexWriting
import SwiftUI

/// Manuscripts by publication status.
struct PublicationsList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let manuscripts = model.records(for: .kind(.manuscript))
        List(selection: $model.selectedRecordID) {
            ForEach(Workflow.statuses, id: \.self) { status in
                let items = manuscripts.filter { $0.status == status }
                if !items.isEmpty {
                    Section(status) {
                        ForEach(items) { m in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.displayTitle).font(Theme.serif(14, .medium)).lineLimit(2)
                                Text([m.fields["collection"] ?? "", "\(WordCount.count(m.body).formatted()) words"]
                                    .filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                            .tag(m.id)
                        }
                    }
                }
            }
        }
        .overlay {
            if manuscripts.isEmpty {
                ContentUnavailableView("No manuscripts", systemImage: "newspaper", description: Text("Write one in Writing ▸ Manuscripts (⇧⌘N)."))
            }
        }
        .navigationTitle("Publications")
        .toolbar {
            Button { model.showPublishingSettings = true } label: { Label("Publishing Settings", systemImage: "gearshape") }
                .help("n8n webhook, credential and dry-run mode")
        }
    }
}

/// The publication workflow for one manuscript: metadata, checks, approval, preview, publish, history.
struct PublicationPanel: View {
    @Environment(AppModel.self) private var model
    @State private var ctrl: DraftController
    @State private var prepared: PreparedPublication?
    @State private var confirmApprove = false

    init(manuscript: Record) {
        _ctrl = State(initialValue: DraftController(record: manuscript, model: AppModelHolder.shared!))
    }

    var body: some View {
        let m = ctrl.draft
        let service = PublicationService(store: model.store)
        let issues = { _ = model.revision; return model.perform { try service.issues(for: m) } ?? [] }()
        let blocking = issues.filter { $0.severity == .blocking }
        let state = { _ = model.revision; return model.perform { try model.store.publicationState(m.id) } }()
        let events = { _ = model.revision; return model.perform { try model.store.publicationEvents(of: m.id) } ?? [] }()
        let config = PublisherConfig.load(from: model.store)

        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ConflictBanner(controller: ctrl)
                VStack(alignment: .leading, spacing: 6) {
                    Text(m.displayTitle).font(Theme.serif(26, .semibold))
                    if let s = m.fields["subtitle"], !s.isEmpty { Text(s).font(Theme.serif(16)).italic().foregroundStyle(.secondary) }
                    WorkflowTrack(status: m.status)
                }

                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader("Article metadata")
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                        GridRow {
                            label("Slug")
                            HStack {
                                TextField("make-buy-or-prompt", text: ctrl.field("slug")).textFieldStyle(.roundedBorder)
                                Button("Suggest") { ctrl.field("slug").wrappedValue = PublicationService.suggestSlug(m.title) }
                            }
                        }
                        GridRow { label("Abstract"); TextField("Abstract", text: ctrl.field("abstract"), axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(3...10) }
                        GridRow { label("Collection"); TextField("Thematic collection", text: ctrl.field("collection")).textFieldStyle(.roundedBorder) }
                        GridRow { label("Keywords"); TextField("comma, separated", text: ctrl.field("keywords")).textFieldStyle(.roundedBorder) }
                        GridRow { label("Byline"); TextField("Author name", text: ctrl.field("byline")).textFieldStyle(.roundedBorder) }
                    }
                    Text("Changing metadata of an approved article sends it back to Review.").font(.caption).foregroundStyle(.tertiary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    SectionHeader("Checks")
                    if issues.isEmpty { Label([Workflow.draft, Workflow.review, Workflow.revised].contains(m.status) ? "Ready for approval." : "No issues.", systemImage: "checkmark.seal").foregroundStyle(.green) }
                    ForEach(issues) { i in
                        Label(i.message, systemImage: i.severity == .blocking ? "xmark.octagon" : "exclamationmark.triangle")
                            .foregroundStyle(i.severity == .blocking ? .red : .orange)
                            .font(.callout)
                    }
                }

                actions(m, blocking: blocking, state: state, config: config)

                if let s = state, s.revisionNumber > 0 || s.approvedAt != nil {
                    VStack(alignment: .leading, spacing: 6) {
                        SectionHeader("Publication")
                        if let a = s.approvedAt { Text("Approved \(a.formatted(date: .abbreviated, time: .shortened))").font(.callout) }
                        if s.revisionNumber > 0 { Text("Published revision \(s.revisionNumber)" + (s.publishedAt.map { " on \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")).font(.callout) }
                        if let u = s.publicURL, let url = URL(string: u) { Link(u, destination: url).font(.callout) }
                    }
                }

                if !events.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        SectionHeader("History")
                        ForEach(events) { e in
                            HStack(alignment: .firstTextBaseline) {
                                Text(e.createdAt.formatted(date: .abbreviated, time: .shortened)).frame(width: 150, alignment: .leading)
                                Text(e.action).fontWeight(.medium).frame(width: 70, alignment: .leading)
                                    .foregroundStyle(e.action == "failed" ? .red : e.action == "published" ? .green : .primary)
                                Text(e.revisionNumber > 0 ? "r\(e.revisionNumber)" : "").frame(width: 30, alignment: .leading)
                                Text(e.message).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                            }
                            .font(.caption)
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: model.revision) { _, _ in ctrl.reloadIfChangedElsewhere() }
        .sheet(item: Binding(get: { prepared.map(PreparedBox.init) }, set: { prepared = $0?.value })) { box in
            PublishSheet(manuscriptID: m.id, prepared: box.value)
        }
        .confirmationDialog("Approve this text for publication?", isPresented: $confirmApprove) {
            Button("Approve") { model.perform { try service.approve(m.id) } }
        } message: {
            Text("CORTEX pins the current text as the approved revision. Publishing sends exactly that revision; later edits need a new approval.")
        }
        .toolbar {
            Button { model.selection = .kind(.manuscript); model.selectedRecordID = m.id } label: { Label("Edit Manuscript", systemImage: "pencil") }
        }
    }

    @ViewBuilder
    private func actions(_ m: Record, blocking: [PublicationIssue], state: PublicationState?, config: PublisherConfig) -> some View {
        let service = PublicationService(store: model.store)
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader("Workflow")
            HStack(spacing: 10) {
                switch m.status {
                case Workflow.draft:
                    Button("Send to Review") { model.perform { try service.submitForReview(m.id) } }
                case Workflow.review, Workflow.revised:
                    Button("Approve for Publication…") { confirmApprove = true }
                        .buttonStyle(.borderedProminent).tint(Theme.accent)
                        .disabled(!blocking.isEmpty)
                    Button("Back to Draft") { model.setStatus(m, Workflow.draft) }
                case Workflow.approved:
                    Button(config.mode == .live ? "Preview & Publish…" : "Preview & Dry Run…") {
                        prepared = model.perform { try service.prepare(m.id) }
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                    Button("Withdraw Approval") { model.setStatus(m, Workflow.review) }
                case Workflow.published:
                    Button("Preview Published Payload") { prepared = model.perform { try service.prepare(m.id) } }
                    Text("Edit the text to start a revision.").font(.callout).foregroundStyle(.secondary)
                default:
                    EmptyView()
                }
            }
            Text(config.mode == .live ? "Mode: live — sends to \(config.endpoint.isEmpty ? "(no endpoint set)" : config.endpoint)"
                                      : "Mode: dry run — payloads are written to the Outbox folder; nothing leaves this Mac.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func label(_ s: String) -> some View {
        Text(s).font(.callout).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
    }
}

/// Bridges `PublicationPanel.init` (which needs the model before the environment is available).
@MainActor
enum AppModelHolder { static var shared: AppModel? }

struct PreparedBox: Identifiable {
    let value: PreparedPublication
    var id: String { value.sha256 }
}

struct WorkflowTrack: View {
    let status: String

    var body: some View {
        let steps = [Workflow.draft, Workflow.review, Workflow.approved, Workflow.published]
        let current = status == Workflow.revised ? 1 : steps.firstIndex(of: status) ?? 0
        HStack(spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                Text(i == 1 && status == Workflow.revised ? Workflow.revised : s)
                    .font(.caption.weight(i == current ? .semibold : .regular))
                    .foregroundStyle(i == current ? Theme.accent : i < current ? .primary : .secondary)
                if i < steps.count - 1 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
            }
        }
    }
}

/// Shows exactly what will be transmitted and requires explicit approval of that exact payload.
struct PublishSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let manuscriptID: RecordID
    let prepared: PreparedPublication
    @State private var tab = 0
    @State private var approved = false
    @State private var sending = false
    @State private var result: String?
    @State private var done = false

    var body: some View {
        let p = prepared.payload
        let config = PublisherConfig.load(from: model.store)
        VStack(alignment: .leading, spacing: 12) {
            Text(config.mode == .live ? "Publish to n8n" : "Dry Run").font(Theme.serif(20, .semibold))
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow { Text("Article").foregroundStyle(.secondary); Text("\(p.title) — /\(p.slug)") }
                GridRow { Text("Revision").foregroundStyle(.secondary); Text("\(p.revision)  ·  \(p.wordCount) words  ·  \(p.bibliography.count) references  ·  \(p.media.count) figures") }
                GridRow { Text("Destination").foregroundStyle(.secondary); Text(config.mode == .live ? config.endpoint : "Outbox folder on this Mac (nothing is sent)") }
                GridRow { Text("Payload").foregroundStyle(.secondary); Text("\(ByteCountFormatter.string(fromByteCount: Int64(prepared.json.count), countStyle: .file)) · SHA-256 \(prepared.sha256.prefix(16))…").font(.callout.monospaced()) }
            }
            .font(.callout)
            Picker("", selection: $tab) {
                Text("As readers will see it").tag(0)
                Text("Exact JSON").tag(1)
                Text("What is excluded").tag(2)
            }
            .pickerStyle(.segmented).labelsHidden()
            Group {
                switch tab {
                case 0: HTMLView(html: previewHTML)
                case 1:
                    ScrollView { Text(prepared.previewJSON).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading) }
                default:
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sent: the approved revision's title, subtitle, slug, abstract, byline, collection, keywords, text (Markdown and HTML), the formatted references it cites and the images it uses.")
                        Text("Never sent: your notes and other records, hypotheses, annotations, source PDFs and attachments, private %% comments, [[record links]] (only their labels remain), unapproved edits, and the webhook credential (it travels only in the request header).")
                        Text("The idempotency key \(p.idempotencyKey) lets n8n ignore a repeated delivery.").font(.caption.monospaced())
                    }
                    .font(.callout).padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .frame(minHeight: 340)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            Toggle("I approve transmitting exactly this content (SHA-256 \(prepared.sha256.prefix(12))…).", isOn: $approved)
                .toggleStyle(.checkbox)
            if let result { Text(result).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
            HStack {
                if sending { ProgressView().controlSize(.small); Text("Sending…").foregroundStyle(.secondary) }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(config.mode == .live ? "Publish" : "Write Dry Run") { send() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                    .disabled(!approved || sending || done)
            }
        }
        .padding(22)
        .frame(width: 820, height: 760)
    }

    private var previewHTML: String {
        var r = prepared.rendered
        let media = Dictionary(uniqueKeysWithValues: prepared.payload.media.map { ($0.path, "data:\($0.mime);base64,\($0.dataBase64)") })
        for (path, data) in media { r.bodyHTML = r.bodyHTML.replacingOccurrences(of: "src=\"\(path)\"", with: "src=\"\(data)\"") }
        return HTMLDocument.standalone(r)
    }

    private func send() {
        sending = true
        let publisher = Publisher(store: model.store)
        let sha = prepared.sha256
        Task {
            do {
                let r = try await publisher.publish(manuscriptID, confirmedSHA256: sha)
                switch r.outcome {
                case .dryRun(let url):
                    done = true
                    result = "Dry run written to \(url.path). The manuscript stays Approved."
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                case .published(let url):
                    done = true
                    result = "Published revision \(r.revision)" + (url.map { " — \($0)" } ?? "") + " after \(r.attempts) attempt(s)."
                case .alreadyPublished:
                    done = true
                    result = "This exact revision was already published; nothing was sent again."
                }
            } catch {
                result = "\(error)" + " You can fix this and press the button again; a retry reuses the same idempotency key."
            }
            sending = false
        }
    }
}

struct PublishingSettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var config = PublisherConfig()
    @State private var token = ""
    @State private var hasToken = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Publishing").font(Theme.serif(20, .semibold))
            Text("CORTEX → n8n → your public journal. CORTEX stays the private source of truth; n8n receives only approved articles.")
                .font(.callout).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Mode").foregroundStyle(.secondary)
                    Picker("", selection: $config.mode) { ForEach(PublishMode.allCases, id: \.self) { Text($0.title).tag($0) } }
                        .labelsHidden().frame(width: 260)
                }
                GridRow {
                    Text("Webhook URL").foregroundStyle(.secondary)
                    TextField("https://n8n.example.com/webhook/…", text: $config.endpoint).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Auth header").foregroundStyle(.secondary)
                    HStack {
                        TextField("Authorization", text: $config.authHeader).textFieldStyle(.roundedBorder).frame(width: 180)
                        TextField("Scheme (Bearer, or empty)", text: $config.authScheme).textFieldStyle(.roundedBorder).frame(width: 180)
                    }
                }
                GridRow {
                    Text("Credential").foregroundStyle(.secondary)
                    HStack {
                        SecureField(hasToken ? "Stored in Keychain — type to replace" : "Token or key", text: $token).textFieldStyle(.roundedBorder)
                        if hasToken {
                            Button("Remove") { Keychain.delete(); hasToken = false }
                        }
                    }
                }
                GridRow {
                    Text("Attempts").foregroundStyle(.secondary)
                    Stepper("\(config.maxAttempts) (retries on network errors, 429 and 5xx)", value: $config.maxAttempts, in: 1...6)
                }
            }
            if config.mode == .live, config.endpointURL == nil, !config.endpoint.isEmpty {
                Label("Use an https:// URL (plain http is allowed only for localhost).", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            Text("The credential is stored in your login Keychain (service \(Keychain.service)), never in the database or the payload.")
                .font(.caption).foregroundStyle(.tertiary)
            HStack {
                Button("Open Outbox") {
                    let url = model.store.supportDirectory.appendingPathComponent("Outbox", isDirectory: true)
                    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(url)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.perform {
                        try config.save(to: model.store)
                        if !token.isEmpty { try Keychain.set(token) }
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 640)
        .onAppear {
            config = PublisherConfig.load(from: model.store)
            hasToken = Keychain.get() != nil
        }
    }
}
