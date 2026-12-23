import Foundation
import Testing
@testable import Workdeck

/// What one side of a link was told, in order.
@MainActor
private final class Told {
    var hellos: [MacHello] = []
    var ends: [LinkEnd] = []
    var asked: [LinkRequest] = []
}

/// Two Workdecks joined in memory (other Macs spec §4): "there" speaks first.
@MainActor
@Suite(.hangGuard)
struct LinkSessionTests {
    private let clock = ManualClock()
    private let here = Self.hello("MacBook Pro", id: "5a1c2e3f-0b4d-4e6f-8a7b-9c0d1e2f3a4b")
    private let there = Self.hello("Mac mini", id: "0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e50")

    private static func hello(_ name: String, id: String, versions: ClosedRange<Int> = 1...1) -> MacHello {
        MacHello(id: MacID(id)!, name: name, user: "sam", model: "Mac16,10", chip: "M5 Pro", version: "1.5.0",
                 oldest: versions.lowerBound, newest: versions.upperBound, addresses: ["mac-mini.local"], hostKeys: [])
    }

    private func session(_ channel: MemoryChannel, _ hello: MacHello, speaksFirst: Bool, expects: MacID?,
                         maxLinesPerSecond: Int = LinkSession.maxLinesPerSecond) -> (LinkSession, Told) {
        let told = Told()
        let session = LinkSession(channel: channel, hello: hello, speaksFirst: speaksFirst, expects: expects, clock: clock,
                                  maxLinesPerSecond: maxLinesPerSecond)
        session.onReady = { told.hellos.append($0) }
        session.onEnd = { told.ends.append($0) }
        session.onAsk = { told.asked.append($0); return .done }
        return (session, told)
    }

