import CortexDomain
import CortexStore
import CortexWriting
import CryptoKit
import Foundation

/// What CORTEX sends to n8n, and nothing else: the approved text of one manuscript,
/// its public bibliography and the figures it uses. Versioned by `schema`.
public struct PublicationPayload: Codable, Hashable, Sendable {
    public var schema = "cortex.publication/v1"
    /// Stable article identifier (the manuscript's record id; never changes across revisions).
    public var articleID: String
    /// 1 for the first publication, then incremented for every newly approved revision.
    public var revision: Int
    public var idempotencyKey: String
    public var title: String
    public var subtitle: String
    public var slug: String
    public var abstract: String
    public var byline: String
    public var collection: String
    public var keywords: [String]
    public var language: String
    public var approvedAt: Date
    public var firstPublishedAt: Date?
    public var wordCount: Int
    public var contentMarkdown: String
    public var contentHTML: String
    public var bibliography: [PublicReference]
    public var media: [PublicMedia]
    public var generator = "CORTEX 2.0"
}

public struct PublicReference: Codable, Hashable, Sendable {
    public var citekey: String
    public var formatted: String
    public var formattedHTML: String
    public var authors: [String]
    public var year: String
    public var title: String
    public var container: String
    public var doi: String
    public var url: String
}

public struct PublicMedia: Codable, Hashable, Sendable {
    public var filename: String
    public var mime: String
    public var bytes: Int
    public var sha256: String
    /// Path used in `content_html` (`media/<filename>`).
    public var path: String
    public var dataBase64: String
}

/// A payload ready to send, with the exact bytes and their hash. Publishing checks that the
/// hash still matches what the person approved in the preview.
public struct PreparedPublication: Sendable {
    public var payload: PublicationPayload
    public var json: Data
    public var sha256: String
    public var rendered: RenderedManuscript
    public var revisionID: String

    public var prettyJSON: String {
        guard let obj = try? JSONSerialization.jsonObject(with: json),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            return String(data: json, encoding: .utf8) ?? ""
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Same as `prettyJSON`, with media bytes shortened so the preview stays readable.
    public var previewJSON: String {
        var p = payload
        p.media = p.media.map { var m = $0; m.dataBase64 = "<\(m.bytes) bytes, sha256 \(m.sha256.prefix(12))…>"; return m }
        guard let data = try? PublicationPayload.encoder.encode(p),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(data: pretty, encoding: .utf8) ?? ""
    }
}

extension PublicationPayload {
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.keyEncodingStrategy = .convertToSnakeCase
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

public func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
