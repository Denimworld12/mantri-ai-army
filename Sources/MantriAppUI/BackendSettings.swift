import CourtContract
import SwiftUI

/// The tools the court can run on, their accounts, and which persona runs
/// on which: one court-wide default, and an override for each persona.
struct BackendSettingsView: View {
    @Bindable var model: CourtViewModel
    var done: () -> Void

    private var state: CourtState { model.state }
    /// The personas that run sessions of their own.
    private var members: [PersonaInfo] { state.court.filter { $0.kind != .service } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Tools and Accounts")
                    .font(.title2.weight(.semibold))
                Spacer()
                if state.readiness == .checking {
                    ProgressView().controlSize(.small)
                    Text("Checking…")
                        .foregroundStyle(.secondary)
                }
                Button("Check Again") { model.checkBackendsAgain() }
                    .disabled(state.readiness == .checking)
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    choiceSection
                    ForEach(state.backends) { backend in
                        BackendSection(backend: backend, model: model)
                    }
                    Text(
                        "When a persona moves to another tool or account, its next session starts afresh there and is given a "
                            + "summary of the work so far from the court's records: the goal, what was decided, where things "
                            + "stand and what is left. Reasoning that was never written down as a decision or a result does "
                            + "not carry over."
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(20)
            }
            Divider()
            HStack {
                Spacer()
                DoneButton(done: done)
            }
            .padding(16)
        }
        .frame(width: 640, height: 640)
        .accessibilityIdentifier("backendSettings")
    }

    private var choiceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Who runs on which tool")
                .font(.headline)
            Toggle("When a tool runs out, switch to another one", isOn: switchingBinding)
                .accessibilityIdentifier("toolSwitching")
            Text(
                "When every account of a member's tool is at its limit, or none is signed in, the member goes on on "
                    + "another tool that is signed in and has room: once for each task, and once for MANTRI in each order. "
                    + "The order's activity and its report say so. This spends that tool's allowance."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    Text("Court default")
                    Picker("Court default", selection: defaultBinding) {
                        ForEach(state.backends) { backend in
                            Text(label(for: backend)).tag(backend.id)
                        }
                    }
                    .labelsHidden()
                    .frame(width: Self.pickerWidth)
                    .accessibilityIdentifier("courtDefault")
                }
                ForEach(members) { persona in
                    GridRow {
                        Text(persona.name)
                        Picker(persona.name, selection: overrideBinding(for: persona.id)) {
                            Text("Court default (\(name(of: state.backendChoice.courtDefault)))").tag(BackendID?.none)
                            ForEach(state.backends) { backend in
                                Text(label(for: backend)).tag(BackendID?.some(backend.id))
                            }
                        }
                        .labelsHidden()
                        .frame(width: Self.pickerWidth)
                        .accessibilityIdentifier("backend-\(persona.id.rawValue)")
                    }
                }
            }
        }
    }

    /// Wide enough for a tool's name, its readiness and its version.
    static let pickerWidth: CGFloat = 360

    private var switchingBinding: Binding<Bool> {
        Binding(
            get: { state.backendChoice.switchesTools },
            set: { model.allowToolSwitching($0) })
    }

    private var defaultBinding: Binding<BackendID> {
        Binding(
            get: { state.backendChoice.courtDefault },
            set: { model.chooseBackend($0, for: nil) })
    }

    private func overrideBinding(for persona: PersonaID) -> Binding<BackendID?> {
        Binding(
            get: { state.backendChoice.overrides[persona] },
            set: { model.chooseBackend($0, for: persona) })
    }

    private func name(of id: BackendID) -> String {
        state.backends.first { $0.id == id }?.displayName ?? id.rawValue
    }

    private func label(for backend: BackendStatus) -> String {
        "\(backend.displayName): \(backend.readiness.shortDescription)"
    }
}

