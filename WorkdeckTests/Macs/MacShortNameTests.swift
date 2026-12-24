import Testing
@testable import Workdeck

/// What a Mac is called where there is little room (spec "Clear which Mac", §1).
struct MacShortNameTests {
    @Test(arguments: [
        ("Mac mini — sam.rivers", "mini"), ("Sam’s Mac mini", "mini"), ("Sam's Mac Studio", "Studio"), ("Mac Pro (office)", "Pro"),
        ("MacBook Pro - Sam", "MacBook Pro"), ("build-server-berlin-07", "build-server"), ("Büro", "Büro"), ("   ", "Mac"), ("\u{202E}", "Mac"),
        ("Sam’s ", "Sam’s"), ("Mac minister", "Mac minister"), ("Mac mini 2", "mini 2"), ("MacBook Air 15", "MacBook Air"), ("\u{200D}", "Mac"),
        ("\u{2800}\u{2800}", "Mac"),
    ])
    func suggests(name: String, short: String) { #expect(MacShortName.suggested(name) == short) }

    /// macOS puts a no-break space before the dash in some languages.
    @Test func aNoBreakSpaceIsASpace() {
        #expect(MacShortName.suggested("Mac mini\u{00A0}— sam.rivers") == "mini")
        #expect(MacShortName.suggested("Sam’s\u{00A0}Mac\u{00A0}Studio") == "Studio")
    }

    @Test func tellsEqualNamesApart() {
        #expect(MacShortName.distinct(["mini", "mini", "Studio"]) == ["mini", "mini 2", "Studio"])
        #expect(MacShortName.distinct(["mini", "mini 2", "mini"]) == ["mini", "mini 2", "mini 3"])
        #expect(MacShortName.distinct(["build-server", "build-server"]) == ["build-server", "build-serv 2"])
        // A word there is no room for goes whole, and one between which the cut falls stays.
        #expect(MacShortName.distinct(["MacBook Pro", "MacBook Pro", "MacBook Air", "MacBook Air"]) == ["MacBook Pro", "MacBook 2", "MacBook Air", "MacBook 3"])
        #expect(MacShortName.distinct(["MacBook Pro", "MacBook 2", "MacBook Pro"]) == ["MacBook Pro", "MacBook 2", "MacBook 3"])
        #expect(MacShortName.distinct(["Big studio b", "Big studio b"]) == ["Big studio b", "Big studio 2"])
        // One that is called so by itself keeps its name.
        #expect(MacShortName.distinct(["mini", "mini", "mini 2"]) == ["mini", "mini 3", "mini 2"])
        let many = MacShortName.distinct(Array(repeating: "build-server", count: 12))
        #expect(Set(many).count == 12 && many.allSatisfy { $0.count <= MacShortName.limit } && many.last == "build-ser 12")
    }

    @Test func cleansWhatIsTyped() {
        #expect(MacShortName.clean("  Office \n") == "Office")
        #expect(MacShortName.clean("Of\u{202E}fice\u{1B}") == "Office")
        #expect(MacShortName.clean("The big office") == "The big offi")
        #expect(MacShortName.clean("Living room 2") == "Living room")
        #expect(["", " \n", "\u{200D}", "\u{202E}", "\u{2800} \u{200D}"].map(MacShortName.clean) == ["", "", "", "", ""])
        // Characters are counted, and none is cut in two.
        let family = "👨‍👩‍👧‍👦"
        #expect(MacShortName.clean(String(repeating: family, count: 14)) == String(repeating: family, count: 12))
    }
}
