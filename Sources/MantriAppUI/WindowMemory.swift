import Foundation
import os

/// What the window keeps from one launch to the next: the words the King has
/// typed and not yet given, for each box they were typed in, the size the
/// page is shown at, whether it chimes, what shows under each figure, the
/// keys the King gave its commands, and the key that gives an order.
///
/// It is a small file beside the court's records, so a trial run with a
/// `MANTRI_DATA_DIR` of its own keeps its own. With no file it is kept for as
/// long as the app runs, as in the tests.
struct WindowMemory: Codable, Equatable {
    /// Unsent words by box: `order` is the order box.
    var drafts: [String: String] = [:]
    /// 1 is the page's own size; `PageSize.steps` holds the others.
    var pageSize: Double = 1
    /// Whether the window chimes when something waits on the King, and when work is merged.
    var sounds = true
    /// What each figure in the court has under it.
    var figureLabel = FigureLabel.doing
    /// The keys the King changed, by command: the page's names for both, as
    /// keys.js writes them ("⇧⌘K"); an empty string for a command left with no
    /// key. A command not here has the key it came with.
    var keys: [String: String] = [:]
    /// The key that gives an order from the order box.
    var sendKey = SendKey.returnKey

    init(
        drafts: [String: String] = [:], pageSize: Double = 1, sounds: Bool = true, figureLabel: FigureLabel = .doing,
        keys: [String: String] = [:], sendKey: SendKey = .returnKey
    ) {
        self.drafts = drafts
        self.pageSize = pageSize
        self.sounds = sounds
        self.figureLabel = figureLabel
        self.keys = keys
        self.sendKey = sendKey
    }

    /// A file from a later or earlier app may lack a part, or hold one it
    /// cannot read: what can be read is kept, and the rest starts afresh.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        drafts = (try? values.decodeIfPresent([String: String].self, forKey: .drafts)) ?? [:]
        pageSize = PageSize.nearest(to: (try? values.decodeIfPresent(Double.self, forKey: .pageSize)) ?? 1)
        sounds = (try? values.decodeIfPresent(Bool.self, forKey: .sounds)) ?? true
        figureLabel = (try? values.decodeIfPresent(FigureLabel.self, forKey: .figureLabel)) ?? .doing
        keys = (try? values.decodeIfPresent([String: String].self, forKey: .keys)) ?? [:]
        sendKey = (try? values.decodeIfPresent(SendKey.self, forKey: .sendKey)) ?? .returnKey
    }

    private static let log = Logger(subsystem: "MantriAppUI", category: "WindowMemory")

    /// What `file` holds, or a fresh memory when there is none to read.
    static func read(from file: URL?) -> WindowMemory {
        guard let file, let data = try? Data(contentsOf: file) else { return WindowMemory() }
        do {
            return try JSONDecoder().decode(WindowMemory.self, from: data)
        } catch {
            log.error("The window's memory could not be read, so it starts afresh: \(error)")
            return WindowMemory()
        }
    }

    /// Writes it whole, so a quit in the middle never leaves half a file.
    func write(to file: URL?) {
        guard let file else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            try encoder.encode(self).write(to: file, options: .atomic)
        } catch {
            Self.log.error("The window's memory could not be written: \(error)")
        }
    }
}

/// The sizes the page can be shown at, from 80% to 150% of its own.
enum PageSize {
    static let steps: [Double] = [0.8, 0.9, 1, 1.1, 1.2, 1.3, 1.4, 1.5]

    enum Change: String, Codable, CaseIterable {
        case larger, smaller, actual
    }

    /// The size a change leads to from `size`, or nil if it is as far as it goes.
    static func size(after change: Change, from size: Double) -> Double? {
        let at = steps.firstIndex(of: nearest(to: size)) ?? 2
        switch change {
        case .larger: return at + 1 < steps.count ? steps[at + 1] : nil
        case .smaller: return at > 0 ? steps[at - 1] : nil
        case .actual: return size == 1 ? nil : 1
        }
    }

    /// The step closest to `size`.
    static func nearest(to size: Double) -> Double {
        steps.min { abs($0 - size) < abs($1 - size) } ?? 1
    }

    /// How a size is said: "120%".
    static func words(_ size: Double) -> String { "\(Int((size * 100).rounded()))%" }
}

/// What shows under each figure in the court, below its name. The page draws
/// each one (motion.js); the window keeps the choice.
enum FigureLabel: String, Codable, CaseIterable, Sendable {
    /// What it is doing and for how long, and what it is doing it on: as the court always showed.
    case doing
    /// The tool or model its work runs on.
    case model
    /// Its task's key.
    case key
    /// Its task's title only.
    case title
    /// Nothing: only the name above it.
    case nothing
}

/// The key that gives an order from the order box. The other one makes a new
/// line there; ⌥Return makes a new line with either.
enum SendKey: String, Codable, CaseIterable, Sendable {
    /// Return gives the order, as the box always did.
    case returnKey = "return"
    /// ⌘Return gives it, and Return makes a new line.
    case commandReturn = "command"
}
