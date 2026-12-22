import Foundation
import Testing
@testable import Workdeck

/// What the parts of a code block are (feed markdown spec, "Code colors").
@Suite struct FeedCodeHighlighterTests {
    /// The marked parts of `code` as "role:text", in order.
    private func parts(_ code: String, _ language: String?) -> [String] {
        let marked = FeedCodeHighlighter.marked(code, language: language)
        #expect(String(marked.characters) == code, "the code changed")
        return marked.runs.compactMap { run in
            run[FeedCodeHighlighter.RoleAttribute.self].map { "\($0):\(String(marked[run.range].characters))" }
        }
    }

    @Test func swift() {
        #expect(parts("""
            @MainActor func greet(_ name: String) -> Int { // says "hi"
                return names.count + 0x1F
            }
            """, "swift") == [
            "keyword:@MainActor", "keyword:func", "call:greet", "type:String", "type:Int", "comment:// says \"hi\"", "keyword:return", "number:0x1F",
        ])
        // A string holds what it says, its code with strings of its own included.
        #expect(parts(#"let a = "x \(d["k"] ?? "") // y" + "\"""#, "swift") == ["keyword:let", #"string:"x \(d["k"] ?? "") // y""#, #"string:"\"""#])
        #expect(parts("\"\"\"\nlet \"a\"\n\"\"\"; let", "swift") == ["string:\"\"\"\nlet \"a\"\n\"\"\"", "keyword:let"])
        // Members are not keywords; a range is two numbers; comments nest.
        #expect(parts("x.default; 1...6; 1.5", "Swift") == ["number:1", "number:6", "number:1.5"])
        #expect(parts("/* a /* b */ c */ if", "swift") == ["comment:/* a /* b */ c */", "keyword:if"])
        #expect(parts("#if DEBUG", "swift") == ["keyword:#if"])
    }

    @Test func scripts() {
        #expect(parts("const a = `x ${b}\ny`; // z\nfoo('q', null)", "ts")
            == ["keyword:const", "string:`x ${b}\ny`", "comment:// z", "call:foo", "string:'q'", "keyword:null"])
        #expect(parts("@cache\ndef f(x):\n    \"\"\"Doc\n    more\"\"\"\n    return None  # end", "python")
            == ["keyword:@cache", "keyword:def", "call:f", "string:\"\"\"Doc\n    more\"\"\"", "keyword:return", "keyword:None", "comment:# end"])
        #expect(parts("fn main<'a>() { println!(\"{}\", 'c'); let v: Vec<u8>; a != b }", "rust")
            == ["keyword:fn", "call:println", "string:\"{}\"", "string:'c'", "keyword:let", "type:Vec", "keyword:u8"])
        #expect(parts("SELECT id FROM users -- all\nwhere name = 'it' limit 10", "sql")
            == ["keyword:SELECT", "keyword:FROM", "comment:-- all", "keyword:where", "string:'it'", "keyword:limit", "number:10"])
    }

    @Test func shell() {
        #expect(parts("""
            # Build it
            cd "$DIR" && FOO=1 make install --jobs 4 | tee log.txt
            if [ -f x ]; then sudo rm -rf $TMP; fi
            $ git commit -m 'one # two' \\
              --amend 2>&1
            """, "bash") == [
            "comment:# Build it", "call:cd", "string:\"$DIR\"", "type:FOO", "call:make", "call:tee", "keyword:if", "call:[", "keyword:then",
            "call:sudo", "call:rm", "type:$TMP", "keyword:fi", "call:git", "string:'one # two'",
        ])
        #expect(parts("for f in *.txt; do echo ${f%.txt} $(cat a); done", "sh")
            == ["keyword:for", "keyword:in", "keyword:do", "call:echo", "type:${f%.txt}", "call:cat", "keyword:done"])
    }

    @Test func data() {
        #expect(parts(#"{"a": 1.5e3, "b": ["x", true, null]}"#, "json")
            == [#"type:"a""#, "number:1.5e3", #"type:"b""#, #"string:"x""#, "keyword:true", "keyword:null"])
        #expect(parts("name: CI # all\non:\n  - push: yes\n  - url: http://x.y/z\n  - 'q'\n  version: v1.2\n  port: 80", "yaml") == [
            "type:name", "comment:# all", "type:on", "type:push", "keyword:yes", "type:url", "string:'q'", "type:version", "type:port", "number:80",
        ])
        #expect(parts("[tool.x]\na = \"b\" # c\nn = [1, 2]", "toml")
            == ["keyword:[tool.x]", "type:a", "string:\"b\"", "comment:# c", "type:n", "number:1", "number:2"])
        #expect(parts("KEY=value", "env") == ["type:KEY"])
    }

    @Test func markupStylesAndDiffs() {
        #expect(parts("<!-- a --><div class=\"b\" @click='c'>if 1 < 2</div>", "html")
            == ["comment:<!-- a -->", "keyword:div", "type:class", "string:\"b\"", "type:@click", "string:'c'", "keyword:div"])
        #expect(parts("a:hover { color: #fff; margin: 0 12px } /* x */ @media print { b { top: var(--y) } }", "css") == [
            "type:color", "number:#fff", "type:margin", "number:0", "number:12px", "comment:/* x */", "keyword:@media", "type:top", "call:var",
        ])
        #expect(parts("--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new\n same", "diff")
            == ["comment:--- a/x", "comment:+++ b/x", "type:@@ -1 +1 @@", "removed:-old", "added:+new"])
    }

    @Test func unknownLanguagesStayAsTheyAre() {
        for language in [nil, "", "text", "output", "mermaid", "brainfuck"] {
            #expect(FeedCodeHighlighter.marked("if let 1 \"a\"", language: language) == AttributedString("if let 1 \"a\""), "\(language ?? "none")")
        }
        // The fence may say more than the language.
        for language in ["Swift", "swift title=\"a.swift\"", "{.swift}", "swift:a.swift"] {
            #expect(parts("let", language) == ["keyword:let"], "\(language)")
        }
        // Too long to color.
        #expect(parts(String(repeating: "let ", count: 5_001), "swift").isEmpty)
    }

    @Test func whateverComesTheCodeStays() {
        // Unclosed and odd input, in every way of reading: `parts` checks that nothing is lost, and nothing traps.
        let odd = [
            "", "\"", "'", "`", "\\", "\"\\", "\"\\(", "\"\\(a(\"", "/*", "/* /*", "<!--", "<", "</", "<a b='", "$", "${", "$(", "@", "#", "#!", "'\\", "'\\n",
            "\"\"\"", "é\"é\\é\"é", "'é'", "👍🏽 // 👍🏽", "\"\u{301}a\"", "a\r\nb // c\r\n\"d\r\n", "-", "- ", "[", "a:", "a=", ":", "=", "--", "+", "\n\n", "&", "1.", "0x", "}{", ")(",
        ]
        for language in ["swift", "ts", "rust", "php", "sql", "python", "sh", "yaml", "toml", "json", "html", "css", "diff"] {
            for code in odd {
                _ = parts(code, language)
                _ = parts(code + "\n" + code, language)
            }
        }
    }

    @Test func longCodeIsReadOnce() {
        // Every start of a comment, a string or an interpolation that never closes, at the longest that is colored.
        for piece in ["/*", "\"\\(", "'", "<a ", "a: ", "${", "\"\"\"", "/* */"] {
            let code = String(repeating: piece, count: FeedCodeHighlighter.characterLimit / piece.utf8.count)
            for language in ["swift", "sh", "yaml", "html", "css"] {
                let started = ContinuousClock.now
                _ = FeedCodeHighlighter.marked(code, language: language)
                #expect(ContinuousClock.now - started < .seconds(1), "\(piece) in \(language)")
            }
        }
    }
}
