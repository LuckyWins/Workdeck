import Foundation

/// What a stretch of code is, for its color.
nonisolated enum FeedCodeRole: Hashable, Sendable {
    case keyword, string, number, comment
    /// A type; also what names a value where there are no types: a key, an attribute, a variable of the shell.
    case type
    /// A function where it is called or declared, a command of the shell.
    case call
    /// A diff's lines.
    case added, removed
}

/// Marks what each part of a code block is, by the language its fence names (feed markdown spec, "Code colors"). A lexer,
/// not a parser: it knows comments, strings, numbers, keywords and names by their shape, one pass over the code. No
/// language, or one it does not know, leaves the code unmarked, as output and logs are.
nonisolated enum FeedCodeHighlighter {
    /// The role of a run of code; the view gives it its color.
    nonisolated enum RoleAttribute: AttributedStringKey {
        typealias Value = FeedCodeRole
        static let name = "Workdeck.FeedCode.Role"
    }

    /// A longer block stays unmarked: each mark is a run its text lays out.
    static let characterLimit = 20_000

    static func marked(_ code: String, language: String?) -> AttributedString {
        guard code.utf8.count <= characterLimit, let language = language.flatMap(CodeLanguage.named) else {
            return AttributedString(code)
        }
        var lexer = CodeLexer(code)
        lexer.run(language)
        var result = AttributedString()
        var end = 0
        func append(_ range: Range<Int>, _ role: FeedCodeRole?) {
            guard !range.isEmpty else { return }
            var piece = AttributedString(String(decoding: lexer.bytes[range], as: UTF8.self))
            piece[RoleAttribute.self] = role
            result.append(piece)
        }
        for mark in lexer.marks {
            append(end..<mark.range.lowerBound, nil)
            append(mark.range, mark.role)
            end = mark.range.upperBound
        }
        append(end..<lexer.bytes.count, nil)
        return result
    }
}

