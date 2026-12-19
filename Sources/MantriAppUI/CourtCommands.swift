import SwiftUI

/// What the menu bar's own commands do. The raw values are the names the new
/// window's page knows them by.
enum MenuCommand: String, Codable, CaseIterable {
    case tools, newOrder, orderBox, stopOrder, chooseFolder, keptFolders, findPastWork
    /// Shows or hides the King's own terminal under the court. The new window only.
    case terminal
    /// The command search (⌘K). Only the app's window has it.
    case commandSearch
    /// The court tour, again, from the Help menu. Only the app's window has it.
    case tour
    /// The note of what changed in this version, again, from the Help menu. Only the app's window has it.
    case whatChanged

    /// The keys it came with, written as the page writes them (`KEY_COMMANDS` in keys.js).
    var defaultKeys: String {
        switch self {
        case .tools: "⌘,"
        case .newOrder: "⌘N"
        case .orderBox: "⌘L"
        case .stopOrder: "⌘."
        case .chooseFolder: "⌘O"
        case .keptFolders: "⇧⌘K"
        case .findPastWork: "⇧⌘F"
        case .terminal: "⌃`"
        case .commandSearch: "⌘K"
        case .tour, .whatChanged: ""
        }
    }

    /// Goes on in the window, and while the window is not up it brings it up.
    var bringsUpTheWindow: Bool {
        [.newOrder, .orderBox, .chooseFolder].contains(self)
    }
}

/// Keys written as a menu on the Mac writes them, and as the page does: ⌃⌥⇧⌘
/// in that order, then the key itself ("⇧⌘K", "F6", "⌃`", "⌘↩").
enum WrittenKeys {
    private static let modifiers: [Character: EventModifiers] = ["⌃": .control, "⌥": .option, "⇧": .shift, "⌘": .command]
    private static let named: [String: KeyEquivalent] = [
        "↩": .return, "Space": .space, "⌫": .delete, "↑": .upArrow, "↓": .downArrow, "←": .leftArrow, "→": .rightArrow,
    ]

    /// The shortcut the keys make, or nil for none: an empty string, or keys it cannot read.
    static func shortcut(_ text: String) -> KeyboardShortcut? {
        let mods = text.prefix { modifiers[$0] != nil }
        let key = String(text.dropFirst(mods.count))
        let flags = mods.reduce(into: EventModifiers()) { $0.insert(modifiers[$1]!) }
        if let equivalent = named[key] { return KeyboardShortcut(equivalent, modifiers: flags) }
        if key.count == 1, let character = key.lowercased().first { return KeyboardShortcut(KeyEquivalent(character), modifiers: flags) }
        // F1 to F19, which the Mac gives characters of their own.
        if key.first == "F", let number = Int(key.dropFirst()), (1...19).contains(number),
            let scalar = Unicode.Scalar(UInt32(0xF704 + number - 1))
        {
            return KeyboardShortcut(KeyEquivalent(Character(scalar)), modifiers: flags)
        }
        return nil
    }
}

extension WebCourt {
    /// The shortcut a menu command has now: the King's, from Settings > Keyboard, or the one it came with.
    func shortcut(for command: MenuCommand) -> KeyboardShortcut? {
        WrittenKeys.shortcut(keys[command.rawValue] ?? command.defaultKeys)
    }
}

/// The window the menu bar's commands go to.
@MainActor
protocol CourtMenuTarget {
    /// The window is up, on the screen or in the Dock.
    var isOnShow: Bool { get }
    func canDo(_ command: MenuCommand) -> Bool
    func perform(_ command: MenuCommand)
    /// Whether the command is in the menu bar at all: one for a feature still to come is left out.
    func isShown(_ command: MenuCommand) -> Bool
    /// Puts an order on show, as a click on its notification asks.
    func showOrder(_ orderID: String)
}

extension CourtViewModel: CourtMenuTarget {
    func canDo(_ command: MenuCommand) -> Bool {
        switch command {
        case .tools: canShowTools
        case .newOrder, .orderBox: canGoToOrderBox
        case .stopOrder: canStopSelectedOrder
        case .chooseFolder: canChooseFolder
        case .keptFolders: canShowKeptFolders
        case .terminal: false
        // Only the app's window can look through past work.
        case .findPastWork: false
        case .commandSearch: false
        case .tour, .whatChanged: false
        }
    }

    func isShown(_ command: MenuCommand) -> Bool { true }

    func perform(_ command: MenuCommand) {
        guard canDo(command) else { return }
        switch command {
        case .tools: sheet = .tools
        case .newOrder, .orderBox: goToOrderBox()
        case .stopOrder: stopSelectedOrder()
        case .chooseFolder: isChoosingFolder = true
        case .keptFolders: sheet = .keptFolders
        case .terminal: break
        case .findPastWork: break
        case .commandSearch: break
        case .tour, .whatChanged: break
        }
    }

    /// Selects the order. A sheet stays open over it, with what is typed there.
    func showOrder(_ orderID: String) {
        guard state.records.contains(where: { $0.id == orderID }) else { return }
        selectedOrderID = orderID
    }
}

/// The window's main actions in the menu bar, each with a shortcut. A command
/// can be used exactly when its button in the window can.
public struct CourtCommands: Commands {
    /// The id the shell gives the one window.
    public static let windowID = "court"

    /// `nil` when the court could not open: every command is then disabled.
    private let target: (any CourtMenuTarget)?
    /// The page whose size the View menu changes; the fallback window has none.
    private let page: WebCourt?
    /// Where the keys the King gave the commands are kept. The fallback window uses them too.
    private let keys: WebCourt?
    @Binding private var usesFallbackWindow: Bool

