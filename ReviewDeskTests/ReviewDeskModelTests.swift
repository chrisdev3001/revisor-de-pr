import XCTest
@testable import ReviewDesk

/// El modelo completo con ajustes propios y respuestas simuladas: ni Llavero ni red.
@MainActor
final class ReviewDeskModelTests: XCTestCase {
    private var defaults: UserDefaults!
    /// Distinto en cada test: dos ejecuciones a la vez no se pisan los ajustes.
    private let suite = "ReviewDeskModelTests-\(UUID().uuidString)"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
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

    // MARK: Filtros guardados

    /// Otro arranque de la app con los mismos ajustes.
    private func relaunched() -> ReviewDeskModel { model(Self.onePull) }

    func testEveryTabRemembersItsFiltersAndOrder() async {
        let first = model(Self.onePull)
        first.candidateFilter.sortOrder = .recommended
        first.candidateFilter.titlePrefix = "[PROJ-"
        first.commentedFilter.prioritizeMyTurn = true
        first.commentedFilter.author = "ana"
        first.mineFilter.milestone = .titled("v2")
        first.mineFilter.draftFilter = .draftOnly
        first.approvedFilter.sortOrder = .approvedOldestFirst
        first.mergedBase = "release/2.0"
        first.mergedAuthor = .login("ana")

        let second = relaunched()

        XCTAssertEqual(second.candidateFilter, first.candidateFilter)
        XCTAssertEqual(second.commentedFilter, first.commentedFilter)
        XCTAssertEqual(second.mineFilter, first.mineFilter)
        XCTAssertEqual(second.approvedFilter, first.approvedFilter)
        XCTAssertEqual(second.mergedBase, "release/2.0")
        XCTAssertEqual(second.mergedAuthor, .login("ana"))
        XCTAssertNotEqual(second.mineFilter, .mineDefault)

        // Cargar el mismo repositorio no los borra.
        second.commentedFilter.author = nil
        second.mineFilter.milestone = .none
        await second.refresh()
        XCTAssertEqual(second.candidateFilter.titlePrefix, "[PROJ-")
        XCTAssertEqual(second.mineFilter.milestone, .none)
        XCTAssertEqual(second.mergedBase, "release/2.0")
    }

    func testEachFilterIsSavedAsSoonAsItChanges() throws {
        let model = model(Self.onePull)
        let key = try ConnectionSettings.load(from: defaults).key
        func saved() -> SavedFilters { SavedFilters.load(for: key, from: defaults) }

        model.mineFilter.titlePrefix = "a"
        XCTAssertEqual(saved().mine.titlePrefix, "a")
        model.commentedFilter.titlePrefix = "b"
        XCTAssertEqual(saved().commented.titlePrefix, "b")
        model.candidateFilter.titlePrefix = "c"
        XCTAssertEqual(saved().candidates.titlePrefix, "c")
        model.approvedFilter.titlePrefix = "d"
        XCTAssertEqual(saved().approved.titlePrefix, "d")
        model.mergedBase = "release/2.0"
        XCTAssertEqual(saved().mergedBase, "release/2.0")
        model.mergedAuthor = .all
        XCTAssertEqual(saved().mergedAuthor, .all)
    }

    func testChangingTheRepositoryResetsTheFilters() async {
        let model = model(Self.onePull)
        await model.refresh()
        model.candidateFilter.titlePrefix = "algo"
        model.mergedAuthor = .all

        defaults.set("other", forKey: SettingsKey.repository)
        await model.refresh()

        XCTAssertEqual(model.candidateFilter, CandidateFilter())
        XCTAssertEqual(model.mergedAuthor, .currentUser)
        // Lo guardado ya es del repositorio nuevo.
        defaults.set("project", forKey: SettingsKey.repository)
        XCTAssertEqual(relaunched().candidateFilter, CandidateFilter())
    }

    func testTheFiltersOfAnotherRepositoryAreIgnoredAtLaunch() {
        model(Self.onePull).candidateFilter.titlePrefix = "algo"
        defaults.set("other", forKey: SettingsKey.repository)

        XCTAssertEqual(relaunched().candidateFilter, CandidateFilter())
    }

    func testInvalidSavedFiltersFallBackToTheDefaults() throws {
        let key = try ConnectionSettings.load(from: defaults).key
        for invalid in ["", "no es JSON", "{}", #"{"repository":"\#(key)","mine":3}"#] {
            defaults.set(Data(invalid.utf8), forKey: SettingsKey.savedFilters)
            XCTAssertEqual(SavedFilters.load(for: key, from: defaults), SavedFilters(repository: key), invalid)
        }
        defaults.set("texto en vez de datos", forKey: SettingsKey.savedFilters)
        XCTAssertEqual(SavedFilters.load(for: key, from: defaults), SavedFilters(repository: key))
    }

    func testASavedOrderThatTheTabDoesNotOfferIsReplaced() {
        var saved = SavedFilters(repository: "r")
        saved.mine.sortOrder = .recommended
        saved.commented.sortOrder = .approvedNewestFirst
        saved.candidates.sortOrder = .approvedNewestFirst
        saved.approved.sortOrder = .recommended
        saved.candidates.author = "ana"
        saved.save(to: defaults)

        var expected = SavedFilters(repository: "r")
        expected.candidates.author = "ana"
        XCTAssertEqual(SavedFilters.load(for: "r", from: defaults), expected)
    }

    func testTheSectionShortcutsFollowTheSidebarOrder() {
        XCTAssertEqual(ReviewSection.allCases.map(\.shortcut.character), ["1", "2", "3", "4"])
    }
}
