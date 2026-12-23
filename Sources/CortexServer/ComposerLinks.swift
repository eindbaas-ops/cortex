import CortexNews
import CortexStore
import Foundation

/// Where the web Composer lives and how to open it with context.
///
/// Links carry their context in the URL fragment (never sent to the server, never logged):
///   #pair=<code>                 one-time pairing for a browser that has no session yet
///   #mode=quick|source|dialogue|concept|longform [&text=…] [&title=…] [&url=…] [&file=<record id>]
///   #open=<record id>            continue an existing record
///   #view=hub                    the news hub (news, saved pages, map, channels)
///   #article=<Convergency article id>   private editorial link from Convergency
public enum ComposerLinks {
    public static let defaultPort: UInt16 = 4310
    public static let portSetting = "composer.port"

    public static func port(_ store: RecordStore) -> UInt16 {
        ((try? store.setting(portSetting)) ?? nil).flatMap { UInt16($0) } ?? defaultPort
    }

    /// A short, stable fingerprint of a database file (not its path, which stays private).
    public static func databaseID(path: String) -> String {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        return String(APIAuth.sha(resolved).prefix(16))
    }

    /// What is listening on the Composer port, if anything: nil when nothing answers, otherwise
    /// whether it serves the database at `path`. Blocks for at most `timeout` seconds.
    public static func probe(port: UInt16, databasePath: String, timeout: TimeInterval = 1.5) -> Bool? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/api/v1/health") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("127.0.0.1:\(port)", forHTTPHeaderField: "Host")
        let done = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var value: Bool?? }
        let box = Box()
        URLSession.shared.dataTask(with: request) { data, _, _ in
            defer { done.signal() }
            guard let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return }
            box.value = .some(obj["database"] == databaseID(path: databasePath))
        }.resume()
        _ = done.wait(timeout: .now() + timeout + 0.5)
        return box.value ?? nil
    }

    /// A Composer URL with a fresh pairing code and the given context.
    public static func url(store: RecordStore, context: [(String, String)] = [], pair: Bool = true) throws -> URL {
        var items = context
        if pair { items.insert(("pair", try APIAuth(store: store).pairingCode()), at: 0) }
        var c = URLComponents()
        c.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        let fragment = c.percentEncodedQuery ?? ""
        return URL(string: "http://127.0.0.1:\(port(store))/composer/" + (fragment.isEmpty ? "" : "#" + fragment))!
    }

    /// The web Composer's files: `CORTEX_WEB_ROOT`, the app bundle's `Resources/composer`,
    /// or `web/composer` in the source tree (for development builds).
    public static func webRoot() -> URL? {
        let fm = FileManager.default
        func ok(_ u: URL) -> Bool { fm.fileExists(atPath: u.appendingPathComponent("index.html").path) }
        if let env = ProcessInfo.processInfo.environment["CORTEX_WEB_ROOT"], !env.isEmpty, ok(URL(fileURLWithPath: env)) {
            return URL(fileURLWithPath: env)
        }
        let exe = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
        var dir = exe.deletingLastPathComponent()
        for _ in 0..<8 {
            for candidate in [dir.appendingPathComponent("composer"), dir.appendingPathComponent("Resources/composer"),
                              dir.appendingPathComponent("web/composer")] where ok(candidate) {
                return candidate
            }
            dir = dir.deletingLastPathComponent()
        }
        if let r = Bundle.main.resourceURL?.appendingPathComponent("composer"), ok(r) { return r }
        return nil
    }
}

/// Runs the API until stopped: used by the CORTEX app and `cortex serve`.
public final class ComposerHost {
    public let server: HTTPServer
    public let api: ComposerAPI

    /// Opens its own connection to the database at `path` (never shares the caller's).
    public init(databasePath: String, port: UInt16, extraHosts: [String] = []) throws {
        let store = try RecordStore(path: databasePath)
        api = ComposerAPI(store: store, config: .init(port: port, extraHosts: extraHosts, webRoot: ComposerLinks.webRoot()))
        // A hub without fresh news is still a hub: Composer must start even if the news file cannot be opened.
        api.refresher = try? NewsRefresher(path: NewsStore.path(besideDatabase: databasePath))
        let api = api
        server = try HTTPServer(port: port) { api.handle($0) }
    }

    public func start(ready: (@Sendable (Error?) -> Void)? = nil) {
        let refresher = api.refresher
        server.start { error in
            // Only the process that serves the port fetches news.
            if error == nil { refresher?.start() }
            ready?(error)
        }
    }

    public func stop() {
        api.refresher?.stop()
        server.stop()
    }
}
