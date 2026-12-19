import Foundation

/// How far the King has come with the window: whether the court tour was
/// taken or put by, whether the note on a member's first task was read, which
/// of the later features have been brought out, and the version whose list of
/// changes was last read. The page decides what to show from it (welcome.js);
/// the window keeps it in `WindowMemory`.
struct WelcomeMemory: Codable, Equatable, Sendable {
    var tourSeen: Bool
    var firstWorkSeen: Bool
    /// The later features the King has been introduced to, by their ids in welcome.js.
    var introduced: [String]
    /// The version whose note of what changed the King has read. Nil when no
    /// such note has been read yet, so one is due.
    var seenVersion: String?

    /// The features that wait for a few finished tasks before they show: `FEATURES` in welcome.js.
    static let laterFeatures = ["findPastWork", "chronicle"]

    init(tourSeen: Bool, firstWorkSeen: Bool, introduced: [String], seenVersion: String?) {
        self.tourSeen = tourSeen
        self.firstWorkSeen = firstWorkSeen
        self.introduced = introduced
        self.seenVersion = seenVersion
    }

    /// A part this build cannot read counts as done, so a King is never shown again what was already put by.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        tourSeen = (try? values.decodeIfPresent(Bool.self, forKey: .tourSeen)) ?? true
        firstWorkSeen = (try? values.decodeIfPresent(Bool.self, forKey: .firstWorkSeen)) ?? true
        introduced = (try? values.decodeIfPresent([String].self, forKey: .introduced)) ?? Self.laterFeatures
        seenVersion = (try? values.decodeIfPresent(String.self, forKey: .seenVersion)) ?? nil
    }
}

/// Where a window with no welcome on record starts from.
enum WelcomeStart: Equatable, Sendable {
    /// The app has never kept anything for this King: the tour, the notes and the later features are all to come.
    case newKing
    /// The window kept its memory before it kept a welcome: the King knows the court
    /// and every feature, and has not yet read what changed in this version.
    case fromEarlierBuild
    /// Everything is known and read: nothing is shown. What the tests start from.
    case settled

    /// What a window starting this way, on `version`, keeps.
    func memory(version: String) -> WelcomeMemory {
        switch self {
        case .newKing: WelcomeMemory(tourSeen: false, firstWorkSeen: false, introduced: [], seenVersion: version)
        case .fromEarlierBuild: WelcomeMemory(tourSeen: true, firstWorkSeen: true, introduced: WelcomeMemory.laterFeatures, seenVersion: nil)
        case .settled: WelcomeMemory(tourSeen: true, firstWorkSeen: true, introduced: WelcomeMemory.laterFeatures, seenVersion: version)
        }
    }

    /// A window whose memory is kept in `file` starts as a new King's if the file is not
    /// there yet, and as an earlier build's if it is there and holds no welcome.
    static func of(memoryFile file: URL?) -> WelcomeStart {
        guard let file else { return .settled }
        return FileManager.default.fileExists(atPath: file.path) ? .fromEarlierBuild : .newKing
    }
}

extension WebCourt {
    /// What the page is told of the welcome as it loads: what is kept, and the version running now,
    /// which is empty for a copy built from source.
    struct LaunchWelcome: Encodable {
        var tourSeen: Bool
        var firstWorkSeen: Bool
        var introduced: [String]
        var seenVersion: String?
        var version: String

        init(_ memory: WelcomeMemory, version: String) {
            tourSeen = memory.tourSeen
            firstWorkSeen = memory.firstWorkSeen
            introduced = memory.introduced
            seenVersion = memory.seenVersion
            self.version = version
        }

        /// The version is written even when there is none, so the page can compare it.
        func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(tourSeen, forKey: .tourSeen)
            try values.encode(firstWorkSeen, forKey: .firstWorkSeen)
            try values.encode(introduced, forKey: .introduced)
            try values.encode(seenVersion, forKey: .seenVersion)
            try values.encode(version, forKey: .version)
        }

        private enum CodingKeys: String, CodingKey {
            case tourSeen, firstWorkSeen, introduced, seenVersion, version
        }
    }

    /// Keeps what the page says the King has now seen of the welcome.
    func keepWelcome(_ welcome: WelcomeMemory) {
        guard welcome != memory.welcome else { return }
        memory.welcome = welcome
        memory.write(to: memoryFile)
    }
}
