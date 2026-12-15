import CourtContract
import SwiftUI

/// The one window: the court on the left, reports in the middle, the
/// selected order on the right, and the order box along the bottom.
public struct CourtWindow: View {
    @Bindable private var model: CourtViewModel

    public init(model: CourtViewModel) {
        self.model = model
    }

    public var body: some View {
        Group {
            if !model.state.isLoaded {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.state.readiness.isReady {
                court
            } else {
                SetupView(model: model)
            }
        }
        .frame(minWidth: 980, minHeight: 620)
        .task { model.start() }
    }

    private var court: some View {
        HStack(spacing: 0) {
            CourtPanel(state: model.state)
                .frame(width: 270)
            Divider()
            VStack(spacing: 0) {
                WorkspaceBar(
                    model: model, chose: { model.folderChoiceEnded($0) },
                    removeKept: { model.removeKeptWorktree($0) })
                Divider()
                NoticeList(notices: model.state.notices) { model.dismissNotice(at: $0) }
                HStack(spacing: 0) {
                    ReportList(state: model.state, selection: $model.selectedOrderID)
                        .frame(width: 300)
                    Divider()
                    OrderDetail(
                        state: model.state, stop: { model.stopOrder($0) }, stopTask: { model.stopTask($0) },
                        delete: { model.deleteOrder($0) })
                }
                Divider()
                OrderBox(model: model)
            }
        }
    }
}

/// Shown instead of the court until the tool MANTRI runs on is installed
/// and signed in. Lists every tool, so the King can run the court on
/// another one that is ready.
struct SetupView: View {
    @Bindable var model: CourtViewModel
    @State private var showsSettings = false

    private var readiness: BackendReadiness { model.state.readiness }
    private var tool: BackendStatus? { model.state.backend(for: .mantri) }
    private var toolName: String { model.state.toolName(for: .mantri) }
    private var program: String { tool?.id.rawValue ?? "claude" }
    private func checkAgain() { model.checkBackendsAgain() }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.title2.weight(.semibold))
            Text(explanation)
                .fixedSize(horizontal: false, vertical: true)
            if !steps.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(index + 1).")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Text(step)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            HStack {
                Button("Check again", action: checkAgain)
                    .keyboardShortcut(.defaultAction)
                    .disabled(readiness == .checking)
                Button("Tools and Accounts…") { showsSettings = true }
                    .accessibilityIdentifier("toolsAndAccounts")
                if readiness == .checking {
                    ProgressView().controlSize(.small)
                }
            }
            let others = model.state.backends.filter { $0.readiness.isReady && $0.id != tool?.id }
            if !others.isEmpty, readiness != .checking {
                Divider()
                Text("Or run the court on a tool that is ready:")
                    .foregroundStyle(.secondary)
                HStack {
                    ForEach(others) { other in
                        Button("Use \(other.displayName)") { model.chooseBackend(other.id, for: nil) }
                    }
                }
            }
        }
        .sheet(isPresented: $showsSettings) {
            BackendSettingsView(model: model) { showsSettings = false }
        }
        .frame(maxWidth: 520, alignment: .leading)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("setup")
    }

    private var title: String {
        switch readiness {
        case .unknown, .checking: "Looking for \(toolName)…"
        case .notInstalled: "\(toolName) is not installed"
        case .notSignedIn: "\(toolName) is not signed in"
        case .unusable: "\(toolName) could not be used"
        case .ready: "\(toolName) is ready"
        }
    }

    private var explanation: String {
        switch readiness {
        case .unknown, .checking:
            "The court works through the \(toolName) program on this Mac."
        case .notInstalled:
            program == "codex"
                ? "\(toolName) is set to run the court, through Codex, OpenAI's command-line program, using your own account. It was not found on this Mac."
                : "The court works through Claude Code, Anthropic's command-line program, using your own account. It was not found on this Mac."
        case .notSignedIn(let version, let path):
            "\(toolName) \(version) was found at \(path), but nobody is signed in. The court uses your sign-in; this app never sees it."
        case .unusable(let reason):
            reason
        case .ready:
            ""
        }
    }

    private var steps: [LocalizedStringKey] {
        switch readiness {
        case .notInstalled where program == "codex":
            [
                "Open the Terminal app.",
                "Install Codex by running: `brew install codex`",
                "Sign in by running `codex login` and following what it asks.",
                "Come back here and choose Check again.",
            ]
        case .notInstalled:
            [
                "Open the Terminal app.",
                "Install Claude Code by running: `curl -fsSL https://claude.ai/install.sh | bash`",
                "Sign in by running `claude` and following what it asks.",
                "Come back here and choose Check again.",
            ]
        case .notSignedIn where program == "codex":
            [
                "Open the Terminal app.",
                "Run `codex login` and follow what it asks.",
                "Come back here and choose Check again.",
            ]
        case .notSignedIn:
            [
                "Open the Terminal app.",
                "Run `claude auth login` and follow what it asks.",
                "Come back here and choose Check again.",
            ]
        case .unusable:
            [
                "Open the Terminal app and run `\(program) --version` to see what is wrong.",
                "Once it answers, come back here and choose Check again.",
            ]
        case .unknown, .checking, .ready:
            []
        }
    }
}

