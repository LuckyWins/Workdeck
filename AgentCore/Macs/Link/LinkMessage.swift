import Foundation

/// How a message travels: a JSON object on a line of its own.
nonisolated enum LinkLine {
    /// Before the first message from there: what that user's shell printed comes earlier on the same output.
    static let marker = "WORKDECK-LINK "
    /// A message's length, without its newline.
    static let maxBytes = 1_048_576
}

/// What two linked Workdecks say to each other (other Macs spec §4), told apart by `type`.
nonisolated enum LinkMessage: Equatable, Sendable {
    case hello(MacHello)
    /// A sign of life.
    case alive
    case ask(id: String, LinkRequest)
    case answer(id: String, LinkAnswer)
    /// The chats of the Mac there, which it tells by itself.
    case state(MacState)
    /// In place of a hello, or later: the link ends with it.
    case refused(LinkRefusal)
    /// A newer Workdeck's, passed over.
    case unknown
}

nonisolated enum LinkRequest: Equatable, Sendable {
    /// Let this Mac's key in.
    case pair(MacPairRequest)
    /// Take this Mac's key out.
    case forget
    /// A newer Workdeck's, answered `unknownRequest`.
    case unknown
}

nonisolated enum LinkAnswer: Equatable, Sendable {
    case done
    /// Why not, in the other Mac's words.
    case failed(String)
    case unknownRequest
}

/// The Mac that asks to see the other one.
nonisolated struct MacPairRequest: Codable, Equatable, Sendable {
    var id: MacID
    var name: String
    var key: SSHPublicKey
}

/// Why there is no link, as the side there says it.
nonisolated enum LinkRefusal: String, Codable, Error {
    case notInstalled = "not-installed"
    case notRunning = "not-running"
    case nobodyLoggedIn = "nobody-logged-in"
    case notPaired = "not-paired"
    case invitationEnded = "invitation-ended"
    case remoteLoginOff = "remote-login-off"
    case tooMany = "too-many"
    /// Of a terminal only: its session is not in Workdeck's tmux.
    case noSession = "no-session"
    case failed
}

// MARK: On the line

nonisolated extension LinkMessage: Codable {
    /// `nil` for a line that is no message, or a longer one than a message may be.
    init?(line: Data) {
        guard line.count <= LinkLine.maxBytes, let message = try? JSONDecoder().decode(Self.self, from: line) else { return nil }
        self = message
    }

    /// Without its newline; JSON has none inside.
    var line: Data { (try? JSONEncoder().encode(self)) ?? Data() }

    private enum Key: String, CodingKey { case type, id, hello, request, answer, state, reason }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        self = switch try values.decode(String.self, forKey: .type) {
        case "hello": .hello(try values.decode(MacHello.self, forKey: .hello))
        case "alive": .alive
        case "ask": .ask(id: try values.decode(String.self, forKey: .id), try values.decode(LinkRequest.self, forKey: .request))
        case "answer": .answer(id: try values.decode(String.self, forKey: .id), try values.decode(LinkAnswer.self, forKey: .answer))
        case "state": .state(try values.decode(MacState.self, forKey: .state))
        // A reason only a newer Workdeck knows is a refusal all the same.
        case "refused": .refused(LinkRefusal(rawValue: try values.decode(String.self, forKey: .reason)) ?? .failed)
        default: .unknown
        }
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        try values.encode(type, forKey: .type)
        switch self {
        case .hello(let hello): try values.encode(hello, forKey: .hello)
        case .ask(let id, let request):
            try values.encode(id, forKey: .id)
            try values.encode(request, forKey: .request)
        case .answer(let id, let answer):
            try values.encode(id, forKey: .id)
            try values.encode(answer, forKey: .answer)
        case .state(let state): try values.encode(state, forKey: .state)
        case .refused(let refusal): try values.encode(refusal, forKey: .reason)
        case .alive, .unknown: break
        }
    }
}

nonisolated extension LinkRequest: Codable {
    private enum Key: String, CodingKey { case type, pair }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        self = switch try values.decode(String.self, forKey: .type) {
        case "pair": .pair(try values.decode(MacPairRequest.self, forKey: .pair))
        case "forget": .forget
        default: .unknown
        }
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        try values.encode(type, forKey: .type)
        if case .pair(let request) = self { try values.encode(request, forKey: .pair) }
    }
}

nonisolated extension LinkAnswer: Codable {
    private enum Key: String, CodingKey { case type, reason }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        let type = try values.decode(String.self, forKey: .type)
        self = switch type {
        case "done": .done
        case "failed": .failed(try values.decode(String.self, forKey: .reason))
        case "unknown-request": .unknownRequest
        default: throw DecodingError.dataCorruptedError(forKey: .type, in: values, debugDescription: "Not an answer")
        }
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        try values.encode(type, forKey: .type)
        if case .failed(let reason) = self { try values.encode(reason, forKey: .reason) }
    }
}

nonisolated extension MacPairRequest {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(MacID.self, forKey: .id)
        name = MacName.clean(try values.decode(String.self, forKey: .name))
        key = try values.decode(SSHPublicKey.self, forKey: .key)
    }
}

// MARK: Descriptions

/// Described by its type only: the rest is a Mac's name, user and addresses, and chats' titles.
nonisolated protocol DescribedByType: CustomStringConvertible, CustomReflectable {
    var type: String { get }
}

nonisolated extension DescribedByType {
    var description: String { type }
    var customMirror: Mirror { Mirror(self, children: []) }
}

nonisolated extension LinkMessage: DescribedByType {
    var type: String {
        switch self {
        case .hello: "hello"
        case .alive: "alive"
        case .ask: "ask"
        case .answer: "answer"
        case .state: "state"
        case .refused: "refused"
        case .unknown: "unknown"
        }
    }
}

nonisolated extension LinkRequest: DescribedByType {
    var type: String {
        switch self {
        case .pair: "pair"
        case .forget: "forget"
        case .unknown: "unknown"
        }
    }
}

nonisolated extension LinkAnswer: DescribedByType {
    var type: String {
        switch self {
        case .done: "done"
        case .failed: "failed"
        case .unknownRequest: "unknown-request"
        }
    }
}

nonisolated extension MacPairRequest: DescribedByType {
    var type: String { "pair" }
}
