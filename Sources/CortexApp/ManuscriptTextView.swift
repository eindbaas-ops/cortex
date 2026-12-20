/// A channel from menus and toolbars to the manuscript text view.
@MainActor
public final class StudioCommands {
    public var insert: ((String) -> Void)?
    public var scrollTo: ((Int) -> Void)?
    public var selectedText: (() -> String)?
    public init() {}
}

import AppKit
import SwiftUI

/// The long-form editor: an NSTextView with a serif face, a comfortable measure that stays
/// centred as the window widens, and light Markdown styling (headings, emphasis markers,
/// citations, private comments) that never changes the text itself.
public struct ManuscriptTextView: NSViewRepresentable {
    @Binding var text: String
    var commands: StudioCommands
    var fontSize: CGFloat = 18
    var measure: CGFloat = 660
    var onSelectionChange: ((Int) -> Void)?

    public init(text: Binding<String>, commands: StudioCommands, fontSize: CGFloat = 18, measure: CGFloat = 660,
                onSelectionChange: ((Int) -> Void)? = nil) {
        _text = text
        self.commands = commands
        self.fontSize = fontSize
        self.measure = measure
        self.onSelectionChange = onSelectionChange
    }

    public func makeCoordinator() -> Coordinator { Coordinator(self) }

    public func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let textView = MeasureTextView()
        textView.measure = measure
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = true
        textView.isAutomaticDashSubstitutionEnabled = true
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.font = Theme.serifNSFont(size: fontSize)
        textView.typingAttributes = context.coordinator.baseAttributes
        textView.defaultParagraphStyle = context.coordinator.paragraph
        textView.string = text
        textView.delegate = context.coordinator
        textView.textStorage?.delegate = context.coordinator
        scroll.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.highlightAll()

        commands.insert = { [weak textView] s in
            guard let tv = textView else { return }
            tv.window?.makeFirstResponder(tv)
            tv.insertText(s, replacementRange: tv.selectedRange())
        }
        commands.scrollTo = { [weak textView] offset in
            guard let tv = textView else { return }
            let r = NSRange(location: min(offset, (tv.string as NSString).length), length: 0)
            tv.setSelectedRange(r)
            tv.scrollRangeToVisible(r)
            tv.window?.makeFirstResponder(tv)
        }
        commands.selectedText = { [weak textView] in
            guard let tv = textView else { return "" }
            return (tv.string as NSString).substring(with: tv.selectedRange())
        }
        return scroll
    }

    public func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.textView, tv.string != text else { return }
        // External change (restore, agent revision accepted, conflict resolution).
        let selection = tv.selectedRange()
        tv.string = text
        context.coordinator.highlightAll()
        tv.setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: 0))
    }

    public final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        var parent: ManuscriptTextView
        weak var textView: NSTextView?

        init(_ parent: ManuscriptTextView) { self.parent = parent }

        lazy var paragraph: NSParagraphStyle = {
            let p = NSMutableParagraphStyle()
            p.lineHeightMultiple = 1.42
            p.paragraphSpacing = parent.fontSize * 0.55
            return p
        }()

        var baseAttributes: [NSAttributedString.Key: Any] {
            [.font: Theme.serifNSFont(size: parent.fontSize), .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph]
        }

        public func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            parent.text = tv.string
        }

        public func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = textView else { return }
            parent.onSelectionChange?(tv.selectedRange().location)
        }

        public func textStorage(_ storage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                         range editedRange: NSRange, changeInLength delta: Int) {
            guard editedMask.contains(.editedCharacters) else { return }
            let ns = storage.string as NSString
            let paragraphRange = ns.paragraphRange(for: editedRange)
            // Private comments may span paragraphs; restyle everything when one is involved.
            let whole = ns.substring(with: paragraphRange).contains("%%") || ns.length < 20_000
            DispatchQueue.main.async { [weak self] in
                if whole { self?.highlightAll() } else { self?.highlight(paragraphRange) }
            }
        }

        func highlightAll() {
            guard let storage = textView?.textStorage else { return }
            highlight(NSRange(location: 0, length: storage.length))
        }

        static let rules: [(NSRegularExpression, String)] = [
            (try! NSRegularExpression(pattern: #"^#{1,6} .*$"#, options: .anchorsMatchLines), "heading"),
            (try! NSRegularExpression(pattern: #"\*\*[^*\n]+\*\*"#), "strong"),
            (try! NSRegularExpression(pattern: #"(?<![*\w])\*[^*\n]+\*(?!\*)|(?<![_\w])_[^_\n]+_(?![_\w])"#), "em"),
            (try! NSRegularExpression(pattern: #"\[\s*-?@[^\[\]\n]+\]"#), "citation"),
            (try! NSRegularExpression(pattern: #"\[\[[^\]]+\]\]"#), "wikilink"),
            (try! NSRegularExpression(pattern: #"!\[[^\]]*\]\([^)]*\)"#), "figure"),
            (try! NSRegularExpression(pattern: #"^>.*$"#, options: .anchorsMatchLines), "quote"),
            (try! NSRegularExpression(pattern: #"^\s*\|.*\|\s*$"#, options: .anchorsMatchLines), "table"),
            (try! NSRegularExpression(pattern: #"%%[\s\S]*?%%"#), "private"),
        ]

        func highlight(_ range: NSRange) {
            guard let storage = textView?.textStorage, range.location + range.length <= storage.length else { return }
            let size = parent.fontSize
            let serif = Theme.serifNSFont(size: size)
            storage.beginEditing()
            storage.setAttributes(baseAttributes, range: range)
            let text = storage.string
            for (re, style) in Self.rules {
                for m in re.matches(in: text, range: range) {
                    let r = m.range
                    switch style {
                    case "heading":
                        let level = (text as NSString).substring(with: r).prefix { $0 == "#" }.count
                        let headingSize = size * (level == 1 ? 1.5 : level == 2 ? 1.3 : 1.12)
                        let base = Theme.serifNSFont(size: headingSize)
                        storage.addAttribute(.font, value: NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask), range: r)
                        let hashes = NSRange(location: r.location, length: min(level + 1, r.length))
                        storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: hashes)
                    case "strong":
                        storage.addAttribute(.font, value: NSFontManager.shared.convert(serif, toHaveTrait: .boldFontMask), range: r)
                    case "em":
                        storage.addAttribute(.font, value: NSFontManager.shared.convert(serif, toHaveTrait: .italicFontMask), range: r)
                    case "citation":
                        storage.addAttribute(.foregroundColor, value: NSColor(Theme.accent), range: r)
                    case "wikilink", "figure":
                        storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: r)
                    case "quote":
                        storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: r)
                        storage.addAttribute(.font, value: NSFontManager.shared.convert(serif, toHaveTrait: .italicFontMask), range: r)
                    case "table":
                        storage.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: size * 0.8, weight: .regular), range: r)
                    case "private":
                        storage.addAttribute(.foregroundColor, value: NSColor.systemPurple.withAlphaComponent(0.75), range: r)
                        storage.addAttribute(.backgroundColor, value: NSColor.systemPurple.withAlphaComponent(0.07), range: r)
                    default: break
                    }
                }
            }
            storage.endEditing()
        }
    }
}

/// Keeps the text column at a readable width and centred, however wide the window.
final class MeasureTextView: NSTextView {
    var measure: CGFloat = 660

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let horizontal = max(28, (newSize.width - measure) / 2)
        if textContainerInset.width != horizontal {
            textContainerInset = NSSize(width: horizontal, height: 36)
        }
    }
}
