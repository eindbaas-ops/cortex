import Foundation

/// A small, dependency-free Markdown → HTML renderer for manuscripts: headings, paragraphs,
/// emphasis, code, links, images/figures, block quotes, nested lists, tables and rules.
/// All text is escaped; raw HTML in the source is shown as text, never passed through,
/// so a published article can only contain markup CORTEX generated.
public struct MarkdownHTML {
    /// Turns an image target (e.g. `attachment:<id>`) into a URL for `src`, or nil to drop the image.
    public var imageSource: (String) -> String? = { $0.hasPrefix("http") ? $0 : nil }
    /// Called for every `⟦n⟧` placeholder left by the manuscript renderer (citations, wikilinks).
    public var placeholder: (Int) -> String = { _ in "" }

    public init() {}

    public struct Heading: Hashable, Sendable {
        public var level: Int
        public var title: String
        public var anchor: String
    }

    public private(set) var headings: [Heading] = []
    private var figureCount = 0
    private var usedAnchors: [String: Int] = [:]

    public mutating func render(_ markdown: String) -> String {
        headings = []
        figureCount = 0
        usedAnchors = [:]
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        return renderBlocks(lines[...])
    }

    // MARK: Blocks

    private mutating func renderBlocks(_ lines: ArraySlice<String>) -> String {
        var out: [String] = []
        var i = lines.startIndex
        var paragraph: [String] = []

        func flush(_ me: inout MarkdownHTML) {
            guard !paragraph.isEmpty else { return }
            let text = paragraph.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
            paragraph = []
            if let fig = me.figure(text) { out.append(fig); return }
            out.append("<p>\(me.inline(text))</p>")
        }

        while i < lines.endIndex {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty { flush(&self); i += 1; continue }

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush(&self)
                let fence = String(trimmed.prefix(3))
                let lang = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.endIndex, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[i]); i += 1
                }
                i += 1
                let cls = lang.isEmpty ? "" : " class=\"language-\(escape(lang))\""
                out.append("<pre><code\(cls)>\(escape(code.joined(separator: "\n")))</code></pre>")
                continue
            }

            if let (level, title) = Self.heading(trimmed) {
                flush(&self)
                let anchor = uniqueAnchor(Self.slug(title))
                headings.append(Heading(level: level, title: Self.plain(title), anchor: anchor))
                out.append("<h\(level) id=\"\(anchor)\">\(inline(title))</h\(level)>")
                i += 1
                continue
            }

            if Self.isRule(trimmed) { flush(&self); out.append("<hr>"); i += 1; continue }

            if trimmed.hasPrefix(">") {
                flush(&self)
                var quote: [String] = []
                while i < lines.endIndex, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    var l = lines[i].trimmingCharacters(in: .whitespaces).dropFirst()
                    if l.hasPrefix(" ") { l = l.dropFirst() }
                    quote.append(String(l)); i += 1
                }
                out.append("<blockquote>\(renderBlocks(quote[...]))</blockquote>")
                continue
            }

            if i + 1 < lines.endIndex, trimmed.contains("|"), Self.isTableSeparator(lines[i + 1]) {
                flush(&self)
                var rows: [String] = [line]
                let align = Self.cells(lines[i + 1]).map { c -> String in
                    let t = c.trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix(":") && t.hasSuffix(":") { return " style=\"text-align:center\"" }
                    if t.hasSuffix(":") { return " style=\"text-align:right\"" }
                    return ""
                }
                i += 2
                while i < lines.endIndex, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    rows.append(lines[i]); i += 1
                }
                var html = "<table><thead><tr>"
                for (n, c) in Self.cells(rows[0]).enumerated() {
                    html += "<th\(n < align.count ? align[n] : "")>\(inline(c.trimmingCharacters(in: .whitespaces)))</th>"
                }
                html += "</tr></thead><tbody>"
                for row in rows.dropFirst() {
                    html += "<tr>"
                    for (n, c) in Self.cells(row).enumerated() {
                        html += "<td\(n < align.count ? align[n] : "")>\(inline(c.trimmingCharacters(in: .whitespaces)))</td>"
                    }
                    html += "</tr>"
                }
                out.append(html + "</tbody></table>")
                continue
            }

            if Self.listMarker(line) != nil {
                flush(&self)
                var block: [String] = []
                while i < lines.endIndex {
                    let l = lines[i]
                    if l.trimmingCharacters(in: .whitespaces).isEmpty {
                        // A blank line ends the list unless the next line continues it.
                        if i + 1 < lines.endIndex, Self.listMarker(lines[i + 1]) != nil || lines[i + 1].hasPrefix("  ") {
                            i += 1; continue
                        }
                        break
                    }
                    if Self.listMarker(l) == nil, !l.hasPrefix(" "), !l.hasPrefix("\t"), !block.isEmpty,
                       Self.heading(l.trimmingCharacters(in: .whitespaces)) != nil { break }
                    block.append(l); i += 1
                }
                out.append(renderList(block))
                continue
            }

            paragraph.append(line)
            i += 1
        }
        flush(&self)
        return out.joined(separator: "\n")
    }

    private mutating func renderList(_ lines: [String]) -> String {
        guard let first = lines.first, let marker = Self.listMarker(first) else { return "" }
        let baseIndent = Self.indent(first)
        let ordered = marker.ordered
        var items: [[String]] = []
        for l in lines {
            if let m = Self.listMarker(l), Self.indent(l) <= baseIndent {
                items.append([String(l.dropFirst(m.length))])
            } else if !items.isEmpty {
                items[items.count - 1].append(l)
            }
        }
        var html = ordered ? "<ol>" : "<ul>"
        for item in items {
            let head = item[0]
            let rest = Array(item.dropFirst())
            var content = inline(head.trimmingCharacters(in: .whitespaces))
            if head.hasPrefix("[ ] ") || head.hasPrefix("[x] ") {
                content = (head.hasPrefix("[x]") ? "☑ " : "☐ ") + inline(String(head.dropFirst(4)))
            }
            let nested = rest.filter { Self.listMarker($0) != nil }
            if !nested.isEmpty, let start = rest.firstIndex(where: { Self.listMarker($0) != nil }) {
                let text = rest[..<start].map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                if !text.isEmpty { content += " " + inline(text) }
                content += renderList(Array(rest[start...]))
            } else if !rest.isEmpty {
                content += " " + inline(rest.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " "))
            }
            html += "<li>\(content)</li>"
        }
        return html + (ordered ? "</ol>" : "</ul>")
    }

    /// A paragraph that is only an image becomes a numbered figure with its caption.
    private mutating func figure(_ text: String) -> String? {
        guard text.hasPrefix("!["), text.hasSuffix(")"), !text.contains("\n"),
              let close = text.range(of: "]("), text.filter({ $0 == "!" }).count >= 1 else { return nil }
        let caption = String(text[text.index(text.startIndex, offsetBy: 2)..<close.lowerBound])
        let target = String(text[close.upperBound..<text.index(before: text.endIndex)]).split(separator: " ").first.map(String.init) ?? ""
        guard !caption.contains("]("), let src = imageSource(target) else { return nil }
        figureCount += 1
        let cap = caption.isEmpty ? "" : "<figcaption><span class=\"figure-label\">Figure \(figureCount).</span> \(inline(caption))</figcaption>"
        return "<figure><img src=\"\(escape(src))\" alt=\"\(escape(Self.plain(caption)))\">\(cap)</figure>"
    }

    // MARK: Inline

    public func inline(_ text: String) -> String {
        // Code spans first: their content is literal.
        var codes: [String] = []
        var s = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "`") {
            s += rest[..<open]
            let after = rest[rest.index(after: open)...]
            if let close = after.firstIndex(of: "`") {
                codes.append("<code>\(escape(String(after[..<close])))</code>")
                s += "\u{E000}\(codes.count - 1)\u{E001}"
                rest = after[after.index(after: close)...]
            } else {
                s += rest[open...]
                rest = ""
            }
        }
        s += rest
        var html = escape(s)

        // Images (inline) and links. Brackets were not escaped, parentheses neither.
        html = replace(html, #"!\[([^\]]*)\]\(([^)\s]+)(?:\s+&quot;[^&]*&quot;)?\)"#) { g in
            guard let src = imageSource(unescape(g[2])) else { return g[1] }
            return "<img src=\"\(escape(src))\" alt=\"\(g[1])\">"
        }
        html = replace(html, #"\[([^\]]+)\]\(([^)\s]+)\)"#) { g in
            let url = unescape(g[2])
            guard url.hasPrefix("http://") || url.hasPrefix("https://") || url.hasPrefix("mailto:") || url.hasPrefix("#") else {
                return g[1]
            }
            return "<a href=\"\(escape(url))\">\(g[1])</a>"
        }
        html = replace(html, #"\*\*(?=\S)(.+?)(?<=\S)\*\*"#) { "<strong>\($0[1])</strong>" }
        html = replace(html, #"__(?=\S)(.+?)(?<=\S)__"#) { "<strong>\($0[1])</strong>" }
        html = replace(html, #"(?<![\*\w])\*(?=\S)(.+?)(?<=\S)\*(?!\*)"#) { "<em>\($0[1])</em>" }
        html = replace(html, #"(?<![_\w])_(?=\S)(.+?)(?<=\S)_(?![_\w])"#) { "<em>\($0[1])</em>" }
        html = replace(html, #"~~(?=\S)(.+?)(?<=\S)~~"#) { "<del>\($0[1])</del>" }
        html = replace(html, "\u{27E6}(\\d+)\u{27E7}") { placeholder(Int($0[1]) ?? -1) }
        html = replace(html, "\u{E000}(\\d+)\u{E001}") { codes[Int($0[1]) ?? 0] }
        return html.replacingOccurrences(of: "  \n", with: "<br>\n")
    }

    private func replace(_ s: String, _ pattern: String, _ transform: ([String]) -> String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let groups = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
            out += transform(groups)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    private func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: Helpers

    static func heading(_ line: String) -> (Int, String)? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return (hashes, line.dropFirst(hashes + 1).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#")).trimmingCharacters(in: .whitespaces))
    }

    static func isRule(_ t: String) -> Bool {
        let s = t.replacingOccurrences(of: " ", with: "")
        return s.count >= 3 && (Set(s) == ["-"] || Set(s) == ["*"] || Set(s) == ["_"])
    }

    static func isTableSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.contains("|") || t.hasPrefix(":") || t.hasPrefix("-") else { return false }
        return t.allSatisfy { "|:- ".contains($0) }
    }

    static func cells(_ row: String) -> [String] {
        var t = row.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        return t.components(separatedBy: "|")
    }

    struct ListMarker { var ordered: Bool; var length: Int }

    static func listMarker(_ line: String) -> ListMarker? {
        let ind = indent(line)
        let t = line.dropFirst(ind)
        if let c = t.first, "-*+".contains(c), t.dropFirst().first == " " { return ListMarker(ordered: false, length: ind + 2) }
        let digits = t.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count < 4 {
            let after = t.dropFirst(digits.count)
            if let c = after.first, c == "." || c == ")", after.dropFirst().first == " " {
                return ListMarker(ordered: true, length: ind + digits.count + 2)
            }
        }
        return nil
    }

    static func indent(_ line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    }

    public static func slug(_ text: String) -> String {
        let folded = plain(text).folding(options: .diacriticInsensitive, locale: nil).lowercased()
        let s = folded.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return String(s).split(separator: "-").joined(separator: "-")
    }

    /// Text without Markdown emphasis characters, for anchors and alt text.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: #"[*_`~]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
    }

    private mutating func uniqueAnchor(_ base: String) -> String {
        let b = base.isEmpty ? "section" : base
        let n = usedAnchors[b, default: 0]
        usedAnchors[b] = n + 1
        return n == 0 ? b : "\(b)-\(n)"
    }
}
