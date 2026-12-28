import Foundation
import Testing

@testable import KopiCore

@Suite("Review findings in text from other applications")
struct ReviewTextTests {
    // MARK: - HTML

    @Test("The text of a page is what the page showed", arguments: [
        ("<html>\n  <head>\n    <title>Page title</title>\n  </head>\n  <body>\n    <p>One sentence that\n       continues here.</p>\n    <p>Another</p>\n  </body>\n</html>", "One sentence that continues here.\nAnother"),
        ("<a href=\"x\" title=\"a > b\">link</a> text", "link text"),
        ("<p title='it is \"x > y\"' data-a=5>one</p>", "one"),
        ("if a < b and c > d", "if a < b and c > d"),
        ("Total<div>x</div>y", "Total\nx\ny"),
        ("<div>a<br></div><div><br></div><div>b</div>", "a\n\nb"),
        ("<p>Run\n this:</p><pre>\na  b\n   c\n\n\nd</pre>after", "Run this:\na  b\n   c\n\n\nd\nafter"),
        ("<p class=MsoNormal>First<o:p></o:p></p>\r\n<p class=MsoNormal>Second\r\nline<o:p>&nbsp;</o:p></p>", "First\nSecond line"),
        ("a <b> bold </b> word", "a bold word"),
        ("<p>one</p><!-- <p>no</p> --><!--> <p>two</p>", "one\ntwo"),
        ("<p>one</p><!-- never closed <p>two</p>", "one\ntwo"),
        ("<P>ONE</P><SCRIPT>if (a < b) {}</SCRIPT><STYLE>p{}</STYLE><P>TWO</P>", "ONE\nTWO"),
        ("<![if !supportLists]>1.<![endif]> <?xml version=\"1.0\"?>x", "1. x"),
        ("<ul>\n <li>One</li>\n <li>Two\n</ul>", "One\nTwo"), ("", "")
    ])
    func html(source: String, expected: String) {
        #expect(PlainTextExtraction.plainText(fromHTML: source) == expected)
    }

    @Test("Code copied from an editor keeps its lines and indentation")
    func editorHTML() {
        let html = "<meta charset='utf-8'><div style=\"color: #d4d4d4;white-space: pre;\"><div><span style=\"color: #569cd6;\">func</span><span> a() {</span></div><div><span>&#160;&#160;&#160;&#160;return&#160;1  // x</span></div><br><div><span>}</span></div></div> <p>  and\n text</p>"
        #expect(PlainTextExtraction.plainText(fromHTML: html) == "func a() {\n    return 1  // x\n\n}\nand text")
        let documents = "<p dir=\"ltr\"><span style=\"font-size:11pt;white-space:pre;white-space:pre-wrap;\">two  spaces</span><span style=\"white-space-collapse: collapse\"> one  space</span></p>"
        #expect(PlainTextExtraction.plainText(fromHTML: documents) == "two  spaces one space")
    }

    @Test("Named and numbered characters are read", arguments: [
        ("&Eacute;t&eacute; &copy; 2024 &euro;5 &rarr; &alpha;&Alpha; &frac12; &yuml;", "Été © 2024 €5 → αΑ ½ ÿ"),
        ("&#146;s &#x2019;s &#8364; &#128512;", "’s ’s € 😀"), ("&unknown; AT&T &amp;lt; a&b;", "&unknown; AT&T &lt; a&b;"),
        ("&lsqb;&rbrack;&lbrace;&semi;&NewLine;x&Tab;y", "[]{; x y"), ("a&nbsp;&nbsp;b&#0;c", "a  bc"), ("&#1114112;", "\u{FFFD}")
    ])
    func entities(source: String, expected: String) {
        #expect(PlainTextExtraction.plainText(fromHTML: source) == expected)
    }

    @Test("Markup that is never closed is read once, not again and again")
    func hostileMarkup() {
        let clock = ContinuousClock()
        for piece in ["<!-- a", "<a b=\"", "<a b='", "<script>", "<div style=\"white-space:pre\">", "<table><tr><td>", "&amp", "< ", "</", "<p a=\"x>"] {
            let html = String(repeating: piece, count: 60_000)
            #expect(clock.measure { _ = PlainTextExtraction.plainText(fromHTML: html) } < .seconds(2), "\(piece)")
        }
    }

    // MARK: - RTF

    @Test("Quotes, dashes and other alphabets come out of RTF as they went in", arguments: [
        "It’s “fine” – 5 € … naïve Übergröße • ½ ™", "Привет 日本 한국 😀", "{braces} and \\back\\", "a\tb\n\nc"
    ])
    func rtf(text: String) {
        #expect(PlainTextExtraction.plainText(fromRTF: rtfData(text)) == text)
    }

