import SwiftUI

/// The window's main actions in the menu bar, each with a shortcut. A command
/// can be used exactly when its button in the window can.
public struct CourtCommands: Commands {
    /// The id the shell gives the one window.
    public static let windowID = "court"

    /// `nil` when the court could not open: every command is then disabled.
    private let model: CourtViewModel?

    public init(model: CourtViewModel?) {
        self.model = model
    }

    public var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            CourtCommandButton("Tools and Accounts…", key: ",", model: model, isEnabled: \.canShowTools) { $0.sheet = .tools }
        }
        CommandGroup(replacing: .newItem) {
            CourtCommandButton("New Order", key: "n", model: model, isEnabled: \.canGoToOrderBox) { $0.goToOrderBox() }
            CourtCommandButton("Stop Order", key: ".", model: model, isEnabled: \.canStopSelectedOrder, showsWindow: false) {
                $0.stopSelectedOrder()
            }
            Divider()
            CourtCommandButton("Choose Folder…", key: "o", model: model, isEnabled: \.canChooseFolder) {
                $0.isChoosingFolder = true
            }
            CourtCommandButton(
                "Kept Folders…", key: "k", modifiers: [.command, .shift], model: model, isEnabled: \.canShowKeptFolders
            ) { $0.sheet = .keptFolders }
        }
    }
}

/// One menu command. A view of its own, so the menu follows the model.
private struct CourtCommandButton: View {
    var title: String
    var key: KeyEquivalent
    var modifiers: EventModifiers
    var model: CourtViewModel?
    var isEnabled: KeyPath<CourtViewModel, Bool>
    /// The command continues in the window, which may be minimized.
    var showsWindow: Bool
    var action: (CourtViewModel) -> Void
    @Environment(\.openWindow) private var openWindow

    init(
        _ title: String, key: KeyEquivalent, modifiers: EventModifiers = .command, model: CourtViewModel?,
        isEnabled: KeyPath<CourtViewModel, Bool>, showsWindow: Bool = true, action: @escaping (CourtViewModel) -> Void
    ) {
        self.title = title
        self.key = key
        self.modifiers = modifiers
        self.model = model
        self.isEnabled = isEnabled
        self.showsWindow = showsWindow
        self.action = action
    }

    var body: some View {
        Button(title) {
            guard let model, model[keyPath: isEnabled] else { return }
            // Brings forward the one window there is; it never makes another.
            if showsWindow { openWindow(id: CourtCommands.windowID) }
            action(model)
        }
        .keyboardShortcut(key, modifiers: modifiers)
        .disabled(model?[keyPath: isEnabled] != true)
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