/// The working folder and the button that changes it.
struct WorkspaceBar: View {
    @Bindable var model: CourtViewModel
    private var state: CourtState { model.state }
    /// Gets the folder dialog's outcome, a failure included, so it can be shown.
    var chose: (Result<URL, any Error>) -> Void
    /// Removes the kept task folder of the task with this id.
    var removeKept: (String) -> Void = { _ in }
    @State private var isChoosing = false
    @State private var showsKept = false
    @State private var showsSettings = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Working folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(state.workspacePath ?? "None chosen")
                    .lineLimit(1)
                    .truncationMode(.head)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("workspacePath")
            }
            Spacer()
            Button("Tools and Accounts…") { showsSettings = true }
                .accessibilityIdentifier("toolsAndAccounts")
            if !state.keptWorktrees.isEmpty {
                Button("Kept Folders (\(state.keptWorktrees.count))") { showsKept = true }
                    .accessibilityIdentifier("keptFolders")
            }
            Button(state.workspacePath == nil ? "Choose Folder…" : "Change…") { isChoosing = true }
                .disabled(!state.runningOrderIDs.isEmpty)
                .accessibilityIdentifier("chooseFolder")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder], onCompletion: chose)
        .sheet(isPresented: $showsKept) {
            KeptWorktreeList(state: state, remove: removeKept) { showsKept = false }
        }
        .sheet(isPresented: $showsSettings) {
            BackendSettingsView(model: model) { showsSettings = false }
        }
    }
}

/// Things the King should be told that belong to no order.
struct NoticeList: View {
    var notices: [String]
    var dismiss: (Int) -> Void

    var body: some View {
        if !notices.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(notices.enumerated()), id: \.offset) { index, notice in
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: "exclamationmark.circle")
                        Text(notice)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Dismiss") { dismiss(index) }
                            .buttonStyle(.link)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                Divider()
            }
            .background(.yellow.opacity(0.12))
            .accessibilityIdentifier("notices")
        }
    }
}

/// Where the King gives an order.
struct OrderBox: View {
    @Bindable var model: CourtViewModel
    @FocusState private var isFocused: Bool

    var body: some View {
        // A resting account frees up by the clock, with no event to say so.
        TimelineView(.everyMinute) { _ in content }
            .onAppear { isFocused = true }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Your order for \(model.state.name(.mantri))", text: $model.draftOrder, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...6)
                    .focused($isFocused)
                    .onSubmit { model.issueOrder() }
                    .accessibilityIdentifier("orderBox")
                Button("Give Order") { model.issueOrder() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                    .accessibilityIdentifier("giveOrder")
            }
            if let blocker = model.state.orderBlocker {
                Text(blocker)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
    }

    private var canSend: Bool {
        model.state.orderBlocker == nil
            && !model.draftOrder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