/// How a language is read.
private nonisolated enum CodeLanguage {
    case words(Words)
    case shell
    /// `key: value` or `key = value` lines.
    case keys(separator: UInt8)
    case markup
    case styles
    case diff

    /// A language of words: keywords, names, strings and comments.
    nonisolated struct Words {
        nonisolated struct Quote {
            var mark: String
            var isMultiline = false
        }

        var keywords: Set<String>
        var lineComments = ["//"]
        var hasBlockComments = true
        var nestsBlockComments = false
        /// The longest first.
        var quotes = [Quote(mark: "\""), Quote(mark: "'")]
        /// `\(…)` in a string holds code, with strings of its own.
        var interpolates = false
        /// A word after one of these is the language's own: `@objc`, `#if`.
        var sigils = "@"
        /// `$name` is a variable.
        var hasVariables = false
        /// Words that start with a capital are types.
        var hasTypes = true
        var ignoresCase = false
        /// `'` starts a character or a lifetime, never a string.
        var hasCharacters = false
        /// `"key":` is a key, not a string.
        var hasQuotedKeys = false
    }

    static func named(_ name: String) -> CodeLanguage? {
        // "swift title=…" and "{.python}": the first word, without what is around it.
        let word = name.lowercased().split { !($0.isLetter || $0.isNumber || "+#-_".contains($0)) }.first.map(String.init) ?? ""
        return all[word]
    }

    private static let all: [String: CodeLanguage] = {
        var all: [String: CodeLanguage] = [:]
        func add(_ names: String, _ language: CodeLanguage) {
            for name in names.split(separator: " ") { all[String(name)] = language }
        }
        func words(_ text: String) -> Set<String> { Set(text.split(separator: " ").map(String.init)) }
        let triple = Words.Quote(mark: "\"\"\"", isMultiline: true)
        let double = Words.Quote(mark: "\""), single = Words.Quote(mark: "'"), back = Words.Quote(mark: "`", isMultiline: true)

        add("swift", .words(Words(keywords: words("""
            actor any as associatedtype async await borrowing break case catch class consuming continue convenience default defer deinit do dynamic \
            else enum extension fallthrough false fileprivate final for func get guard if import in indirect infix init inout internal is isolated \
            lazy let macro mutating nil nonisolated nonmutating open operator optional override package postfix precedencegroup prefix private \
            protocol public repeat required rethrows return self Self sending set some static struct subscript super switch throw throws true try \
            typealias unowned var weak where while willSet didSet
            """), nestsBlockComments: true, quotes: [triple, double], interpolates: true, sigils: "@#")))
        let script = words("""
            abstract any as async await bigint boolean break case catch class const constructor continue debugger declare default delete do else enum \
            export extends false finally for from function get if implements import in infer instanceof interface is keyof let namespace never new null \
            number object of override private protected public readonly return satisfies set static string super switch symbol this throw true try type \
            typeof undefined unknown var void while with yield
            """)
        add("js javascript jsx mjs cjs ts typescript tsx mts cts node", .words(Words(keywords: script, quotes: [double, single, back])))
        add("json jsonc json5 jsonl ndjson", .words(Words(keywords: words("true false null"), hasTypes: false, hasQuotedKeys: true)))
        add("java", .words(Words(keywords: words("""
            abstract assert boolean break byte case catch char class const continue default do double else enum extends false final finally float for \
            if implements import instanceof int interface long native new null package permits private protected public record return sealed short \
            static strictfp super switch synchronized this throw throws transient true try var void volatile while yield
            """), quotes: [triple, double, single])))
        add("kotlin kt kts", .words(Words(keywords: words("""
            abstract actual annotation as break by catch class companion const constructor continue crossinline data do else enum expect external \
            false final finally for fun get if import in infix init inline inner interface internal is lateinit noinline null object open operator out \
            override package private protected public reified return sealed set super suspend tailrec this throw true try typealias val var vararg \
            when where while
            """), nestsBlockComments: true, quotes: [triple, double, single])))
        add("groovy gradle scala dart", .words(Words(keywords: words("""
            abstract as assert async await break case catch class const continue def default do else enum extends extension false final finally for \
            given if implements implicit import in instanceof interface is late lazy match mixin new null object override package private protected \
            public required return sealed static super switch this throw trait true try type using val var void while with yield
            """), quotes: [triple, double, single])))
        let c = """
            auto bool break case char const continue default do double else enum extern false float for goto if inline int long register return short \
            signed sizeof static struct switch true typedef union unsigned void volatile while nullptr NULL
            """
        add("c h", .words(Words(keywords: words(c), sigils: "#")))
        add("cpp c++ cc cxx hpp objc objective-c objectivec objcpp m mm metal glsl hlsl", .words(Words(keywords: words(c + """
             alignas alignof and catch class co_await co_return co_yield concept consteval constexpr constinit decltype delete explicit export final \
            friend id import instancetype mutable namespace new nil noexcept nonnull nullable not operator or override private protected public \
            requires self super template this throw try typeid typename using virtual kernel device constant thread uniform vertex fragment YES NO
            """), sigils: "#@")))
        add("cs csharp c#", .words(Words(keywords: words("""
            abstract as async await base bool break byte case catch char checked class const continue decimal default delegate do double else enum \
            event explicit extern false finally fixed float for foreach get goto if implicit in init int interface internal is lock long nameof \
            namespace new null object operator out override params private protected public readonly record ref required return sbyte sealed set short \
            sizeof static string struct switch this throw true try typeof uint ulong unsafe ushort using var virtual void volatile when where while \
            with yield
            """), sigils: "#")))
        add("go golang", .words(Words(keywords: words("""
            any bool break byte case chan complex128 complex64 const continue default defer else error fallthrough false float32 float64 for func go \
            goto if import int int16 int32 int64 int8 interface iota map nil package range return rune select string struct switch true type uint \
            uint16 uint32 uint64 uint8 uintptr var
            """), quotes: [double, single, back], sigils: "")))
        add("rust rs", .words(Words(keywords: words("""
            as async await bool break char const continue crate dyn else enum extern f32 f64 false fn for i128 i16 i32 i64 i8 if impl in isize let \
            loop macro_rules match mod move mut pub ref return self Self static str struct super trait true type u128 u16 u32 u64 u8 unsafe use usize \
            where while
            """), nestsBlockComments: true, quotes: [Words.Quote(mark: "\"", isMultiline: true)], sigils: "", hasCharacters: true)))
        add("zig", .words(Words(keywords: words("""
            align and anyerror anytype bool break catch comptime const continue defer else enum errdefer error export extern false fn for if inline \
            null or orelse packed pub return struct switch test true try type undefined union unreachable usize var void volatile while u8 u16 u32 \
            u64 i8 i16 i32 i64 f32 f64
            """), hasBlockComments: false)))
        add("php", .words(Words(keywords: words("""
            abstract and array as break callable case catch class clone const continue declare default do echo else elseif empty enum extends false \
            final finally fn for foreach function global if implements include instanceof insteadof interface isset list match namespace new null or \
            print private protected public readonly require require_once return static switch throw trait true try unset use var while xor yield
            """), lineComments: ["//", "#"], sigils: "", hasVariables: true)))
        add("python py python3 ipython pycon starlark bzl", .words(Words(keywords: words("""
            and as assert async await break case class continue def del elif else except False finally for from global if import in is lambda match \
            None nonlocal not or pass raise return self True try while with yield
            """), lineComments: ["#"], hasBlockComments: false, quotes: [triple, Words.Quote(mark: "'''", isMultiline: true), double, single])))
        add("ruby rb podfile gemfile fastfile", .words(Words(keywords: words("""
            alias and begin break case class def defined? do else elsif end ensure extend false for if in include module next nil not or private \
            protected public raise redo require require_relative rescue retry return self super then true undef unless until when while yield
            """), lineComments: ["#"], hasBlockComments: false)))
        add("lua", .words(Words(keywords: words("""
            and break do else elseif end false for function goto if in local nil not or repeat return then true until while
            """), lineComments: ["--"], hasBlockComments: false, sigils: "", hasTypes: false)))
        add("elixir ex exs", .words(Words(keywords: words("""
            after alias and case catch cond def defimpl defmacro defmodule defp defprotocol defstruct do else end false fn for if import in nil not or \
            quote raise receive require rescue true try unless use when with
            """), lineComments: ["#"], hasBlockComments: false, quotes: [triple, double, single])))
        add("r perl pl nim julia jl", .words(Words(keywords: words("""
            and begin break const do else elseif elsif end false FALSE for foreach function if import in let local my next not NULL or our proc repeat \
            return sub TRUE true type unless use using var when while
            """), lineComments: ["#"], hasBlockComments: false)))
        add("sql postgres postgresql psql mysql sqlite plsql tsql", .words(Words(keywords: words("""
            add all alter analyze and any as asc begin between bigint boolean by cascade case char check column commit concurrently conflict constraint \
            create cross current_timestamp database date default delete desc distinct do drop else end except exists explain false foreign from full \
            function grant group having if in index inner insert int integer interval into is join json jsonb key lateral left like ilike limit lock \
            materialized not null numeric offset on or order outer over partition primary references refresh rename replace returning revoke right \
            rollback row rows schema select set table text then timestamp timestamptz to transaction trigger true truncate union unique update using \
            uuid vacuum values varchar view when where with
            """), lineComments: ["--"], quotes: [single, double], sigils: "", hasTypes: false, ignoresCase: true)))
        add("graphql gql", .words(Words(keywords: words("""
            directive enum extend false fragment implements input interface mutation null on query scalar schema subscription true type union
            """), lineComments: ["#"], hasBlockComments: false, quotes: [triple, double])))
        add("proto protobuf", .words(Words(keywords: words("""
            bool bytes double enum extend false fixed32 fixed64 float import int32 int64 map message oneof option optional package public repeated \
            required reserved returns rpc service sfixed32 sfixed64 sint32 sint64 stream string syntax true uint32 uint64
            """))))
        add("dockerfile docker containerfile", .words(Words(keywords: words("""
            add arg as cmd copy entrypoint env expose from healthcheck label onbuild run shell stopsignal user volume workdir
            """), lineComments: ["#"], hasBlockComments: false, sigils: "", hasVariables: true, hasTypes: false, ignoresCase: true)))
        add("makefile make mk cmake nix", .words(Words(keywords: words("""
            define else endef endif export ifdef ifeq ifndef ifneq include override unexport function endfunction foreach endforeach if elseif \
            macro endmacro return set in inherit let rec then true false null with
            """), lineComments: ["#"], hasBlockComments: false, sigils: "", hasVariables: true, hasTypes: false)))
        add("hcl terraform tf", .words(Words(keywords: words("""
            data dynamic false for if in locals module null output provider resource terraform true variable
            """), lineComments: ["#", "//"], sigils: "", hasTypes: false)))

        add("sh bash zsh shell fish console shell-session shellsession terminal ksh", .shell)
        add("yaml yml", .keys(separator: UInt8(ascii: ":")))
        add("toml ini cfg conf env dotenv properties editorconfig", .keys(separator: UInt8(ascii: "=")))
        add("html xml svg vue svelte plist xhtml htm astro", .markup)
        add("css scss less sass", .styles)
        add("diff patch udiff", .diff)
        return all
    }()
}

