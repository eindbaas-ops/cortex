import Foundation
import Network

public struct HTTPRequest: Sendable {
    public var method: String
    public var path: String
    public var query: [String: String]
    /// Header names in lower case.
    public var headers: [String: String]
    public var body: Data

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { $1 })
        self.body = body
    }

    /// Parses `GET /a/b?x=1 HTTP/1.1` + headers + body; nil while incomplete.
    static func parse(_ data: Data) -> (HTTPRequest, Int)? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ")
        guard start.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for l in lines {
            guard let c = l.firstIndex(of: ":") else { continue }
            headers[l[..<c].trimmingCharacters(in: .whitespaces).lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = end.upperBound
        guard data.distance(from: bodyStart, to: data.endIndex) >= length else { return nil }
        let body = data[bodyStart..<data.index(bodyStart, offsetBy: length)]
        let target = String(start[1])
        let comps = URLComponents(string: target)
        let query = Dictionary((comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        let path = comps?.percentEncodedPath.removingPercentEncoding ?? target
        return (HTTPRequest(method: String(start[0]).uppercased(), path: path, query: query, headers: headers, body: Data(body)),
                data.distance(from: data.startIndex, to: bodyStart) + length)
    }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func json<T: Encodable>(_ value: T, status: Int = 200) -> HTTPResponse {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        let data = (try? enc.encode(value)) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store"], body: data)
    }

    public static func error(_ status: Int, _ message: String) -> HTTPResponse {
        json(["error": message], status: status)
    }

    public var jsonObject: Any? { try? JSONSerialization.jsonObject(with: body) }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 201: "Created"
        case 204: "No Content"
        case 302: "Found"
        case 304: "Not Modified"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 413: "Payload Too Large"
        case 421: "Misdirected Request"
        case 422: "Unprocessable Entity"
        default: status >= 500 ? "Server Error" : "Status"
        }
    }

    func serialised() -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        var h = headers
        h["Content-Length"] = String(body.count)
        h["Connection"] = "close"
        h["X-Content-Type-Options"] = "nosniff"
        h["Referrer-Policy"] = "no-referrer"
        for (k, v) in h.sorted(by: { $0.key < $1.key }) { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        return Data(head.utf8) + body
    }
}

/// A small HTTP/1.1 server on the loopback interface. One request per connection; requests are
/// handled one at a time on a serial queue, so the handler may use a non-thread-safe store.
public final class HTTPServer: @unchecked Sendable {
    public let port: UInt16
    private let listener: NWListener
    private let queue = DispatchQueue(label: "local.cortex.server")
    private let handler: (HTTPRequest) -> HTTPResponse
    private let maxBody = 20 * 1024 * 1024

    public init(host: String = "127.0.0.1", port: UInt16, handler: @escaping (HTTPRequest) -> HTTPResponse) throws {
        self.port = port
        self.handler = handler
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let p = NWEndpoint.Port(rawValue: port) else { throw URLError(.badURL) }
        params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: p)
        listener = try NWListener(using: params)
    }

    /// Starts listening; `ready` is called once with nil, or with the error that stopped it.
    public func start(ready: (@Sendable (Error?) -> Void)? = nil) {
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready?(nil)
            case .failed(let e): ready?(e)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.start(queue: self.queue)
            self.receive(c, Data())
        }
        listener.start(queue: queue)
    }

    public func stop() { listener.cancel() }

    private func receive(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let (req, _) = HTTPRequest.parse(buf) {
                self.respond(c, self.handler(req))
            } else if buf.count > self.maxBody {
                self.respond(c, .error(413, "Request too large"))
            } else if done || error != nil {
                c.cancel()
            } else {
                self.receive(c, buf)
            }
        }
    }

    private func respond(_ c: NWConnection, _ r: HTTPResponse) {
        c.send(content: r.serialised(), completion: .contentProcessed { _ in c.cancel() })
    }
}
