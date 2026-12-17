import AppKit
import CortexDomain
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (`swift run`) rather than from the .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
struct CortexApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.live()

    var body: some Scene {
        Window("CORTEX", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 1000, minHeight: 640)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.refresh() // pick up changes made by the `cortex` CLI or an import elsewhere
                }
        }
        .defaultSize(width: 1320, height: 840)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Quick Capture…") { model.showCapture = true }
                    .keyboardShortcut("k", modifiers: .command)
                Button("New Record") { model.newRecord() }
                    .keyboardShortcut("n", modifiers: .command)
            }
            CommandGroup(after: .importExport) {
                Button("Import Markdown Folder…") { model.importMarkdown() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                Button("Export to Markdown (Obsidian)…") { model.exportMarkdown() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Divider()
                Button("Show Database in Finder") { model.revealDatabase() }
            }
            CommandMenu("Go") {
                Button("Dashboard") { model.selection = .dashboard }.keyboardShortcut("1", modifiers: .command)
                Button("Inbox") { model.selection = .kind(.note) }.keyboardShortcut("2", modifiers: .command)
                Button("All Records") { model.selection = .all }.keyboardShortcut("3", modifiers: .command)
            }
        }

        MenuBarExtra("CORTEX capture", systemImage: "brain.head.profile") {
            MenuBarCapture().environment(model)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Capture from the menu bar without switching to the main window.
struct MenuBarCapture: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var last: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Capture to CORTEX").font(.headline)
            TextField("idea: … #tag !2 due:2027-01-31", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .onSubmit(save)
            HStack {
                if let last { Label(last, systemImage: "checkmark").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(text.isEmpty)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private func save() {
        if let r = model.capture(text) {
            last = "\(r.kind.title): \(r.title)"
            text = ""
        }
    }
}
