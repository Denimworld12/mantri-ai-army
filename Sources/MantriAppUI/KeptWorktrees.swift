import AppKit
import CourtContract
import SwiftUI

/// The task folders kept aside because their work was not brought in, each
/// with a way to look at it in Finder and a way to remove it.
struct KeptWorktreeList: View {
    var state: CourtState
    var remove: (String) -> Void
    var done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Kept task folders")
                .font(.headline)
            Text(
                "The work of a task that was stopped, failed, could not be merged into your folder, or wrote inside another repository is kept in its own folder and on its own branch. Removing one deletes both."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if state.keptWorktrees.isEmpty {
                Text("No task folders are kept.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                List(state.keptWorktrees.reversed()) { kept in
                    KeptWorktreeRow(kept: kept, name: state.name(kept.persona)) { remove(kept.delegationID) }
                }
                .listStyle(.inset)
                .frame(minHeight: 220)
            }
            HStack {
                Spacer()
                Button("Done", action: done)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 560)
        .accessibilityIdentifier("keptWorktrees")
    }
}

struct KeptWorktreeRow: View {
    var kept: KeptWorktree
    var name: String
    var remove: () -> Void
    @State private var confirmsRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(name)
                    .font(.body.weight(.semibold))
                Text(kept.summary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                StatusBadge(text: kept.status.label, tint: kept.status.tint)
            }
            Text(kept.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
                .textSelection(.enabled)
            HStack {
                Text("Branch \(kept.branch)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Spacer()
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: kept.path)])
                }
                .controlSize(.small)
                Button("Remove…", role: .destructive) { confirmsRemoval = true }
                    .controlSize(.small)
                    .accessibilityIdentifier("removeKept")
            }
        }
        .padding(.vertical, 4)
        .confirmationDialog("Remove this task folder?", isPresented: $confirmsRemoval) {
            Button("Remove", role: .destructive, action: remove)
        } message: {
            Text("The folder and the branch \(kept.branch) are deleted. Work on them that was never brought in is lost.")
        }
    }
}
