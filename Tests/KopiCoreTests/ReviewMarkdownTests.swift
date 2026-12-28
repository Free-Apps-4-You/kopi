import Foundation
import Testing

@testable import KopiCore

@Suite("Review findings in Markdown")
struct ReviewMarkdownTests {
    private func body(_ markdown: String) -> String {
        let html = MarkdownDocument.html(from: markdown)
        return String(html[html.range(of: "<body>")!.upperBound...].dropLast("</body></html>".count))
    }

    @Test("Headings, code and rules are told apart", arguments: [
        ("Title\n=====\nSub\n---\ntext\n\n---\nmore", "<h1>Title</h1><h2>Sub</h2><p>text</p><hr><p>more</p>"), ("a | b\n---", "<h2>a | b</h2>"),
        ("````\n```\ninner\n```\n````", "<pre><code>```\ninner\n```</code></pre>"), ("```not a block```", "<p><code>not a block</code></p>"), ("```\nopen", "<pre><code>open</code></pre>"),
        ("text\n\n    let a = 1\n\n    let b\n\nmore", "<p>text</p><pre><code>let a = 1\n\nlet b</code></pre><p>more</p>"), ("    # Indented\n    text", "<h1>Indented</h1><p>text</p>"),
        ("---\ntitle: x\ntags:\n  - a\n---\n# Hi", "<pre><code>title: x\ntags:\n  - a</code></pre><h1>Hi</h1>"), ("---\nno: end", "<hr><p>no: end</p>")
    ])
    func blocks(source: String, expected: String) { #expect(body(source) == expected) }

    @Test("What is indented below an item belongs to it", arguments: [
        ("- a\n  - b\n    - c\n- d", "<ul><li>a<ul><li>b<ul><li>c</li></ul></li></ul></li><li>d</li></ul>"), ("1. a\n  - b\n    - c\n2. d", "<ol><li>a<ul><li>b<ul><li>c</li></ul></li></ul></li><li>d</li></ol>"),
        ("1. Step:\n   ```sh\n   npm i\n     x\n   ```\n2. Next\n\n   More.\n\n3. Last\nwrapped", "<ol><li>Step:<pre><code>npm i\n  x</code></pre></li><li>Next<p>More.</p></li><li>Last wrapped</li></ol>"),
        ("- a\n\n      code\n- b", "<ul><li>a<pre><code>code</code></pre></li><li>b</li></ul>"), ("+ a\n\t- b", "<ul><li>a<ul><li>b</li></ul></li></ul>"), (" - a\n- b", "<ul><li>a</li><li>b</li></ul>"),
        ("In the year\n2024. It was\n1. one", "<p>In the year 2024. It was</p><ol><li>one</li></ol>"), ("> - b\n>   c\n\nd", "<blockquote><ul><li>b c</li></ul></blockquote><p>d</p>")
    ])
    func lists(source: String, expected: String) { #expect(body(source) == expected) }

    @Test("A table may follow a line of text, and says how its columns are aligned")
    func tables() {
        #expect(body("Text\n| a | b |\n|:--|--:|\n| 1 |\nafter") == "<p>Text</p><table><tr><th>a</th><th align=\"right\">b</th></tr><tr><td>1</td><td align=\"right\"></td></tr></table><p>after</p>")
    }

    @Test("Marks go on over the end of a line", arguments: [
        ("**bold\nstill** and *it\nalic*", "<p><strong>bold still</strong> and <em>it alic</em></p>"), ("a\\\nb  \nc  ", "<p>a<br>b<br>c</p>"), ("a\\\\\nb", "<p>a\\ b</p>"),
        ("use ``a ` b`` and ` `` ` and `open", "<p>use <code>a ` b</code> and <code>``</code> and `open</p>"), ("`a\nb`", "<p><code>a b</code></p>")
    ])
    func paragraphs(source: String, expected: String) { #expect(body(source) == expected) }

    @Test("Links by name, bare addresses and badges", arguments: [
        ("[docs][d], [D] and [text][]\n\n[d]: https://a.b/c \"T\"\n[text]: <https://t.x>", "<p><a href=\"https://a.b/c\">docs</a>, <a href=\"https://a.b/c\">D</a> and <a href=\"https://t.x\">text</a></p>"),
        ("[a][none] [b]\n\n[^1]: note", "<p>[a][none] [b]</p><p>[^1]: note</p>"), ("[x][j]\n\n[j]: javascript:alert(1)", "<p>x</p>"),
        ("[![Build](https://img/x.svg)](https://ci)", "<p><a href=\"https://ci\">Build</a></p>"), ("[see https://a.b](https://c.d)", "<p><a href=\"https://c.d\">see https://a.b</a></p>"),
        ("Go to https://a.b/c_d_e, (www.x.org/a(b)).", "<p>Go to <a href=\"https://a.b/c_d_e\">https://a.b/c_d_e</a>, (<a href=\"https://www.x.org/a(b)\">www.x.org/a(b)</a>).</p>"),
        ("<ada@x.org> and http:// www. awww.x.y", "<p><a href=\"mailto:ada@x.org\">ada@x.org</a> and http:// www. awww.x.y</p>"), ("**https://a.b**", "<p><strong><a href=\"https://a.b\">https://a.b</a></strong></p>"),
        ("```\n[d]: https://a.b\n```", "<pre><code>[d]: https://a.b</code></pre>"), ("[a\\]b](https://c.d)", "<p><a href=\"https://c.d\">a]b</a></p>")
    ])
    func links(source: String, expected: String) { #expect(body(source) == expected) }

    @Test("Named characters, line breaks and notes to the writer", arguments: [
        ("&copy; 2024 &unknown; AT&T &lt;b&gt;", "<p>© 2024 &amp;unknown; AT&amp;T &lt;b&gt;</p>"), ("a<br>b<BR/>c", "<p>a<br>b<br>c</p>"), ("a <!-- no --> b", "<p>a  b</p>"),
        ("<!--\nhidden\n-->\ntext", "<p>text</p>"), ("<!-- open\ntext", "<p>&lt;!-- open text</p>"), ("<b onclick=\"x\">t</b>", "<p>&lt;b onclick=&quot;x&quot;&gt;t&lt;/b&gt;</p>")
    ])
    func characters(source: String, expected: String) { #expect(body(source) == expected) }

    @Test("Long texts of nothing but marks take no longer than others")
    func hostile() {
        let clock = ContinuousClock()
        for mark in ["``` ", "`a``b", "  - a\n", "https://a.b ", "[a][b] ", "<!-- ", "a|b\n-|-\n", "1. a\n   ", "- a\n\n", "    x\n\n", "[x]: y\n", "&a", "<!-- x > "] {
            let time = clock.measure { _ = MarkdownDocument.html(from: String(repeating: mark, count: 4_000)) }
            #expect(time < .seconds(4), "\(mark.debugDescription) took \(time)")
        }
        _ = MarkdownDocument.html(from: (0..<200).map { String(repeating: "  ", count: $0) + "- x" }.joined(separator: "\n"))
    }
}

@Suite("Last findings in the text tools")
struct LastTextFindingsTests {
    @Test("Taking the tracking out of a link leaves everything around it", arguments: [
        ("详情见https://example.com/a?utm_source=wx，欢迎访问我们的网站", "详情见https://example.com/a，欢迎访问我们的网站"),
        ("https://example.com/a?id=1&utm_medium=x。よろしくお願いします", "https://example.com/a?id=1。よろしくお願いします"),
        ("https://example.com/a?utm_source=xをご覧ください", "https://example.com/aをご覧ください"), ("https://example.com/?q=中文&utm_source=x&b=1", "https://example.com/?q=中文&b=1"),
        ("Read “https://example.com/a?utm_source=x” today", "Read “https://example.com/a” today"), ("**https://example.com/a?utm_source=x** is new", "**https://example.com/a** is new"),
        ("Run `https://example.com/a?utm_source=x` now", "Run `https://example.com/a` now"), ("See https://example.com/a?utm_source=x—then reply", "See https://example.com/a—then reply"),
        ("<https://example.com/a?utm_source=x|the report>", "<https://example.com/a|the report>"), ("https://example.com/a?utm_source=ü#part", "https://example.com/a#part")
    ])
    func tracking(source: String, expected: String) throws {
        #expect(try TextTransform.withoutTracking.apply(to: source) == expected)
    }

    @Test("The number of a payment card is one, whatever keeps its groups apart", arguments: ["\u{A0}", "\u{202F}", "\u{2009}", "\u{2011}", "\u{3000}", " ", "-", "\u{200B}"])
    func cardNumbers(separator: String) {
        let rules = CaptureRules(skipsCardNumbers: true)
        #expect(rules.excludes("Card: " + ["4111", "1111", "1111", "1111"].joined(separator: separator) + ", 12/28"))
        #expect(!rules.excludes("Order " + ["4111", "1111", "1111", "1112"].joined(separator: separator)))
    }

    @Test("A card number in full-width digits is one as well")
    func fullWidthNumber() { #expect(CaptureRules(skipsCardNumbers: true).excludes("４１１１ １１１１ １１１１ １１１１")) }

    @Test("Text behind a comment stays, and comments without an end take no time")
    func comments() {
        #expect(MarkdownDocument.html(from: "<!-- a\nnote\n--> Ship it on Friday.\nBye").contains("<body><p>Ship it on Friday. Bye</p></body>"))
        #expect(MarkdownDocument.html(from: "<!-- a\n-->\n<!-- b --> c").contains("<body><p> c</p></body>"))
        let clock = ContinuousClock()
        for piece in ["<!-- a\n\n", "[a]("] { #expect(clock.measure { _ = MarkdownDocument.html(from: String(repeating: piece, count: 12_000)) } < .seconds(4), "\(piece.debugDescription)") }
    }

    @Test("A Greek word is found however its last letter is written")
    func sigma() async throws {
        let workspace = try TempWorkspace()
        let id = try await workspace.store.insert(textInsertion("ΓΗΣ ΚΑΙ ΥΔΩΡ")).itemID
        for query in ["ης", "ΗΣ", "γης", "γησ"] { #expect(try await workspace.store.page(HistoryQuery(text: query)).itemIDs == [id], "\(query)") }
        #expect(SearchSyntax.matches("ΟΔΟΣ", terms: ["οδός"]))
    }

    @Test("A word in quotation marks gets its capital", arguments: [("say 'hello' now", "Say 'Hello' Now"), ("it’s ‘fine’, don't", "It’s ‘Fine’, Don't"), ("rock 'n' roll", "Rock 'N' Roll")])
    func quotedWords(source: String, expected: String) throws { #expect(try TextTransform.capitalized.apply(to: source) == expected) }
}
