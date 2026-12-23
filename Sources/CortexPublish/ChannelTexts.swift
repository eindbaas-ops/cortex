import CortexDomain
import Foundation

/// Where a piece can be announced besides Convergency. CORTEX has no account on any of them: it prepares a text and
/// opens the channel's own window with it, where you are signed in and press the button yourself.
public enum Channel: String, CaseIterable, Codable, Sendable, Identifiable {
    case linkedin, x, substack, bluesky, threads

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .linkedin: "LinkedIn"
        case .x: "X"
        case .bluesky: "Bluesky"
        case .threads: "Threads"
        case .substack: "Substack"
        }
    }

    /// Longest post the channel takes; nil when there is no practical limit.
    public var limit: Int? {
        switch self {
        case .linkedin: 3000
        case .x: 280
        case .bluesky: 300
        case .threads: 500
        case .substack: nil
        }
    }

    /// The channel's window with the text filled in; nil when the text has to be pasted.
    public func composeURL(_ text: String) -> URL? {
        let base: String
        switch self {
        case .linkedin: base = "https://www.linkedin.com/feed/?shareActive=true&text="
        case .x: base = "https://x.com/intent/post?text="
        case .bluesky: base = "https://bsky.app/intent/compose?text="
        case .threads: base = "https://www.threads.com/intent/post?text="
        case .substack: return nil
        }
        let safe = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)..<Unicode.Scalar(128)))
            .union(CharacterSet(charactersIn: "-._~"))
        return text.addingPercentEncoding(withAllowedCharacters: safe).flatMap { URL(string: base + $0) }
    }

    /// Where to paste the text, for a channel that cannot be opened with it filled in.
    public var pasteURL: URL? { self == .substack ? URL(string: "https://substack.com/home") : nil }

    /// A first version from the piece itself. Short posts use only your own words: quoted passages, headings,
    /// citations and private %% comments are left out.
    public func prepare(title: String, abstract: String, body: String, publicURL: String?) -> String {
        let abstract = abstract.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = Self.paragraphs(body)
        let own = all.filter { $0.range(of: #"^(>|#|- |\* |\d+\. )"#, options: .regularExpression) == nil }
        let link = publicURL.map { "\n\n" + $0 } ?? ""
        switch self {
        case .linkedin:
            return Self.cut(([title, abstract] + own.prefix(4)).filter { !$0.isEmpty }.joined(separator: "\n\n"), 2600) + link
        case .substack:
            let text = all.map { $0.replacingOccurrences(of: #"(?m)^(#+ *|> ?)"#, with: "", options: .regularExpression) }
            return ([title, abstract] + text).filter { !$0.isEmpty }.joined(separator: "\n\n") + link
        case .x, .bluesky, .threads:
            return Self.cut(!abstract.isEmpty ? abstract : own.first ?? title, limit! - link.count) + link
        }
    }

    static func paragraphs(_ markdown: String) -> [String] {
        var t = WordCount.stripPrivate(markdown)
        for (pattern, with) in [(#" ?\[\s*-?@[^\]\n]+\]"#, ""), (#"!\[[^\]]*\]\([^)]*\)"#, ""), (#"\[\[(?:[^\]|]*\|)?([^\]]+)\]\]"#, "$1"),
                                (#"\[([^\]]+)\]\([^)]*\)"#, "$1"), (#"(\*\*|__)(.+?)\1"#, "$2"), (#"(?<![\w*])\*([^*\n]+)\*(?![\w*])"#, "$1"), (#"`([^`\n]+)`"#, "$1")] {
            t = t.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        return t.replacingOccurrences(of: #"\n[ \t]*\n"#, with: "\n\n", options: .regularExpression).components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Ends at a sentence when that keeps at least half, otherwise at a word.
    static func cut(_ text: String, _ max: Int) -> String {
        guard text.count > max, max > 1 else { return text }
        let head = String(text.prefix(max - 1))
        if let end = head.range(of: #"[.!?] "#, options: [.regularExpression, .backwards])?.lowerBound,
           head.distance(from: head.startIndex, to: end) > max / 2 { return String(head[...end]) }
        return head.split(separator: " ").dropLast().joined(separator: " ") + "…"
    }
}
