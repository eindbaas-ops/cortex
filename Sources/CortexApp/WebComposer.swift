import AppKit
import Carbon
import CortexDomain
import CortexServer
import CortexStore

/// CORTEX hosts the authenticated API and the web Composer on 127.0.0.1 while it runs, and opens
/// Composer in the browser with the right context and a one-time pairing code.
@MainActor
final class WebComposer {
    static let shared = WebComposer()
    static let enabledKey = "composer.enabled"
    private var host: ComposerHost?
    private var hotKey: HotKey?
    private(set) var lastError: String?

    /// Starts the server (unless switched off, or another CORTEX process already serves the port)
    /// and the global capture shortcut ⌃⌥N.
    func start(store: RecordStore) {
        if hotKey == nil {
            hotKey = HotKey(keyCode: UInt32(kVK_ANSI_N), modifiers: UInt32(controlKey | optionKey)) { [weak self] in
                self?.open(store: store, context: [("mode", "quick")])
            }
        }
        guard host == nil, ((try? store.setting(Self.enabledKey)) ?? nil) != "0" else { return }
        do {
            let h = try ComposerHost(databasePath: try RecordStore.defaultPath(), port: ComposerLinks.port(store))
            h.start { [weak self] error in
                guard let error else { return }
                Task { @MainActor in
                    // Usually `cortex serve` already listening on the port: Composer still works through it.
                    self?.lastError = "\(error)"
                    self?.host = nil
                }
            }
            host = h
        } catch {
            lastError = "\(error)"
        }
    }

    func stop() {
        host?.stop()
        host = nil
    }

    /// Opens Composer in the default browser. Context: mode/text/title/url/file, open, article.
    @discardableResult
    func open(store: RecordStore, context: [(String, String)] = []) -> Bool {
        if let problem = serverProblem(store: store) {
            AppModelHolder.shared?.message = problem
            return false
        }
        guard let url = try? ComposerLinks.url(store: store, context: context) else { return false }
        return NSWorkspace.shared.open(url)
    }

    /// When this app is not the one serving Composer, checks that whatever answers on the port uses
    /// this database: otherwise its pairing codes would never be found and every link would "expire".
    private func serverProblem(store: RecordStore) -> String? {
        guard host == nil else { return nil }
        let port = ComposerLinks.port(store)
        switch ComposerLinks.probe(port: port, databasePath: store.db.path) {
        case .some(true):
            return nil
        case .some(false):
            return """
            Composer can't open: another CORTEX process is using port \(port) with a different (or older) database, \
            so this app's pairing links would be refused. It is often a `cortex serve` left running.

            Find it with:  lsof -nP -iTCP:\(port) -sTCP:LISTEN
            Quit it (or kill its PID), then quit and reopen CORTEX.
            """
        case .none:
            // Nothing is listening: the server stopped or never started. Try once more.
            start(store: store)
            return host == nil ? "Composer's server could not start on port \(port).\n\(lastError ?? "")" : nil
        }
    }
}

/// A system-wide keyboard shortcut (Carbon hot key: no accessibility permission needed).
final class HotKey {
    private var ref: EventHotKeyRef?
    nonisolated(unsafe) private static var actions: [UInt32: () -> Void] = [:]
    nonisolated(unsafe) private static var installed = false

    init(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        let id = UInt32(HotKey.actions.count + 1)
        HotKey.actions[id] = action
        if !HotKey.installed {
            HotKey.installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var hk = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &hk)
                DispatchQueue.main.async { HotKey.actions[hk.id]?() }
                return noErr
            }, 1, &spec, nil, nil)
        }
        RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: OSType(0x4354_5843), id: id), GetApplicationEventTarget(), 0, &ref)
    }

    deinit { if let ref { UnregisterEventHotKey(ref) } }
}