/// One tool: whether it is ready, what it can do, and its accounts.
struct BackendSection: View {
    var backend: BackendStatus
    @Bindable var model: CourtViewModel
    @State private var label = ""
    @State private var folder = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(backend.displayName)
                    .font(.headline)
                StatusBadge(
                    text: backend.readiness.shortDescription, tint: backend.readiness.isReady ? .green : .orange,
                    isActive: true)
                Spacer()
            }
            Text(backend.abilities.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let protection = backend.protection {
                // How well it keeps the work in the folder on this computer.
                Text(protection)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let defaultModel = backend.defaultModel {
                Picker("Model", selection: modelBinding) {
                    Text("Default (\(defaultModel))").tag(String?.none)
                    ForEach(modelChoices(besides: defaultModel), id: \.self) { id in
                        Text(id).tag(String?.some(id))
                    }
                }
                .frame(width: BackendSettingsView.pickerWidth)
                .accessibilityIdentifier("model-\(backend.id.rawValue)")
            }
            ForEach(backend.accounts) { account in
                AccountRow(account: account) { model.removeAccount(account.id) }
            }
            DisclosureGroup("Add another \(backend.displayName) account") {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Name, such as Work", text: $label)
                    TextField("Its own configuration folder, such as ~/.\(backend.id.rawValue)-work", text: $folder)
                    if !backend.signInHint.isEmpty {
                        Text("Sign in to it once from the Terminal. For example: \(backend.signInHint.replacingOccurrences(of: "In the Terminal, run: ", with: ""))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Add Account") {
                        model.addAccount(backend: backend.id, label: label, configPath: folder)
                        label = ""
                        folder = ""
                    }
                    .disabled(folder.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .textFieldStyle(.roundedBorder)
                .padding(.top, 6)
            }
            .font(.callout)
        }
        .accessibilityIdentifier("backend-section-\(backend.id.rawValue)")
    }

    private var modelBinding: Binding<String?> {
        Binding(
            get: { backend.chosenModel },
            set: { model.chooseModel($0, for: backend.id) })
    }

    /// The models the account offers, and the one chosen even if it is not listed.
    private func modelChoices(besides defaultModel: String) -> [String] {
        var ids = backend.models.map(\.id)
        if let chosen = backend.chosenModel, !ids.contains(chosen) { ids.insert(chosen, at: 0) }
        return ids
    }
}

struct AccountRow: View {
    var account: AccountStatus
    var remove: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: account.readiness.isReady ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.exclamationmark")
                .foregroundStyle(account.readiness.isReady ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(account.label)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if !account.isOrdinary {
                Button("Remove", action: remove)
                    .buttonStyle(.link)
            }
        }
        .padding(.vertical, 2)
    }

    private var details: String {
        var parts = [account.readiness.shortDescription]
        if let cooling = account.coolingUntil {
            parts.append("at its limit until \(cooling.formatted(date: .omitted, time: .shortened))")
        } else if let room = account.room {
            parts.append("\(Int((room * 100).rounded()))% of its allowance left")
        } else if account.readiness.isReady {
            parts.append("how much use is left is not known yet")
        }
        parts.append(account.configPath ?? "the tool's own sign-in")
        return parts.joined(separator: " · ")
    }
}

extension BackendReadiness {
    /// A few words for a picker or a badge.
    var shortDescription: String {
        switch self {
        case .unknown: "not checked"
        case .checking: "checking"
        case .ready(let version, _): "ready (\(Self.shortVersion(version)))"
        case .notInstalled: "not installed"
        case .notSignedIn: "not signed in"
        case .unusable: "cannot be used"
        case .badProgramSetting: "set path is wrong"
        }
    }

    /// A version as the tool reports it, without the tool's own name that
    /// `claude --version` adds ("2.1.348 (Claude Code)"): the name is
    /// already shown beside it.
    static func shortVersion(_ version: String) -> String {
        let suffix = " (Claude Code)"
        guard version.hasSuffix(suffix), version.count > suffix.count else { return version }
        return String(version.dropLast(suffix.count))
    }
}

extension BackendAbilities {
    /// What the tool can do, in one line.
    var summary: String {
        var parts: [String] = []
        switch steering {
        case .whileWorking: parts.append("takes new instructions while it works")
        case .betweenStretches: parts.append("takes new instructions between stretches of work")
        case .none: parts.append("cannot be sent new instructions")
        }
        switch commandConfinement {
        case .proven: parts.append("commands sandboxed, and the sandbox is confirmed at start")
        case .declared: parts.append("commands sandboxed, unconfirmed")
        case .none: parts.append("no sandbox MANTRI relies on: personas that change files cannot run on it")
        }
        switch editConfinement {
        case .proven: parts.append("file changes kept to the folder by the system")
        case .declared: parts.append("file changes kept to the folder only by the tool's own check, not by the system")
        case .none: parts.append("file changes not kept to the folder")
        }
        if resumes { parts.append("continues earlier conversations") }
        parts.append(streamsReplies ? "replies appear as they are written" : "replies appear only once finished")
        return parts.joined(separator: "; ").prefix(1).uppercased() + parts.joined(separator: "; ").dropFirst() + "."
    }
}
