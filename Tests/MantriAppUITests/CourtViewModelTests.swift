import CourtContract
import Foundation
import Testing

@testable import MantriAppUI

/// A court that only remembers what it was asked.
private actor RecordingClient: CourtClient {
    private(set) var commands: [CourtCommand] = []

    func send(_ command: CourtCommand) async {
        commands.append(command)
    }

    func events() async -> AsyncStream<CourtEvent> {
        AsyncStream { _ in }
    }

    func commands(after wait: Duration = .milliseconds(100)) async -> [CourtCommand] {
        try? await Task.sleep(for: wait)
        return commands
    }
}

@Suite @MainActor struct CourtViewModelTests {
    @Test func aChosenFolderIsSentToTheCourt() async {
        let client = RecordingClient()
        let model = CourtViewModel(client: client)
        model.folderChoiceEnded(.success(URL(fileURLWithPath: "/some/folder")))
        #expect(await client.commands() == [.chooseWorkspace(path: "/some/folder")])
        #expect(model.state.notices.isEmpty)
    }

    @Test func aFolderDialogFailureIsShownAndNothingIsSent() async {
        let client = RecordingClient()
        let model = CourtViewModel(client: client)
        model.folderChoiceEnded(.failure(CocoaError(.fileReadNoPermission)))

        #expect(model.state.notices.count == 1)
        let notice = model.state.notices.first ?? ""
        #expect(notice.hasPrefix("The folder could not be chosen: "))
        #expect(notice.count > "The folder could not be chosen: ".count, "the reason must be included")
        #expect(await client.commands().isEmpty)

        model.dismissNotice(at: 0)
        #expect(model.state.notices.isEmpty)
    }
}