    @Test("RTF of other programs is read by its rules", arguments: [
        (#"{\rtf1\ansi\ansicpg1252\uc1 {\fonttbl{\f0 Times;}}It\rquote s \ldblquote fine\rdblquote  \endash  5 \'80 and \u8217\'92s\par}"#, "It’s “fine” – 5 € and ’s"),
        ("{\\rtf1 A line that was wrapped\r\n in the file\\par soft\\-hyphen hard\\_hyphen non\\~breaking}", "A line that was wrapped in the file\nsofthyphen hard-hyphen non breaking"),
        (#"{\rtf1\ansi\ansicpg1251 \'cf\'f0\'e8\'e2\'e5\'f2}"#, "Привет"),
        (#"{\rtf1\ansi{\fonttbl{\f0\fcharset128 MS Mincho;}{\f1\fcharset0 Arial;}}\f0 \'93\'fa{\f1 e\'e9}\f0\'96\'7b}"#, "日eé本"),
        (#"{\rtf1{\field{\*\fldinst{HYPERLINK "https://example.com/"}}{\fldrslt Example}} end{\*\unknown nothing}{\pict 0102}}"#, "Example end"),
        (#"{\rtf1\trowd\cellx1 a\cell b\cell\row\trowd\cellx1 c\cell d\cell\row after\par}"#, "a\tb\nc\td\nafter"),
        (#"{\rtf1 seen{\v hidden}\v no\v0  too \bin3 {{{ok}"#, "seen too ok"), ("no RTF at all", "no RTF at all")
    ])
    func rtfRules(source: String, expected: String) {
        #expect(PlainTextExtraction.plainText(fromRTF: Data(source.utf8)) == expected)
    }

    // MARK: - Code

    @Test("Sentences, notes and lists are not code", arguments: [
        "Lunch was $12 and coffee was $4 today.", "The range is $90,000 to $120,000 a year.", "It costs $50; shipping is free.", "Basic $5\nPro $15", "$AAPL and $TSLA are up", "$1 - $2",
        "| a | b |\n| --- | --- |\n| 1 | 2 |", "Hi all;\n  see the notes below.\n  Thanks!\n-- \nJohn", "Dear John,\n\n  thank you for the letter -- it was great; I will reply soon.\n\n  Best,\n  Anna",
        "Go to File => Export -> PDF, then rename a -> b", "File | Settings | Editor || General", "x >= 5 and y <= 7, so x != y", "def. Artikel; der Echo-Effekt = 5", "async standup: who can await the release? await no one",
        "Echo echo in the lambda, the lambda lab", "TODO list:\n  buy milk\n  call mom\n  pay $30", "for example:\n  apples\n  pears", "if needed:\n  call me\n  or write", "Shopping:\n  for Anna a book (new)\n  for Ben a car (red)",
        "with milk (cold)\nwith sugar (brown)", "use the blue one\nuse the red one\n  then the green one", "from Anna to Ben\nfrom Ben to Anna\n  with love", "Bring your item(s) to the desk(s); thanks", "As shown in earlier work[1] and later[2], this holds",
        "return the book\npass the salt\n  break a leg", "class starts at 9:00\nclass ends at 10:00", "let me know: yes or no", "Wi-Fi: Guest\nPassword: a$b&c=d", "Rezept:\n  200 g Mehl;\n  2 Eier;", "T-shirt: size M/L, price < $20 && free shipping",
        "Select a date from the list where you want it", "Please update the team, set a date and delete from the calendar", "Hello {{name}},\n\nyour order {{order}} has shipped.\n\nThanks", "- [ ] buy milk\n- [x] call mom", "Name: John Smith\nCity: Paris"
    ])
    func prose(text: String) {
        #expect(CodeDetector().detect(text) == nil)
    }

    @Test("Code is recognised with the name of its language", arguments: [
        (CodeLanguage.shell, "#!/bin/bash\r\nset -e\r\necho 1"), (.shell, "npm install\nnpm run build && npm test\ngit commit -m \"x\" || echo failed"), (.shell, "docker run -it --rm -v $(pwd):/app node:20\ncurl -s https://x.y | jq '.a' > $OUT"),
        (.python, "# Load the data\nimport pandas as pd\ndf = pd.read_csv('x.csv')\nprint(df.head())\n"), (.python, "def add(a, b):\r\n    # sum\r\n    return a + b\r\n"), (.python, "if x > 3:\n    return foo(x)\nelse:\n    pass"),
        (.swift, "let items = store.items.filter { $0.isPinned }\nprint(items.count)"), (.swift, "struct Card: View {\n    var name: String\n    var body: some View { Text(name) }\n}"),
        (.javascript, "const a = 1;\r\nconst b = a + 1;\r\nconsole.log(b);\r\n"), (.javascript, "import React from \"react\";\nexport default function App() {\n  return <div>Hi</div>;\n}"), (.typescript, "type Props = {\n  name: string;\n  onClick: () => void;\n};"),
        (.sql, "SELECT id, name\nFROM users\nWHERE age >= 18\nORDER BY name;"), (.sql, "select * from users where id = 5"), (.sql, "insert into users (name) values ('Ada')"),
        (.css, "body {\n  color: #333;\n  margin: 0 auto;\n}\n"), (.css, "@media (max-width: 600px) {\n  .a { display: none; }\n}"), (.html, "<div class=\"a\">\n  <p>Hello <!-- x --> there</p>\n</div>\n"),
        (.generic, "int main(void) {\n  printf(\"hi\");\n  return 0;\n}"), (.generic, "public class Foo {\n  private int x;\n  public int getX() { return x; }\n}"), (.generic, "package main\n\nimport \"fmt\"\n\nfunc main() {\n\tfmt.Println(\"hi\")\n}"),
        (.json, "{" + (0..<200).map { "\"key\($0)\": {\"text\": \"value number \($0)\", \"list\": [1, -2.5e3, null, true]}" }.joined(separator: ",\n") + "}")
    ])
    func languages(language: CodeLanguage, text: String) {
        #expect(CodeDetector().detect(text) == language)
    }

    @Test("Only what is a comment is coloured as one", arguments: [
        (CodeLanguage.javascript, "// one\r\nconst a = `x\r\n${b}`;\r\nfetch('https://a.b')", ["// one"]), (.shell, "echo $# foo#bar # note\r\nls", ["# note"]), (.generic, "a { color: #333; }\nhttp://x.y/z", []),
        (.python, "x = 1 # one\r\ny = 2#two", ["# one", "#two"]), (.css, "a { color: #333; /* dark */ }", ["/* dark */"]), (.sql, "SELECT 1 -- one\nFROM a", ["-- one"])
    ])
    func comments(language: CodeLanguage, text: String, expected: [String]) {
        let comments = CodeTokenizer.highlight(text, language: language).tokens.filter { $0.tokenClass == .comment }
        #expect(comments.map { (text as NSString).substring(with: NSRange(location: $0.range.lowerBound, length: $0.range.count)) } == expected)
    }

    @Test("A card shows code on its lines, as far to the left as they go", arguments: [
        ("func a() {\n        if b {\n            c()\n        }\n    }", "func a() {\n  if b {\n    c()\n  }\n}"),
        ("def a():\n    return 1", "def a():\n  return 1"), ("def a():\n  return 1", "def a():\n  return 1"),
        ("\n\n    let a = 1\n\n    let b = 2\n", "let a = 1\nlet b = 2"), ("let a = 1\n        let b = 2", "let a = 1\nlet b = 2"),
        ("items\n    .filter(a)\n    .map(b)", "items\n  .filter(a)\n  .map(b)"), ("if a {\r\n\tb()\r\n}", "if a {\n  b()\n}"), ("   x", "x"), ("", "")
    ])
    func excerpts(code: String, expected: String) {
        #expect(CodeExcerpt.compact(code) == expected)
    }

    @Test("A comment at the top does not colour the whole card, and a long text is not read for one")
    func codeCards() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let short = try await store.insert(textInsertion("// Adds two numbers\nconst add = (a, b) => {\n  return a + b;\n}\n")).itemID
        let beginning = try #require(await store.beginning(of: short, limit: 2_000))
        let excerpt = try #require(await CodeHighlightService().excerpt(of: beginning))
        #expect(excerpt.text == "// Adds two numbers\nconst add = (a, b) => {\n  return a + b;\n}" && excerpt.highlight.language == .javascript)
        #expect(excerpt.highlight.tokens.filter { $0.tokenClass == .comment }.map(\.range.count) == [19])
        // The label of a card is no part of its text.
        _ = try await store.edit(.label("Sum"), for: short)
        #expect(try await store.beginning(of: short, limit: 2_000)?.contains("Sum") == false)
        let long = try await store.insert(textInsertion(String(repeating: "word \n", count: 200_000))).itemID
        #expect(try await store.beginning(of: long, limit: 12) == "word \nword \n")
        #expect(try await store.beginning(of: ClipboardItemID(), limit: 5) == nil)
    }
}
