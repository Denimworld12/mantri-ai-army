import CourtContract
import SwiftUI

/// The five members of the court, each with what it is doing right now.
struct CourtPanel: View {
    var state: CourtState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("The Court")
                .font(.headline)
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 8)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(state.court) { persona in
                        PersonaRow(
                            info: persona, state: state.personas[persona.id],
                            tool: persona.kind == .service ? nil : state.toolName(for: persona.id))
                        Divider().padding(.leading, 16)
                    }
                }
            }
            Divider()
            ClaudeFooter(readiness: state.lastKnownReadiness)
        }
        .background(.background.secondary)
        .accessibilityIdentifier("courtPanel")
    }
}

struct PersonaRow: View {
    var info: PersonaInfo
    var state: PersonaState?
    /// The tool the persona's sessions run on. `nil` for services.
    var tool: String? = nil

    private var status: PersonaStatus { state?.status ?? .idle }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(info.name)
                    .font(.body.weight(.semibold))
                Spacer()
                StatusBadge(text: status.label, tint: status.tint, isActive: status != .idle)
            }
            Text(tool.map { "\(info.title) · on \($0)" } ?? info.title)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let state, !state.detail.isEmpty {
                Text(state.detail)
                    .font(.callout)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let state, status != .idle {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("for \(Duration.seconds(max(0, context.date.timeIntervalSince(state.since))).formatted(.units(allowed: [.minutes, .seconds], width: .narrow)))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("persona-\(info.id.rawValue)")
    }
}

struct ClaudeFooter: View {
    var readiness: BackendReadiness

    var body: some View {
        if case .ready(let version, _) = readiness {
            Text(version)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A small pill that says a status in words, with colour as a second cue only.
struct StatusBadge: View {
    var text: String
    var tint: Color
    var isActive = true

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(isActive ? tint : .secondary)
            .background((isActive ? tint : Color.secondary).opacity(0.14), in: Capsule())
    }
}

extension PersonaStatus {
    var label: String {
        switch self {
        case .idle: "Idle"
        case .working: "Working"
        case .waiting: "Waiting"
        case .flagged: "Flagged"
        }
    }

    var tint: Color {
        switch self {
        case .idle: .secondary
        case .working: .green
        case .waiting: .blue
        case .flagged: .orange
        }
    }
}

extension OrderStatus {
    var label: String {
        switch self {
        case .running: "Running"
        case .reported: "Reported"
        case .stopped: "Stopped"
        case .failed: "Failed"
        case .setAside: "Set aside"
        }
    }

    var tint: Color {
        switch self {
        case .running: .green
        case .reported: .blue
        case .stopped: .secondary
        case .failed: .red
        case .setAside: .secondary
        }
    }
}

extension DelegationStatus {
    var label: String {
        switch self {
        case .running: "Working"
        case .completed: "Done"
        case .failed: "Failed"
        case .stopped: "Stopped"
        case .waiting: "Waiting to start"
        }
    }

    var tint: Color {
        switch self {
        case .running: .green
        case .completed: .blue
        case .failed: .red
        case .stopped: .secondary
        case .waiting: .secondary
        }
    }
}
