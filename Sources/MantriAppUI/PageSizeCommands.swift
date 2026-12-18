import SwiftUI

/// The View menu's page sizes: Actual Size, Zoom In and Zoom Out. Each can be
/// used while the page is not already at that size or as far as it goes.
struct PageSizeCommands: View {
    var page: WebCourt?

    var body: some View {
        item("Actual Size", key: "0", .actual)
        // ⌘= does the same, from the page, for a keyboard where + needs Shift.
        item("Zoom In", key: "+", .larger)
        item("Zoom Out", key: "-", .smaller)
        Divider()
    }

    private func item(_ title: String, key: KeyEquivalent, _ change: PageSize.Change) -> some View {
        Button(title) { page?.changePageSize(change) }
            .keyboardShortcut(key, modifiers: .command)
            .disabled(page?.canChangePageSize(change) != true)
    }
}
