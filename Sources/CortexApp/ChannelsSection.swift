import AppKit
import CortexDomain
import CortexNews
import CortexPublish
import CortexStore
import SwiftUI

/// The last step for the other channels, beside publishing: each text as written in the hub, and a button that opens
/// the channel with it. Only an approved piece can be sent, and the channel's own button is always yours to press.
struct ChannelsSection: View {
    @Environment(AppModel.self) private var model
    let manuscript: Record
    let publicURL: String?
    @State private var kept: [String: String] = [:]
    @State private var copied: Channel?

    var body: some View {
        let ready = [Workflow.approved, Workflow.published].contains(manuscript.status)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionHeader("Channels")
                Spacer()
                Button("Edit Texts in the Hub") { WebComposer.shared.open(store: model.store, context: [("view", "hub"), ("tab", "channels"), ("piece", manuscript.id)]) }
                    .controlSize(.small)
            }
            Text(ready ? "Opens the channel in your browser with the text filled in. Nothing is posted until you post it there."
                       : "Approve this piece first. You can already shape the texts in the hub.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(Channel.allCases) { c in
                let text = kept[c.rawValue] ?? c.prepare(title: manuscript.title, abstract: manuscript.fields["abstract"] ?? "",
                                                         body: manuscript.body, publicURL: publicURL)
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(c.title).font(.callout.weight(.medium)).frame(width: 150, alignment: .leading)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(text).font(.callout).lineLimit(3).textSelection(.enabled)
                        HStack(spacing: 8) {
                            if let url = c.composeURL(text) {
                                Button("Open in \(c.title)") { NSWorkspace.shared.open(url) }.disabled(!ready)
                            }
                            if let url = c.pasteURL {
                                Button("Copy and Open \(c.title)") { copy(text, c); NSWorkspace.shared.open(url) }.disabled(!ready)
                            }
                            Button(copied == c ? "Copied" : "Copy") { copy(text, c) }
                            .disabled(!ready)
                            if let limit = c.limit, text.count > limit {
                                Text("\(text.count - limit) characters too long").font(.caption).foregroundStyle(.orange)
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .onAppear(perform: load)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in load() }
    }

    private func copy(_ text: String, _ c: Channel) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = c
    }

    /// Texts are edited in the browser, so they are read again whenever CORTEX comes to the front.
    private func load() {
        let path = NewsStore.path(besideDatabase: model.store.db.path)
        kept = (try? NewsStore(path: path).channelTexts(manuscript.id)) ?? [:]
    }
}
