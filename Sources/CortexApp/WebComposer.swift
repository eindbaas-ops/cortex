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
        guard let url = try? ComposerLinks.url(store: store, context: context) else { return false }
        return NSWorkspace.shared.open(url)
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