    private func waitFor(_ condition: () -> Bool) async -> Bool {
        var time = OwnTime(.seconds(10))
        while !condition() {
            guard time.isLeft() else { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }

    /// Both sides ready, and all four timers set.
    private func link() async throws -> (here: LinkSession, toldHere: Told, there: LinkSession, toldThere: Told) {
        let (a, b) = MemoryChannel.pair()
        let (mine, toldHere) = session(a, here, speaksFirst: false, expects: there.id)
        let (theirs, toldThere) = session(b, there, speaksFirst: true, expects: here.id)
        mine.start()
        theirs.start()
        try #require(await clock.holds([.seconds(10), .seconds(10), .seconds(30), .seconds(30)]))
        return (mine, toldHere, theirs, toldThere)
    }

    /// One session that is ready, the other end in the test's hands.
    private func linkByHand(speaksFirst: Bool = false, maxLinesPerSecond: Int = LinkSession.maxLinesPerSecond) async throws -> (LinkSession, Told, MemoryChannel, AsyncStream<Data>.Iterator) {
        let (a, b) = MemoryChannel.pair()
        let (session, told) = session(a, here, speaksFirst: speaksFirst, expects: there.id, maxLinesPerSecond: maxLinesPerSecond)
        session.start()
        b.send(LinkMessage.hello(there).line)
        var lines = b.lines.makeAsyncIterator()
        #expect(await next(&lines) == .hello(here))
        try #require(await clock.holds([.seconds(10), .seconds(30)]))
        return (session, told, b, lines)
    }

    private func next(_ lines: inout AsyncStream<Data>.Iterator) async -> LinkMessage? {
        await lines.next(isolation: #isolation).flatMap(LinkMessage.init(line:))
    }

    // MARK: Opening

    @Test func bothSaySoWhenReady() async throws {
        let (a, b) = MemoryChannel.pair()
        let (mine, toldHere) = session(a, here, speaksFirst: false, expects: there.id)
        mine.start()
        // Nothing is said, and nothing can be asked, before the Mac there has spoken.
        #expect(await clock.holds([.seconds(20)]))
        #expect(await mine.ask(.forget) == nil)
        let (theirs, toldThere) = session(b, there, speaksFirst: true, expects: here.id)
        theirs.start()
        #expect(await waitFor { !toldHere.hellos.isEmpty && !toldThere.hellos.isEmpty })
        #expect(toldHere.hellos == [there])
        #expect(toldThere.hellos == [here])
        #expect(toldHere.ends.isEmpty && toldThere.ends.isEmpty)
    }

    @Test(arguments: [true, false]) func noHelloWithinTwentySecondsEndsIt(speaksFirst: Bool) async {
        let (a, b) = MemoryChannel.pair()
        let (session, told) = session(a, here, speaksFirst: speaksFirst, expects: nil)
        session.start()
        #expect(await clock.holds([.seconds(20)]))
        clock.advance(by: .seconds(19))
        // Whatever else it says does not count.
        b.send(Data(#"{"type":"weather"}"#.utf8))
        #expect(await clock.holds([.seconds(1)]))
        clock.advance(by: .seconds(1))
        #expect(await waitFor { !told.ends.isEmpty })
        #expect(told.ends == [.silent])
        #expect(told.hellos.isEmpty)
    }

    /// Here is older, then there.
    @Test(arguments: [(1...1, 2...3, LinkEnd.updateHere, LinkEnd.updateThere), (2...3, 1...1, .updateThere, .updateHere)])
    func theOlderSideIsToldToUpdate(mine: ClosedRange<Int>, theirs: ClosedRange<Int>, saysHere: LinkEnd, saysThere: LinkEnd) async {
        let (a, b) = MemoryChannel.pair()
        let (one, toldHere) = session(a, Self.hello("MacBook Pro", id: here.id.text, versions: mine), speaksFirst: false, expects: nil)
        let (two, toldThere) = session(b, Self.hello("Mac mini", id: there.id.text, versions: theirs), speaksFirst: true, expects: nil)
        one.start()
        two.start()
        #expect(await waitFor { !toldHere.ends.isEmpty && !toldThere.ends.isEmpty })
        #expect(toldHere.ends == [saysHere])
        #expect(toldThere.ends == [saysThere])
        #expect(toldHere.hellos.isEmpty && toldThere.hellos.isEmpty)
    }

    @Test func anotherMacsHelloIsRefused() async {
        let (a, b) = MemoryChannel.pair()
        let (session, told) = session(a, here, speaksFirst: false, expects: there.id)
        session.start()
        b.send(LinkMessage.hello(Self.hello("Studio", id: "11111111-2222-4333-8444-555555555555")).line)
        // Not even this Mac's name goes there.
        var lines = b.lines.makeAsyncIterator()
        #expect(await lines.next(isolation: #isolation) == nil)
        #expect(told.ends == [.wrongMac])
        #expect(told.hellos.isEmpty)
    }

    @Test func aRefusalComesInPlaceOfAHello() async {
        let (a, b) = MemoryChannel.pair()
        let (session, told) = session(a, here, speaksFirst: false, expects: there.id)
        session.start()
        b.send(LinkMessage.refused(.notRunning).line)
        #expect(await waitFor { !told.ends.isEmpty })
        #expect(told.ends == [.refused(.notRunning)])
    }

    /// Who it is comes first: until then nothing is done for it.
    @Test func nothingIsAnsweredBeforeTheHello() async {
        let (a, b) = MemoryChannel.pair()
        let (session, told) = session(a, there, speaksFirst: true, expects: here.id)
        session.start()
        b.send(LinkMessage.ask(id: "1", .forget).line)
        #expect(await waitFor { !told.ends.isEmpty })
        #expect(told.ends == [.garbled])
        #expect(told.asked.isEmpty)
    }

    // MARK: Signs of life

    @Test(arguments: [false, true]) func aliveGoesBothWays(speaksFirst: Bool) async throws {
        var (session, _, end, lines) = try await linkByHand(speaksFirst: speaksFirst)
        for _ in 0..<2 {
            clock.advance(by: .seconds(10))
            #expect(await next(&lines) == .alive)
            end.send(LinkMessage.alive.line)
            #expect(await clock.holds([.seconds(10), .seconds(30)]))
        }
        session.end()
        #expect(await clock.holds([]))
    }

    /// For longer than a silence may last.
    @Test func theSignsAloneKeepTwoTogether() async throws {
        let link = try await link()
        for _ in 0..<4 {
            clock.advance(by: .seconds(10))
            try #require(await clock.holds([.seconds(10), .seconds(10), .seconds(30), .seconds(30)]))
        }
        #expect(link.toldHere.ends.isEmpty && link.toldThere.ends.isEmpty)
    }

    @Test func thirtySecondsOfSilenceEndIt() async throws {
        let (session, told, end, _) = try await linkByHand()
        clock.advance(by: .seconds(29))
        #expect(await clock.holds([.seconds(1), .seconds(10)]))
        // Any line is a sign of life, one of a newer Workdeck's too.
        end.send(Data(#"{"type":"weather"}"#.utf8))
        #expect(await clock.holds([.seconds(10), .seconds(30)]))
        clock.advance(by: .seconds(29))
        #expect(await clock.holds([.seconds(1), .seconds(10)]))
        #expect(told.ends.isEmpty)
        clock.advance(by: .seconds(1))
        #expect(await waitFor { !told.ends.isEmpty })
        #expect(told.ends == [.silent])
        #expect(await clock.holds([]))
        #expect(await session.ask(.forget) == nil)
    }

    // MARK: Asking

    @Test func anAskIsAnswered() async throws {
        let link = try await link()
        let pair = LinkRequest.pair(MacPairRequest(id: here.id, name: "MacBook Pro", key: SSHKeyPair().publicKey))
        link.there.onAsk = { request in
            link.toldThere.asked.append(request)
            // The one asked first is answered last.
            if request == .forget { _ = await waitFor { link.toldThere.asked.count == 2 } }
            return request == .forget ? .done : .failed("Not now")
        }
        async let first = link.here.ask(.forget)
        #expect(await waitFor { link.toldThere.asked == [.forget] })
        #expect(await link.here.ask(pair) == .failed("Not now"))
        #expect(await first == .done)
        #expect(link.toldThere.asked == [.forget, pair])
        // The other way too; and what only a newer Workdeck knows is said to be unknown, without a word to anyone.
        #expect(await link.there.ask(.forget) == .done)
        #expect(await link.there.ask(.unknown) == .unknownRequest)
        #expect(link.toldHere.asked == [.forget])
        link.here.onAsk = nil
        #expect(await link.there.ask(.forget) == .unknownRequest)
    }

    @Test func anAskWhoseLinkEndsGetsNothing() async throws {
        let link = try await link()
        let (held, release) = AsyncStream.makeStream(of: Void.self)
        var finished = false
        link.there.onAsk = { request in
            link.toldThere.asked.append(request)
            for await _ in held {}
            finished = true
            return .done
        }
        async let answer = link.here.ask(.forget)
        #expect(await waitFor { !link.toldThere.asked.isEmpty })
        link.there.end()
        #expect(await answer == nil)
        #expect(link.toldHere.ends == [.closed])
        // What was begun there is done there all the same.
        release.finish()
        #expect(await waitFor { finished })
    }

    /// Ended any earlier, the other Mac would never hear what came of it.
    @Test func aLinkEndedOnceItsAnswerIsOutLosesNothing() async throws {
        let link = try await link()
        link.there.onAnswered = { request, answer in
            #expect(request == .forget && answer == .done)
            link.there.end()
        }
        #expect(await link.here.ask(.forget) == .done)
        #expect(await waitFor { !link.toldHere.ends.isEmpty })
        #expect(link.toldHere.ends == [.closed] && link.toldThere.ends == [.closed])
    }

    // MARK: Chats

    @Test func aStateGoesOverOnceTheLinkIsReady() async throws {
        let (a, b) = MemoryChannel.pair()
        let (mine, _) = session(a, here, speaksFirst: false, expects: there.id)
        let (theirs, toldThere) = session(b, there, speaksFirst: true, expects: here.id)
        var seen: [MacState] = []
        mine.onState = { seen.append($0) }
        let state = MacState.made([.made()])
        theirs.tell(MacStateLine(.made([.made("early")])))
        mine.start()
        theirs.start()
        #expect(await waitFor { !toldThere.hellos.isEmpty })
        theirs.tell(MacStateLine(state))
        #expect(await waitFor { !seen.isEmpty })
        #expect(seen == [state])
        // One that is still on its way when this side ends the link is nothing.
        theirs.tell(MacStateLine(.made([])))
        mine.end()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(seen == [state])
    }

    /// The other side would end the link at such a line.
    @Test func aStateTooLongLosesItsSteps() async throws {
        let (session, _, _, lines) = try await linkByHand()
        var end = lines
        func chats(_ change: (inout MacChat) -> Void) -> MacState {
            .made((0..<200).map { number in
                var chat = MacChat.made("chat-\(number)")
                change(&chat)
                return chat
            })
        }
        let long = String(repeating: "a", count: 2000)
        let step = MacChat.Step(action: long, at: fixedNow)
        let agent = MacChat.Agent(id: "a1", kind: "Explore", task: long, startedAt: fixedNow, isBackground: false, steps: 1)
        let withSteps = chats { $0.steps = [step, step, step] }
        session.tell(MacStateLine(withSteps))
        #expect(LinkMessage.state(withSteps).line.count > LinkLine.maxBytes)
        // Read as the other side reads it, which takes no longer line.
        #expect(await next(&end) == .state(withSteps.withoutSteps))
        #expect(withSteps.withoutSteps.chats.count == 200)
        // Not even then.
        session.tell(MacStateLine(chats { ($0.steps, $0.agents) = ([step], [agent, agent, agent]) }))
        #expect(await next(&end) == .state(chats { _ in }))
    }

    // MARK: The end

    @Test func endIsToldOnce() async throws {
        let link = try await link()
        link.here.end()
        link.here.end()
        #expect(link.toldHere.ends == [.closed])
        #expect(await waitFor { !link.toldThere.ends.isEmpty })
        link.there.end()
        clock.advance(by: .seconds(60))
        #expect(await clock.holds([]))
        #expect(link.toldHere.ends == [.closed])
        #expect(link.toldThere.ends == [.closed])
        link.here.start()
        #expect(await clock.holds([]))
    }

    @Test(arguments: [Data("zsh: killed".utf8), Data(repeating: UInt8(ascii: " "), count: LinkLine.maxBytes) + LinkMessage.alive.line])
    func whatIsNoMessageEndsIt(line: Data) async throws {
        let (session, told, end, _) = try await linkByHand()
        end.send(line)
        end.send(LinkMessage.ask(id: "1", .forget).line)
        #expect(await waitFor { !told.ends.isEmpty })
        #expect(told.ends == [.garbled])
        #expect(told.asked.isEmpty)
        session.end()
        #expect(told.ends == [.garbled])
    }

    /// With a small limit: each line takes turns of the main actor, which other tests keep busy.
    @Test func aFloodEndsIt() async throws {
        #expect(LinkSession.maxLinesPerSecond == 1000)
        let limit = 3
        let (session, told, end, _) = try await linkByHand(maxLinesPerSecond: limit)
        var heard = 0
        session.onSignOfLife = { heard += 1 }
        // Its hello was in the first second too.
        for count in [limit - 1, limit] {
            let before = heard
            for _ in 0..<count { end.send(LinkMessage.alive.line) }
            #expect(await waitFor { heard == before + count })
            #expect(told.ends.isEmpty)
            clock.advance(by: .seconds(1))
        }
        for _ in 0...limit { end.send(LinkMessage.alive.line) }
        #expect(await waitFor { !told.ends.isEmpty })
        #expect(told.ends == [.garbled])
    }

    @Test func oneLetGoLeavesNothingRunning() async throws {
        let (a, b) = MemoryChannel.pair()
        var held: LinkSession? = session(a, here, speaksFirst: false, expects: nil).0
        held?.start()
        b.send(LinkMessage.hello(there).line)
        #expect(await clock.holds([.seconds(10), .seconds(30)]))
        weak let session = held
        held = nil
        #expect(session == nil)
        #expect(await clock.holds([]))
        var lines = b.lines.makeAsyncIterator()
        #expect(await next(&lines) == .hello(here))
        #expect(await lines.next(isolation: #isolation) == nil)
    }
}
