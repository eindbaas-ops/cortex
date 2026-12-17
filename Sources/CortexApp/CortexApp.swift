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
    @State private var model: AppModel = {
        let m = AppModel.live()
        AppModelHolder.shared = m
        return m
    }()

    var body: some Scene {
        Window("CORTEX", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 1080, minHeight: 680)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.refresh() // pick up changes made by the `cortex` CLI, agents or imports
                }
        }
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Capture…") { model.showCapture = true }
                    .keyboardShortcut("k", modifiers: .command)
                Button("New Record") { model.newRecord() }
                    .keyboardShortcut("n", modifiers: .command)
                Button("New Manuscript") { model.newManuscript() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Divider()
                Button("Connect Selected Record…") { model.linkingRecordID = model.selectedRecordID }
                    .keyboardShortcut("l", modifiers: .command)
                    .disabled(model.selectedRecordID == nil)
            }
            CommandGroup(after: .importExport) {
                Menu("Import") {
                    Button("Markdown or Obsidian Folder…") { model.beginImport(.markdown) }
                        .keyboardShortcut("i", modifiers: [.command, .shift])
                    Button("Notion Export…") { model.beginImport(.notion) }
                    Button("BibTeX Library…") { model.beginImport(.bibtex) }
                }
                Button("Export Everything to Markdown (Obsidian)…") { model.exportMarkdown() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Divider()
                Button("Open Example Dossier") { model.loadExampleDossier() }
                Button("Publishing Settings…") { model.showPublishingSettings = true }
                Button("Show Database in Finder") { model.revealDatabase() }
            }
            CommandMenu("Go") {
                Button("Research Desk") { model.selection = .desk }.keyboardShortcut("1", modifiers: .command)
                Button("Inbox") { model.selection = .inbox }.keyboardShortcut("2", modifiers: .command)
                Button("Dossiers") { model.selection = .kind(.dossier) }.keyboardShortcut("3", modifiers: .command)
                Button("Library") { model.selection = .library }.keyboardShortcut("4", modifiers: .command)
                Button("Theories") { model.selection = .kind(.theory) }.keyboardShortcut("5", modifiers: .command)
                Button("Manuscripts") { model.selection = .kind(.manuscript) }.keyboardShortcut("6", modifiers: .command)
                Button("Publications") { model.selection = .publications }.keyboardShortcut("7", modifiers: .command)
                Button("Courses") { model.selection = .kind(.course) }.keyboardShortcut("8", modifiers: .command)
                Button("Agent Proposals") { model.selection = .proposals }.keyboardShortcut("9", modifiers: .command)
                Divider()
                Button("All Records") { model.selection = .all }.keyboardShortcut("0", modifiers: .command)
            }
            CommandMenu("Writing") {
                Button(model.focusMode ? "Leave Focus Mode" : "Focus Mode") { model.focusMode.toggle() }
                    .keyboardShortcut("f", modifiers: [.command, .control])
                Button(model.showOutline ? "Hide Outline" : "Show Outline") { model.showOutline.toggle() }
                    .keyboardShortcut("o", modifiers: [.command, .option])
                Divider()
                ForEach(Array(StudioPane.allCases.enumerated()), id: \.offset) { i, pane in
                    Button("Show \(pane.title)") { model.studioPane = pane }
                        .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: [.command, .option])
                }
                Button("Hide Side Pane") { model.studioPane = nil }
                    .keyboardShortcut("0", modifiers: [.command, .option])
            }
        }

        MenuBarExtra("CORTEX capture", systemImage: "books.vertical") {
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
            TextField("An idea, quote: …, a link, theory: … #tag", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...5)
                .onSubmit(save)
            HStack {
                if let last { Label(last, systemImage: "checkmark").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(text.isEmpty)
            }
        }
        .padding(14)
        .frame(width: 360)
    }

    private func save() {
        if let r = model.capture(text) {
            last = "\(r.kind.title): \(r.displayTitle)"
            text = ""
        }
    }
}
