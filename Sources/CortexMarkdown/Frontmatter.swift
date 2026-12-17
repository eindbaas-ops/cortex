import Foundation

/// The subset of YAML that Obsidian properties use: scalars, inline lists `[a, b]`
/// and block lists (`- a`). Nested maps are not needed and not supported.
public enum FrontmatterValue: Equatable {
    case scalar(String)
    case list([String])

    public var string: String? {
        switch self {
        case .scalar(let s): s
        case .list(let l): l.first
        }
    }

    public var list: [String] {
        switch self {
        case .scalar(let s): s.isEmpty ? [] : s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        case .list(let l): l
        }
    }
}

public struct Frontmatter {
    public var keys: [String] = []
    public var values: [String: FrontmatterValue] = [:]

    public init() {}

    public subscript(key: String) -> FrontmatterValue? {
        get { values[key] }
        set {
            if values[key] == nil, newValue != nil { keys.append(key) }
            if newValue == nil { keys.removeAll { $0 == key } }
            values[key] = newValue
        }
    }

    /// Splits a Markdown document into its frontmatter and body.
    public static func split(_ document: String) -> (Frontmatter, String) {
        let text = document.replacingOccurrences(of: "\r\n", with: "\n")
        guard text.hasPrefix("---\n") else { return (Frontmatter(), text) }
        let lines = text.components(separatedBy: "\n")
        guard let end = lines.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }) else {
            return (Frontmatter(), text)
        }
        let fm = parse(lines[1..<end].joined(separator: "\n"))
        let body = lines[(end + 1)...].joined(separator: "\n")
        return (fm, body.hasPrefix("\n") ? String(body.dropFirst()) : body)
    }

    public static func parse(_ yaml: String) -> Frontmatter {
        var fm = Frontmatter()
        var currentListKey: String?
        for rawLine in yaml.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if trimmed.hasPrefix("- "), let key = currentListKey {
                let item = unquote(String(trimmed.dropFirst(2)))
                if case .list(let existing) = fm[key] { fm[key] = .list(existing + [item]) } else { fm[key] = .list([item]) }
                continue
            }
            guard let colon = rawLine.firstIndex(of: ":"), !rawLine.hasPrefix(" ") else { continue }
            let key = String(rawLine[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(rawLine[rawLine.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if value.isEmpty {
                currentListKey = key
                fm[key] = .list([])
            } else if value.hasPrefix("["), value.hasSuffix("]") {
                currentListKey = nil
                fm[key] = .list(splitInlineList(String(value.dropFirst().dropLast())))
            } else {
                currentListKey = nil
                fm[key] = .scalar(unquote(value))
            }
        }
        return fm
    }

    public func render() -> String {
        var out = "---\n"
        for key in keys {
            guard let value = values[key] else { continue }
            switch value {
            case .scalar(let s): out += "\(key): \(Frontmatter.quote(s))\n"
            case .list(let items):
                if items.isEmpty { out += "\(key): []\n"; continue }
                out += "\(key):\n" + items.map { "  - \(Frontmatter.quote($0))\n" }.joined()
            }
        }
        return out + "---\n"
    }

    static func quote(_ s: String) -> String {
        let needs = s.isEmpty || s.contains(": ") || s.contains("#") || s.contains("\"") || s.contains("\n")
            || s.hasPrefix("[") || s.hasPrefix("{") || s.hasPrefix("-") || s.hasPrefix("*") || s.hasPrefix("&")
            || s.hasPrefix("!") || s.hasPrefix("'") || s.hasPrefix(" ") || s.hasSuffix(" ") || s.hasSuffix(":")
            || ["true", "false", "yes", "no", "null", "~"].contains(s.lowercased())
        guard needs else { return s }
        let escaped = s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }

    static func unquote(_ s: String) -> String {
        if s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\"") {
            var out = ""
            var escaping = false
            for ch in s.dropFirst().dropLast() {
                if escaping {
                    out.append(ch == "n" ? "\n" : ch)
                    escaping = false
                } else if ch == "\\" {
                    escaping = true
                } else {
                    out.append(ch)
                }
            }
            return out
        }
        if s.count >= 2, s.hasPrefix("'"), s.hasSuffix("'") {
            return String(s.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return s
    }

    static func splitInlineList(_ s: String) -> [String] {
        var items: [String] = []
        var current = ""
        var quote: Character?
        var depth = 0
        for ch in s {
            if let q = quote {
                current.append(ch)
                if ch == q { quote = nil }
            } else if ch == "\"" || ch == "'" {
                quote = ch
                current.append(ch)
            } else if ch == "[" {
                depth += 1
                current.append(ch)
            } else if ch == "]" {
                depth -= 1
                current.append(ch)
            } else if ch == ",", depth == 0 {
                items.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        items.append(current)
        return items.map { unquote($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
    }
}
