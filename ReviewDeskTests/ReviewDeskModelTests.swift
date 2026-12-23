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

    func testTheSidebarCountsIgnoreTheFilters() async {
        let mine: [String: Any] = ["author": ["login": "yo", "__typename": "User"]]
        let commented: [String: Any] = ["comments": StubGitHub.connection([
            ["author": ["login": "yo", "__typename": "User"], "url": "https://github.com/acme/project/pull/3",
             "createdAt": StubGitHub.date(1)]
        ])]
        let model = model { request in
            guard request.isOpenPage else { return StubGitHub.user }
            return StubGitHub.openPage([
                StubGitHub.pull(1), StubGitHub.pull(2), StubGitHub.pull(3, extra: commented),
                StubGitHub.pull(4, extra: mine), StubGitHub.pull(5, extra: mine), StubGitHub.pull(6, extra: mine),
                StubGitHub.pull(7, extra: ["isDraft": true])
            ], total: 7)
        }
        XCTAssertEqual(model.count(in: .candidates), 0)

        await model.refresh()
        model.candidateFilter.titlePrefix = "no existe"

        XCTAssertTrue(model.items(for: .candidates).isEmpty)
        XCTAssertEqual(model.count(in: .candidates), 2)
        XCTAssertEqual(model.count(in: .commented), 1)
        XCTAssertEqual(model.count(in: .mine), 3)
        XCTAssertNil(model.count(in: .approved))
    }

    func testTheSectionShortcutsFollowTheSidebarOrder() {
        XCTAssertEqual(ReviewSection.allCases.map(\.shortcut.character), ["1", "2", "3", "4"])
    }
}
