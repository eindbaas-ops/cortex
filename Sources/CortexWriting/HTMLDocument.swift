import Foundation

/// Publication-ready standalone HTML for a rendered manuscript.
public enum HTMLDocument {
    public static func standalone(_ m: RenderedManuscript, lang: String = "en") -> String {
        """
        <!DOCTYPE html>
        <html lang="\(lang)">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(m.title))</title>
        <style>\(stylesheet)</style>
        </head>
        <body>
        \(article(m))
        </body>
        </html>
        """
    }

    /// The `<article>` element: title block, abstract, body and references.
    public static func article(_ m: RenderedManuscript) -> String {
        var html = "<article>\n<header>\n<h1 class=\"title\">\(escape(m.title))</h1>\n"
        if !m.subtitle.isEmpty { html += "<p class=\"subtitle\">\(escape(m.subtitle))</p>\n" }
        if !m.byline.isEmpty { html += "<p class=\"byline\">\(escape(m.byline))</p>\n" }
        html += "</header>\n"
        if !m.abstract.isEmpty {
            html += "<section class=\"abstract\"><h2>Abstract</h2>\n<p>\(escape(m.abstract).replacingOccurrences(of: "\n\n", with: "</p><p>"))</p></section>\n"
        }
        html += "<div class=\"body\">\n\(m.bodyHTML)\n</div>\n"
        if !m.bibliography.isEmpty {
            html += "<section class=\"references\"><h2>References</h2>\n<ol>\n"
            for e in m.bibliography {
                html += "<li id=\"ref-\(MarkdownHTML.slug(e.citekey))\">\(e.formattedHTML)</li>\n"
            }
            html += "</ol></section>\n"
        }
        return html + "</article>"
    }

    public static let stylesheet = """
    :root { color-scheme: light dark; --ink:#1d1b18; --muted:#6b655c; --rule:#e4ded3; --paper:#fdfcf9; --accent:#7a3b1f; }
    @media (prefers-color-scheme: dark) { :root { --ink:#e9e4da; --muted:#a39b8e; --rule:#3a362f; --paper:#1b1a18; --accent:#d9a27a; } }
    html { background: var(--paper); }
    body { margin: 0; color: var(--ink); background: var(--paper);
      font-family: "Iowan Old Style", "Palatino Linotype", Palatino, "New York", Georgia, serif;
      font-size: 19px; line-height: 1.62; -webkit-font-smoothing: antialiased; text-rendering: optimizeLegibility; }
    article { max-width: 36em; margin: 0 auto; padding: 4.5em 1.5em 6em; hyphens: auto; font-variant-numeric: oldstyle-nums; }
    header { margin-bottom: 2.4em; }
    h1.title { font-size: 2.1em; line-height: 1.15; font-weight: 600; letter-spacing: -0.01em; margin: 0 0 .3em; }
    .subtitle { font-size: 1.2em; color: var(--muted); margin: 0 0 .8em; font-style: italic; }
    .byline { font-family: -apple-system, "Helvetica Neue", sans-serif; font-size: .78em; letter-spacing: .06em; text-transform: uppercase; color: var(--muted); }
    .abstract { border-top: 1px solid var(--rule); border-bottom: 1px solid var(--rule); padding: .8em 0 1em; margin: 0 0 2.4em; font-size: .92em; }
    .abstract h2 { font-family: -apple-system, "Helvetica Neue", sans-serif; font-size: .7em; letter-spacing: .12em; text-transform: uppercase; color: var(--muted); margin: .4em 0; }
    h2 { font-size: 1.35em; margin: 2.2em 0 .6em; font-weight: 600; }
    h3 { font-size: 1.1em; margin: 1.8em 0 .4em; font-weight: 600; font-style: italic; }
    h4, h5, h6 { font-size: 1em; margin: 1.4em 0 .3em; }
    p { margin: 0 0 1em; }
    a { color: var(--accent); text-decoration-thickness: .06em; text-underline-offset: .15em; }
    blockquote { margin: 1.4em 0; padding: 0 0 0 1.2em; border-left: 2px solid var(--rule); color: var(--muted); }
    code { font-family: "SF Mono", Menlo, monospace; font-size: .82em; }
    pre { background: color-mix(in srgb, var(--rule) 35%, transparent); padding: 1em; overflow-x: auto; border-radius: 4px; }
    hr { border: 0; text-align: center; margin: 2.4em 0; } hr::after { content: "⁂"; color: var(--muted); }
    figure { margin: 2em 0; } figure img { max-width: 100%; display: block; margin: 0 auto; }
    figcaption { font-size: .85em; color: var(--muted); margin-top: .6em; } .figure-label { font-weight: 600; font-style: normal; }
    table { border-collapse: collapse; width: 100%; margin: 1.6em 0; font-size: .88em; font-variant-numeric: lining-nums tabular-nums; }
    th, td { border-bottom: 1px solid var(--rule); padding: .45em .6em; text-align: left; vertical-align: top; }
    thead th { border-bottom: 1.5px solid var(--ink); font-weight: 600; }
    .citation a { color: inherit; text-decoration: none; } .citation a:hover { color: var(--accent); }
    .citation-missing { color: #b3261e; font-family: "SF Mono", Menlo, monospace; font-size: .8em; }
    .references { margin-top: 3.5em; border-top: 1px solid var(--rule); padding-top: .6em; font-size: .88em; }
    .references ol { list-style: none; padding: 0; } .references li { padding-left: 2em; text-indent: -2em; margin-bottom: .6em; }
    """
}
