import CortexDomain
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 190, ideal: 214, max: 300)
        } detail: {
            WorkspaceView()
        }
        .onChange(of: model.focusMode) { _, focus in
            withAnimation(.easeInOut(duration: 0.2)) { columns = focus ? .detailOnly : .all }
        }
        .sheet(isPresented: $model.showCapture) { CaptureSheet() }
        .sheet(isPresented: $model.showAgentSheet) { AgentCommandSheet() }
        .sheet(item: Binding(get: { model.linkingRecordID.map(IDBox.init) }, set: { model.linkingRecordID = $0?.id })) {
            LinkPicker(sourceID: $0.id)
        }
        .sheet(item: Binding(get: { model.evidenceTargetID.map(IDBox.init) }, set: { model.evidenceTargetID = $0?.id })) {
            AddEvidenceSheet(claimID: $0.id)
        }
        .sheet(item: $model.importRequest) { ImportSheet(request: $0) }
        .sheet(isPresented: $model.showPublishingSettings) { PublishingSettingsSheet() }
        .alert("CORTEX", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        } message: {
            Text(model.message ?? "")
        }
    }
}

struct IDBox: Identifiable { let id: String }

/// Workspaces, not record types: each destination opens full width, with its own scopes inside.
struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List(selection: Binding<Workspace?>(get: { model.workspace }, set: { if let w = $0 { model.go(to: w) } })) {
            Section {
                ForEach(Workspace.principal) { row($0) }
            }
            Section {
                row(.inbox, model.count(.inbox))
                row(.review, model.count(.proposals))
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            Button { model.capture() } label: {
                Label("Capture", systemImage: "plus.bubble").frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .padding(10)
            .help("Quick Capture (⌘K)")
        }
    }

    private func row(_ w: Workspace, _ count: Int = 0) -> some View {
        Label(w.title, systemImage: w.symbol)
            .badge(count)
            .tag(w)
    }
}
