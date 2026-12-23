import XCTest
@testable import ReviewDesk

/// El modelo completo con ajustes propios y respuestas simuladas: ni Llavero ni red.
@MainActor
final class ReviewDeskModelTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "ReviewDeskModelTests"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        defaults.set("acme", forKey: SettingsKey.owner)
        defaults.set("project", forKey: SettingsKey.repository)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func model(_ handler: @escaping (StubRequest) -> StubResponse) -> ReviewDeskModel {
        ReviewDeskModel(defaults: defaults, session: StubURLProtocol.session(handler), token: "token-de-prueba")
    }

    private static func onePull(_ request: StubRequest) -> StubResponse {
        request.isOpenPage ? StubGitHub.openPage([StubGitHub.pull(1)], total: 1) : StubGitHub.user
    }

    func testTheShortcutsWorkOnlyWithThePullRequestsInView() async {
        let model = model(Self.onePull)
        model.isWindowOpen = true
        XCTAssertFalse(model.allowsCommands)

        await model.refresh()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertTrue(model.allowsCommands)

        model.isShowingSettings = true
        XCTAssertFalse(model.allowsCommands)

        model.isShowingSettings = false
        model.isWindowOpen = false
        XCTAssertFalse(model.allowsCommands)
    }

    func testTheShortcutsAreDisabledWithoutAConnection() async {
        let model = model { _ in StubResponse(status: 401) }
        model.isWindowOpen = true
        await model.refresh()

        XCTAssertEqual(model.phase, .setup)
        XCTAssertFalse(model.allowsCommands)
    }

    func testTheSectionShortcutsFollowTheSidebarOrder() {
        XCTAssertEqual(ReviewSection.allCases.map(\.shortcut.character), ["1", "2", "3", "4"])
    }
}
