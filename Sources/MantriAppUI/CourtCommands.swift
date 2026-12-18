import SwiftUI

/// What the menu bar's own commands do. The raw values are the names the new
/// window's page knows them by.
enum MenuCommand: String, Codable, CaseIterable {
    case tools, newOrder, orderBox, stopOrder, chooseFolder, keptFolders, findPastWork
    /// Shows or hides the King's own terminal under the court. The new window only.
    case terminal
    /// The command search (⌘K). Only the app's window has it.
    case commandSearch
}

/// The window the menu bar's commands go to.
@MainActor
protocol CourtMenuTarget {
    func canDo(_ command: MenuCommand) -> Bool
    func perform(_ command: MenuCommand)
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
        }
    }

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
    @Binding private var usesFallbackWindow: Bool

    /// For the window on show: `WebCourtWindow`, or `CourtWindow` when the fallback is turned on.
    public init(model: CourtViewModel?, webCourt: WebCourt?, usesFallbackWindow: Binding<Bool>) {
        target = Self.target(model: model, webCourt: webCourt, usesFallbackWindow: usesFallbackWindow.wrappedValue)
        page = usesFallbackWindow.wrappedValue ? nil : webCourt
        _usesFallbackWindow = usesFallbackWindow
    }

    private static func target(model: CourtViewModel?, webCourt: WebCourt?, usesFallbackWindow: Bool) -> (any CourtMenuTarget)? {
        usesFallbackWindow ? model : webCourt
    }

    /// Puts an order on show in the window on show, as a click on its notification asks.
    public static func showOrder(_ orderID: String, model: CourtViewModel?, webCourt: WebCourt?, usesFallbackWindow: Bool) {
        target(model: model, webCourt: webCourt, usesFallbackWindow: usesFallbackWindow)?.showOrder(orderID)
    }

    /// Whether the View menu has the way to the fallback window: only while it is on.
    static func showsFallbackToggle(usesFallbackWindow: Bool) -> Bool {
        usesFallbackWindow
    }

    public var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            CourtCommandButton("Tools and Accounts…", key: ",", .tools, target: target)
        }
        CommandGroup(replacing: .newItem) {
            CourtCommandButton("New Order", key: "n", .newOrder, target: target)
            CourtCommandButton("Go to Order Box", key: "l", .orderBox, target: target)
            CourtCommandButton("Stop Order", key: ".", .stopOrder, target: target, showsWindow: false)
            Divider()
            CourtCommandButton("Choose Folder…", key: "o", .chooseFolder, target: target)
            CourtCommandButton("Kept Folders…", key: "k", modifiers: [.command, .shift], .keptFolders, target: target)
        }
        CommandGroup(after: .textEditing) {
            CourtCommandButton("Find Past Work…", key: "f", modifiers: [.command, .shift], .findPastWork, target: target)
        }
        CommandGroup(before: .toolbar) {
            PageSizeCommands(page: page)
        }
        CommandGroup(after: .toolbar) {
            CourtCommandButton("Terminal", key: "`", modifiers: .control, .terminal, target: target)
            CourtCommandButton("Find a Command…", key: "k", .commandSearch, target: target)
            // The fallback window is hidden: it is turned on with
            // `defaults write com.mantri.ai-army usesFallbackWindow -bool true`,
            // or from the screen shown when the page cannot open. While it is
            // on, this is the way back to the app's window.
            if Self.showsFallbackToggle(usesFallbackWindow: usesFallbackWindow) {
                Toggle("Fallback Window", isOn: $usesFallbackWindow)
                    .disabled(target == nil)
            }
        }
    }
}

/// One menu command. A view of its own, so the menu follows the window.
private struct CourtCommandButton: View {
    var title: String
    var key: KeyEquivalent
    var modifiers: EventModifiers
    var command: MenuCommand
    var target: (any CourtMenuTarget)?
    /// The command continues in the window, which may be minimized.
    var showsWindow: Bool
    @Environment(\.openWindow) private var openWindow

    init(
        _ title: String, key: KeyEquivalent, modifiers: EventModifiers = .command, _ command: MenuCommand,
        target: (any CourtMenuTarget)?, showsWindow: Bool = true
    ) {
        self.title = title
        self.key = key
        self.modifiers = modifiers
        self.command = command
        self.target = target
        self.showsWindow = showsWindow
    }

    private var isEnabled: Bool { target?.canDo(command) == true }

    var body: some View {
        Button(title) {
            guard isEnabled else { return }
            // Brings forward the one window there is; it never makes another.
            if showsWindow { openWindow(id: CourtCommands.windowID) }
            target?.perform(command)
        }
        .keyboardShortcut(key, modifiers: modifiers)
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
