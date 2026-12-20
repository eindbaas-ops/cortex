import CortexDomain

import Foundation

/// Starts the person's configured agent command for a request. The command is a setting in the
/// database (`agent.command`), shared by CORTEX and the Composer. Empty: requests wait for any
/// agent that polls `cortex requests`. Agents can only propose; see docs/AGENTS.md.
public enum AgentRunner {
    public static let settingKey = "agent.command"

    public static func command(_ store: RecordStore) -> String {
        ((try? store.setting(settingKey)) ?? nil)?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    public static func setCommand(_ command: String, store: RecordStore) throws {
        let c = command.trimmingCharacters(in: .whitespaces)
        try store.setSetting(settingKey, c.isEmpty ? nil : c)
    }

    /// Runs the command in a login shell with CORTEX_REQUEST, CORTEX_DB and CORTEX_AGENT set,
    /// logging to `<support>/Agents/<request>.log`. Returns false when no command is set.
    @discardableResult
    public static func start(_ r: AgentRequest, store: RecordStore,
                             onExit: (@Sendable (Int32, URL) -> Void)? = nil) -> Bool {
        let command = command(store)
        guard !command.isEmpty else { return false }
        let logs = store.supportDirectory.appendingPathComponent("Agents", isDirectory: true)
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let log = logs.appendingPathComponent("\(r.id).log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", command]
        var env = ProcessInfo.processInfo.environment
        env["CORTEX_REQUEST"] = r.id
        env["CORTEX_AGENT"] = env["CORTEX_AGENT"] ?? "assistant"
        env["CORTEX_DB"] = (try? RecordStore.defaultPath()) ?? ""
        p.environment = env
        if let h = try? FileHandle(forWritingTo: log) { p.standardOutput = h; p.standardError = h }
        p.terminationHandler = { proc in onExit?(proc.terminationStatus, log) }
        do { try p.run(); return true } catch { return false }
    }
}