/// One pass over the code's bytes: every mark starts and ends beside an ASCII character, so none splits another one.
private nonisolated struct CodeLexer {
    let bytes: [UInt8]
    private(set) var marks: [(range: Range<Int>, role: FeedCodeRole)] = []
    private var at = 0

    init(_ code: String) {
        bytes = Array(code.utf8)
    }

    mutating func run(_ language: CodeLanguage) {
        switch language {
        case let .words(words): readWords(words)
        case .shell: readShell()
        case let .keys(separator): readKeys(separator)
        case .markup: readMarkup()
        case .styles: readStyles()
        case .diff: readDiff()
        }
    }

    // MARK: Pieces

    private func byte(_ index: Int) -> UInt8? { bytes.indices.contains(index) ? bytes[index] : nil }

    private func starts(_ text: String, at index: Int) -> Bool {
        var index = index
        for unit in text.utf8 {
            guard byte(index) == unit else { return false }
            index += 1
        }
        return true
    }

    private static func isDigit(_ byte: UInt8?) -> Bool { byte.map { $0 >= 0x30 && $0 <= 0x39 } ?? false }
    private static func isUpper(_ byte: UInt8?) -> Bool { byte.map { $0 >= 0x41 && $0 <= 0x5A } ?? false }
    private static func isLower(_ byte: UInt8?) -> Bool { byte.map { $0 >= 0x61 && $0 <= 0x7A } ?? false }
    /// A letter, `_`, or any character outside ASCII.
    private static func isNameStart(_ byte: UInt8?) -> Bool { isUpper(byte) || isLower(byte) || byte == 0x5F || (byte ?? 0) >= 0x80 }
    private static func isName(_ byte: UInt8?) -> Bool { isNameStart(byte) || isDigit(byte) }
    private static func isSpace(_ byte: UInt8?) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D }

    private mutating func mark(_ role: FeedCodeRole, from start: Int) {
        guard at > start else { return }
        marks.append((start..<at, role))
    }

    private func text(from start: Int) -> String { String(decoding: bytes[start..<at], as: UTF8.self) }

    private mutating func skipSpaces() {
        while byte(at) == 0x20 || byte(at) == 0x09 { at += 1 }
    }

    private mutating func skipLine() {
        while let next = byte(at), next != 0x0A, next != 0x0D { at += 1 }
    }

    private mutating func skipName(dashes: Bool = false) {
        while Self.isName(byte(at)) || (dashes && byte(at) == UInt8(ascii: "-")) { at += 1 }
    }

    /// The first byte after the spaces that follow.
    private func next() -> UInt8? {
        var index = at
        while byte(index) == 0x20 || byte(index) == 0x09 { index += 1 }
        return byte(index)
    }

    /// Past a string that starts here with `mark`, or to the line's end when it does not close on its line.
    private mutating func skipString(_ mark: String, isMultiline: Bool, interpolates: Bool = false, escapes: Bool = true) {
        at += mark.utf8.count
        while let next = byte(at) {
            if escapes, next == UInt8(ascii: "\\") {
                if interpolates, byte(at + 1) == UInt8(ascii: "(") {
                    at += 1
                    skipParentheses()
                } else {
                    at = min(at + 2, bytes.count)
                }
            } else if starts(mark, at: at) {
                at += mark.utf8.count
                return
            } else if !isMultiline, next == 0x0A || next == 0x0D {
                return
            } else {
                at += 1
            }
        }
    }

    /// Past the code in `\(…)`, with the strings and parentheses in it; to the line's end at most.
    private mutating func skipParentheses() {
        var depth = 0
        while let next = byte(at), next != 0x0A {
            if next == UInt8(ascii: "\"") {
                skipString("\"", isMultiline: false)
                continue
            }
            at += 1
            if next == UInt8(ascii: "(") { depth += 1 }
            if next == UInt8(ascii: ")") {
                depth -= 1
                if depth == 0 { return }
            }
        }
    }

    private mutating func skipBlockComment(open: String, close: String, nests: Bool) {
        var depth = 0
        while at < bytes.count {
            if starts(open, at: at), depth == 0 || nests {
                depth += 1
                at += open.utf8.count
            } else if starts(close, at: at) {
                depth -= 1
                at += close.utf8.count
                if depth == 0 { return }
            } else {
                at += 1
            }
        }
    }

    /// Past a number with its base, its fraction, its exponent's letters and its unit; `1...6` is two numbers.
    private mutating func skipNumber() {
        while Self.isName(byte(at)) || (byte(at) == UInt8(ascii: ".") && Self.isDigit(byte(at + 1))) { at += 1 }
    }

    // MARK: Words

    private mutating func readWords(_ language: CodeLanguage.Words) {
        scan: while let next = byte(at) {
            let start = at
            for comment in language.lineComments where starts(comment, at: at) {
                // `$#` and `a#b` are no comments; `//` in an address is in a string.
                if comment == "#", at > 0, !Self.isSpace(byte(at - 1)) { continue }
                skipLine()
                mark(.comment, from: start)
                continue scan
            }
            if language.hasBlockComments, starts("/*", at: at) {
                skipBlockComment(open: "/*", close: "*/", nests: language.nestsBlockComments)
                mark(.comment, from: start)
                continue
            }
            for quote in language.quotes where starts(quote.mark, at: at) {
                skipString(quote.mark, isMultiline: quote.isMultiline, interpolates: language.interpolates)
                let isKey = language.hasQuotedKeys && self.next() == UInt8(ascii: ":")
                mark(isKey ? .type : .string, from: start)
                continue scan
            }
            if language.hasCharacters, next == UInt8(ascii: "'") {
                // 'a' or '\n'; a lifetime has no end.
                let end = byte(at + 1) == UInt8(ascii: "\\") ? at + 3 : at + 2
                if byte(end) == UInt8(ascii: "'") {
                    at = end + 1
                    mark(.string, from: start)
                } else {
                    at += 1
                    skipName()
                }
            } else if Self.isDigit(next) {
                skipNumber()
                mark(.number, from: start)
            } else if language.hasVariables, next == UInt8(ascii: "$") {
                skipVariable()
                mark(.type, from: start)
            } else if language.sigils.utf8.contains(next), Self.isNameStart(byte(at + 1)) {
                at += 1
                skipName()
                mark(.keyword, from: start)
            } else if Self.isNameStart(next) {
                skipName()
                markWord(from: start, language)
            } else {
                at += 1
            }
        }
    }

    private mutating func markWord(from start: Int, _ language: CodeLanguage.Words) {
        let word = text(from: start)
        // `.default` and `x.in` are members, `0..<in` is not.
        let isMember = start > 0 && bytes[start - 1] == UInt8(ascii: ".") && !(start > 1 && bytes[start - 2] == UInt8(ascii: "."))
        if !isMember, language.keywords.contains(language.ignoresCase ? word.lowercased() : word) {
            mark(.keyword, from: start)
        } else if language.hasTypes, Self.isUpper(bytes[start]), word.utf8.count == 1 || word.utf8.contains(where: { Self.isLower($0) }) {
            mark(.type, from: start)
        } else if byte(at) == UInt8(ascii: "(") || (language.hasCharacters && byte(at) == UInt8(ascii: "!") && byte(at + 1) != UInt8(ascii: "=")) {
            mark(.call, from: start)
        }
    }

    /// Past `$name`, `${…}` or `$1`; at least the `$`.
    private mutating func skipVariable() {
        at += 1
        if byte(at) == UInt8(ascii: "{") {
            while let next = byte(at), next != 0x0A {
                at += 1
                if next == UInt8(ascii: "}") { return }
            }
        } else if Self.isNameStart(byte(at)) {
            skipName()
        } else if let next = byte(at), Self.isDigit(next) || "?#@*!$".utf8.contains(next) {
            at += 1
        }
    }

    // MARK: Shell

    private static let shellKeywords: Set<String> = [
        "if", "then", "elif", "else", "fi", "for", "while", "until", "do", "done", "case", "esac", "in", "function", "select", "return", "export", "local",
        "set", "unset", "source", "exit", "break", "continue", "readonly", "declare", "typeset",
    ]
    /// After these a command follows.
    private static let shellPrefixes: Set<String> = [
        "if", "then", "elif", "else", "while", "until", "do", "sudo", "env", "time", "nohup", "exec", "command", "xargs",
    ]

    private mutating func readShell() {
        /// A command may stand here: the first word of a line, or after `|`, `;`, `&&`, `(`.
        var isCommand = true
        while let next = byte(at) {
            let start = at
            switch next {
            case 0x20, 0x09:
                at += 1
            case 0x0A, 0x0D:
                at += 1
                if start == 0 || bytes[start - 1] != UInt8(ascii: "\\") { isCommand = true }
            case UInt8(ascii: "#") where start == 0 || Self.isSpace(bytes[start - 1]):
                skipLine()
                mark(.comment, from: start)
            case UInt8(ascii: "\""):
                skipString("\"", isMultiline: true)
                mark(.string, from: start)
                isCommand = false
            case UInt8(ascii: "'"):
                skipString("'", isMultiline: true, escapes: false)
                mark(.string, from: start)
                isCommand = false
            case UInt8(ascii: "$") where isCommand && Self.isSpace(byte(at + 1)):
                // The prompt before a command.
                at += 1
            case UInt8(ascii: "$") where byte(at + 1) == UInt8(ascii: "("):
                at += 2
                isCommand = true
            case UInt8(ascii: "$"):
                skipVariable()
                mark(.type, from: start)
                isCommand = false
            case UInt8(ascii: "|"), UInt8(ascii: ";"), UInt8(ascii: "("), UInt8(ascii: "`"), UInt8(ascii: "{"), UInt8(ascii: "!"):
                at += 1
                isCommand = true
            case UInt8(ascii: "&"):
                at += 1
                // `2>&1` is no new command.
                if start == 0 || bytes[start - 1] != UInt8(ascii: ">") { isCommand = true }
            case UInt8(ascii: ")"), UInt8(ascii: "}"), UInt8(ascii: "<"), UInt8(ascii: ">"):
                at += 1
                isCommand = false
            default:
                readShellWord(isCommand: &isCommand)
            }
        }
    }

    private mutating func readShellWord(isCommand: inout Bool) {
        let start = at
        while let next = byte(at), !Self.isSpace(next), !"\"'$|;&()`<>".utf8.contains(next) {
            if isCommand, next == UInt8(ascii: "="), Self.isNameStart(bytes[start]) {
                // NAME=value before a command.
                mark(.type, from: start)
                at += 1
                while let next = byte(at), !Self.isSpace(next), !"\"'$|;&()`<>".utf8.contains(next) { at += 1 }
                isCommand = Self.isSpace(byte(at))
                return
            }
            at += next == UInt8(ascii: "\\") ? min(2, bytes.count - at) : 1
        }
        if at == start {
            at += 1
            return
        }
        guard isCommand else {
            if text(from: start) == "in" { mark(.keyword, from: start) }
            return
        }
        // An option of a command that takes one: `sudo -u me make`.
        if bytes[start] == UInt8(ascii: "-") { return }
        let word = text(from: start)
        mark(Self.shellKeywords.contains(word) ? .keyword : .call, from: start)
        isCommand = Self.shellPrefixes.contains(word)
    }

    // MARK: Keys and values

    private mutating func readKeys(_ separator: UInt8) {
        while at < bytes.count {
            skipSpaces()
            if separator == UInt8(ascii: ":") {
                while byte(at) == UInt8(ascii: "-"), byte(at + 1) == 0x20 {
                    at += 1
                    skipSpaces()
                }
            } else if byte(at) == UInt8(ascii: "[") {
                // A section, not an array: those stand after a key.
                let start = at
                while let next = byte(at), next != 0x0A, next != 0x0D, next != UInt8(ascii: "#") { at += 1 }
                mark(.keyword, from: start)
            }
            let start = at
            if let quote = byte(at), quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
                skipString(quote == UInt8(ascii: "\"") ? "\"" : "'", isMultiline: false)
            } else {
                while let next = byte(at), Self.isName(next) || "-./$@ ".utf8.contains(next) { at += 1 }
                while at > start, byte(at - 1) == 0x20 { at -= 1 }
            }
            // `a: b` and `a:` at the line's end; `http://x` is a value.
            if next() == separator, separator != UInt8(ascii: ":") || Self.isSpace(byte(at + 1)) || at + 1 == bytes.count {
                mark(.type, from: start)
                skipSpaces()
                at += 1
            } else {
                at = start
            }
            readValue()
        }
    }

    /// To the line's end: its strings, numbers, `true` and the like, and its comment.
    private mutating func readValue() {
        while let next = byte(at) {
            let start = at
            switch next {
            case 0x0A, 0x0D:
                at += 1
                return
            case UInt8(ascii: "#") where start == 0 || Self.isSpace(bytes[start - 1]), UInt8(ascii: ";") where start == 0 || bytes[start - 1] == 0x0A:
                skipLine()
                mark(.comment, from: start)
            case UInt8(ascii: "\""), UInt8(ascii: "'"):
                let isWord = start > 0 && Self.isName(bytes[start - 1])
                if isWord {
                    at += 1
                } else {
                    skipString(next == UInt8(ascii: "\"") ? "\"" : "'", isMultiline: false, escapes: next == UInt8(ascii: "\""))
                    mark(.string, from: start)
                }
            default:
                guard Self.isName(next) || next == UInt8(ascii: "$") else {
                    at += 1
                    continue
                }
                // A whole word: `8080`, not the digits of `v1.2-beta`.
                while let next = byte(at), !Self.isSpace(next), !",]}[{\"'".utf8.contains(next) { at += 1 }
                let word = text(from: start)
                if ["true", "false", "null", "yes", "no", "on", "off"].contains(word.lowercased()) {
                    mark(.keyword, from: start)
                } else if Double(word) != nil {
                    mark(.number, from: start)
                }
            }
        }
    }

    // MARK: Markup, styles, diffs

    private mutating func readMarkup() {
        while let next = byte(at) {
            let start = at
            if starts("<!--", at: at) {
                skipBlockComment(open: "<!--", close: "-->", nests: false)
                mark(.comment, from: start)
            } else if next == UInt8(ascii: "<"), let first = byte(at + 1), Self.isNameStart(first) || "/!?".utf8.contains(first) {
                at += 1
                while let next = byte(at), "/!?".utf8.contains(next) { at += 1 }
                let name = at
                while Self.isName(byte(at)) || byte(at).map({ "-:.".utf8.contains($0) }) == true { at += 1 }
                mark(.keyword, from: name)
                readAttributes()
            } else {
                at += 1
            }
        }
    }

    private mutating func readAttributes() {
        while let next = byte(at), next != UInt8(ascii: ">") {
            let start = at
            if next == UInt8(ascii: "\"") || next == UInt8(ascii: "'") {
                skipString(next == UInt8(ascii: "\"") ? "\"" : "'", isMultiline: true, escapes: false)
                mark(.string, from: start)
            } else if Self.isNameStart(next) || ":@".utf8.contains(next) {
                at += 1
                while Self.isName(byte(at)) || byte(at).map({ "-:.".utf8.contains($0) }) == true { at += 1 }
                mark(.type, from: start)
            } else {
                at += 1
            }
        }
    }

    private mutating func readStyles() {
        var depth = 0
        /// A declaration may start here: after `{`, `;` or `}`.
        var isStart = true
        while let next = byte(at) {
            let start = at
            if starts("/*", at: at) {
                skipBlockComment(open: "/*", close: "*/", nests: false)
                mark(.comment, from: start)
            } else if starts("//", at: at), start == 0 || Self.isSpace(bytes[start - 1]) {
                skipLine()
                mark(.comment, from: start)
            } else if next == UInt8(ascii: "\"") || next == UInt8(ascii: "'") {
                skipString(next == UInt8(ascii: "\"") ? "\"" : "'", isMultiline: false)
                mark(.string, from: start)
            } else if next == UInt8(ascii: "@"), Self.isNameStart(byte(at + 1)) {
                at += 1
                skipName(dashes: true)
                mark(.keyword, from: start)
                isStart = false
            } else if Self.isDigit(next) || (next == UInt8(ascii: "#") && depth > 0 && !isStart) {
                at += 1
                skipNumber()
                if byte(at) == UInt8(ascii: "%") { at += 1 }
                mark(.number, from: start)
            } else if Self.isNameStart(next) || (next == UInt8(ascii: "$") || starts("--", at: at)) {
                at += 1
                skipName(dashes: true)
                if isStart, self.next() == UInt8(ascii: ":"), depth > 0 || next == UInt8(ascii: "$") {
                    mark(.type, from: start)
                } else if byte(at) == UInt8(ascii: "(") {
                    mark(.call, from: start)
                }
                isStart = false
            } else {
                at += 1
                switch next {
                case UInt8(ascii: "{"): (depth, isStart) = (depth + 1, true)
                case UInt8(ascii: "}"): (depth, isStart) = (max(depth - 1, 0), true)
                case UInt8(ascii: ";"): isStart = true
                default: if !Self.isSpace(next) { isStart = false }
                }
            }
        }
    }

    private mutating func readDiff() {
        while at < bytes.count {
            let start = at
            skipLine()
            let role: FeedCodeRole? = if ["+++", "---", "diff ", "index "].contains(where: { starts($0, at: start) }) {
                .comment
            } else if starts("@@", at: start) {
                .type
            } else {
                switch byte(start) {
                case UInt8(ascii: "+"): .added
                case UInt8(ascii: "-"): .removed
                default: nil
                }
            }
            if let role { mark(role, from: start) }
            while byte(at) == 0x0A || byte(at) == 0x0D { at += 1 }
        }
    }
}
