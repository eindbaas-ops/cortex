import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct Fetched: Sendable {
    public var status: Int
    public var data: Data
    public var url: URL
    public var contentType: String
    public var etag: String
    public var modified: String
}

public enum FetchProblem: Error, CustomStringConvertible {
    case address, tooLarge, failed(String)
    public var description: String {
        switch self {
        case .address: "Only public web addresses can be fetched."
        case .tooLarge: "The answer was too large."
        case .failed(let m): m
        }
    }
}

/// Downloads public web pages: size-limited, no cookies, and never an address on this Mac or its network,
/// because feeds are written by strangers and may point anywhere.
public final class NewsFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public typealias Completion = @Sendable (Result<Fetched, FetchProblem>) -> Void
    private struct Job { var data = Data(); var limit: Int; var tooLarge = false; var blocked = false; var done: Completion }
    private var jobs: [Int: Job] = [:]
    private let lock = NSLock()
    private var session: URLSession!

    public override init() {
        super.init()
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 40
        c.httpShouldSetCookies = false
        c.httpMaximumConnectionsPerHost = 2
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }

    /// The session keeps its delegate alive until this is called.
    public func stop() { session.invalidateAndCancel() }

    public static func isPublic(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil,
              var host = url.host?.lowercased(), !host.isEmpty else { return false }
        while host.hasSuffix(".") { host.removeLast() }
        if host.contains(":") { return false } // IPv6 literals: no public site needs one
        if host == "localhost" || [".localhost", ".local", ".internal", ".lan", ".home.arpa"].contains(where: host.hasSuffix) || !host.contains(".") { return false }
        // Any all-numeric form (also 0x7f.1 or 127.1) is an address, not a name.
        let last = host.split(separator: ".").last ?? ""
        return !(last.allSatisfy(\.isNumber) || last.hasPrefix("0x"))
    }

    public func get(_ url: URL, limit: Int = 8_000_000, headers: [String: String] = [:], done: @escaping Completion) {
        guard Self.isPublic(url) else { return done(.failure(.address)) }
        var r = URLRequest(url: url)
        r.setValue("Mozilla/5.0 (compatible; CORTEX/3.0; personal feed reader)", forHTTPHeaderField: "User-Agent")
        for (k, v) in headers where !v.isEmpty { r.setValue(v, forHTTPHeaderField: k) }
        let task = session.dataTask(with: r)
        lock.withLock { jobs[task.taskIdentifier] = Job(limit: limit, done: done) }
        task.resume()
    }

    public func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if let u = request.url, Self.isPublic(u) { return completionHandler(request) }
        lock.withLock { jobs[task.taskIdentifier]?.blocked = true }
        completionHandler(nil)
    }

    public func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let over = lock.withLock { () -> Bool in
            guard var j = jobs[dataTask.taskIdentifier] else { return false }
            j.data.append(data)
            j.tooLarge = j.data.count > j.limit
            jobs[dataTask.taskIdentifier] = j
            return j.tooLarge
        }
        if over { dataTask.cancel() }
    }

    public func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let j = lock.withLock({ jobs.removeValue(forKey: task.taskIdentifier) }) else { return }
        if j.blocked { return j.done(.failure(.address)) }
        if j.tooLarge { return j.done(.failure(.tooLarge)) }
        guard error == nil, let h = task.response as? HTTPURLResponse, let url = h.url else {
            return j.done(.failure(.failed(error?.localizedDescription ?? "No answer")))
        }
        func header(_ n: String) -> String { h.value(forHTTPHeaderField: n) ?? "" }
        guard h.statusCode == 304 || (200..<300).contains(h.statusCode) else {
            return j.done(.failure(.failed(h.statusCode == 403 || h.statusCode == 401 ? "The site refuses automatic readers (\(h.statusCode))."
                                                                                       : "The site answered with error \(h.statusCode).")))
        }
        j.done(.success(Fetched(status: h.statusCode, data: j.data, url: url, contentType: header("Content-Type"),
                                etag: header("ETag"), modified: header("Last-Modified"))))
    }
}