    /// For the window on show: `WebCourtWindow`, or `CourtWindow` when the fallback is turned on.
    public init(model: CourtViewModel?, webCourt: WebCourt?, usesFallbackWindow: Binding<Bool>) {
        target = Self.target(model: model, webCourt: webCourt, usesFallbackWindow: usesFallbackWindow.wrappedValue)
        page = usesFallbackWindow.wrappedValue ? nil : webCourt
        keys = webCourt
        _usesFallbackWindow = usesFallbackWindow
    }

    private static func target(model: CourtViewModel?, webCourt: WebCourt?, usesFallbackWindow: Bool) -> (any CourtMenuTarget)? {
        usesFallbackWindow ? model : webCourt
    }

    /// Puts an order on show in the window on show, as a click on its notification asks.
    public static func showOrder(_ orderID: String, model: CourtViewModel?, webCourt: WebCourt?, usesFallbackWindow: Bool) {
        target(model: model, webCourt: webCourt, usesFallbackWindow: usesFallbackWindow)?.showOrder(orderID)
    }

    /// Whether a menu command can be used: whenever its button in the window
    /// can, and New Order, Go to Order Box and Choose Folder also while the
    /// window is not up, to bring it up.
    static func isEnabled(_ command: MenuCommand, target: (any CourtMenuTarget)?) -> Bool {
        guard let target else { return false }
        return target.canDo(command) || (command.bringsUpTheWindow && !target.isOnShow)
    }

    /// Whether the View menu has the way to the fallback window: only while it is on.
    static func showsFallbackToggle(usesFallbackWindow: Bool) -> Bool {
        usesFallbackWindow
    }

    public var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            CourtCommandButton("Tools and Accounts…", .tools, target: target, keys: keys)
        }
        CommandGroup(replacing: .newItem) {
            CourtCommandButton("New Order", .newOrder, target: target, keys: keys)
            CourtCommandButton("Go to Order Box", .orderBox, target: target, keys: keys)
            CourtCommandButton("Stop Order", .stopOrder, target: target, keys: keys, showsWindow: false)
            Divider()
            CourtCommandButton("Choose Folder…", .chooseFolder, target: target, keys: keys)
            CourtCommandButton("Kept Folders…", .keptFolders, target: target, keys: keys)
        }
        CommandGroup(after: .textEditing) {
            CourtCommandButton("Find Past Work…", .findPastWork, target: target, keys: keys)
        }
        CommandGroup(before: .toolbar) {
            PageSizeCommands(page: page)
        }
        CommandGroup(after: .toolbar) {
            CourtCommandButton("Terminal", .terminal, target: target, keys: keys)
            CourtCommandButton("Find a Command…", .commandSearch, target: target, keys: keys)
            // The fallback window is hidden: it is turned on with
            // `defaults write com.mantri.ai-army usesFallbackWindow -bool true`,
            // or from the screen shown when the page cannot open. While it is
            // on, this is the way back to the app's window.
            if Self.showsFallbackToggle(usesFallbackWindow: usesFallbackWindow) {
                Toggle("Fallback Window", isOn: $usesFallbackWindow)
                    .disabled(target == nil)
            }
        }
        CommandGroup(replacing: .help) {
            CourtCommandButton("Court Tour", .tour, target: target, keys: keys)
            CourtCommandButton("What Changed", .whatChanged, target: target, keys: keys)
        }
        CommandGroup(before: .windowList) {
            WindowButton()
            Divider()
        }
    }
}

/// Window > MANTRI AI Army: brings the window up, whatever is on show, even
/// when the court could not open.
private struct WindowButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("MANTRI AI Army") { openWindow(id: CourtCommands.windowID) }
    }
}

/// One menu command, on the keys the King gave it. A view of its own, so the
/// menu follows the window and the keys.
private struct CourtCommandButton: View {
    var title: String
    var command: MenuCommand
    var target: (any CourtMenuTarget)?
    /// Where the King's keys are kept; with none, each command has the key it came with.
    var keys: WebCourt?
    /// The command continues in the window, which may be minimized.
    var showsWindow: Bool
    @Environment(\.openWindow) private var openWindow

    init(_ title: String, _ command: MenuCommand, target: (any CourtMenuTarget)?, keys: WebCourt?, showsWindow: Bool = true) {
        self.title = title
        self.command = command
        self.target = target
        self.keys = keys
        self.showsWindow = showsWindow
    }

    private var isEnabled: Bool { CourtCommands.isEnabled(command, target: target) }
    /// A command the King left with no key has none in the menu either.
    private var shortcut: KeyboardShortcut? {
        guard let keys else { return WrittenKeys.shortcut(command.defaultKeys) }
        return keys.shortcut(for: command)
    }

    var body: some View {
        if target?.isShown(command) ?? true { button }
    }

    private var button: some View {
        Button(title) {
            guard isEnabled else { return }
            // Brings forward the one window there is; it never makes another.
            // A window that was not up has its page still to load: the command
            // waits for the King to ask again, in the window.
            if showsWindow { openWindow(id: CourtCommands.windowID) }
            target?.perform(command)
        }
        .keyboardShortcut(shortcut)
        .disabled(!isEnabled)
    }
}

/// Closes a sheet, by Return or Escape.
struct DoneButton: View {
    var done: () -> Void

    var body: some View {
        Button("Done", action: done)
            .keyboardShortcut(.defaultAction)
            .background {
                // A button takes one shortcut, so Escape has one of its own.
                Button("", action: done)
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
    }
}
