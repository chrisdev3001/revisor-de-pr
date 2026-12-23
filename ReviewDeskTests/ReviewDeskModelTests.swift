import XCTest
@testable import ReviewDesk

/// El modelo completo con ajustes propios y respuestas simuladas: ni Llavero ni red.
@MainActor
final class ReviewDeskModelTests: XCTestCase {
    private var defaults: UserDefaults!
    /// Fijo: con un nombre distinto cada vez, macOS deja un archivo de preferencias por test.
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

    // MARK: Selector de repositorio

    private static let other = RepositoryName(owner: "acme", name: "other")
    private static let project = RepositoryName(owner: "acme", name: "project")

    /// «project» tiene la PR 1 de ana; «other», la PR 1 de eva y la 2.
    private static func twoRepositories(_ request: StubRequest) -> StubResponse {
        let eva: [String: Any] = ["author": ["login": "eva", "__typename": "User"]]
        let isOther = request.variables["name"] as? String == "other"
        if request.isOpenPage {
            return isOther
                ? StubGitHub.openPage([StubGitHub.pull(1, extra: eva), StubGitHub.pull(2, extra: eva)], total: 2)
                : StubGitHub.openPage([StubGitHub.pull(1)], total: 1)
        }
        if request.isSearch {
            return .json(["data": ["search": ["issueCount": 1, "nodes": [
                StubGitHub.pull(9, extra: ["state": "MERGED", "mergedAt": StubGitHub.date(9)])
            ]] as [String: Any]]])
        }
        if request.path.hasSuffix("/project/branches") { return .json([["name": "release/1.0"]]) }
        return request.path == "/user" ? StubGitHub.user : .json([Any]())
    }

    func testChangingTheRepositoryReplacesAllTheData() async {
        let model = model(Self.twoRepositories)
        await model.refresh()
        await model.loadMoreMerged()
        model.candidateFilter.author = "ana"
        XCTAssertEqual(model.repository, Self.project)
        XCTAssertEqual(model.mergedPulls.count, 1)
        XCTAssertEqual(model.offeredBranches, ["release/1.0"])
        // En ningún momento se ven juntas PR de los dos.
        var mixed = false
        let subscription = model.$pullRequests.sink { mixed = mixed || Set($0.map(\.repository)).count > 1 }

        await model.selectRepository(Self.other)

        XCTAssertEqual(model.repository, Self.other)
        XCTAssertEqual(model.pullRequests.map(\.repository), ["acme/other", "acme/other"])
        XCTAssertEqual(model.pullRequests.map(\.pullRequest.user.login), ["eva", "eva"])
        XCTAssertEqual(model.candidateFilter, CandidateFilter())
        XCTAssertTrue(model.mergedPulls.isEmpty)
        XCTAssertTrue(model.offeredBranches.isEmpty)
        XCTAssertFalse(mixed)
        // La actividad guardada del otro repositorio no se aprovecha.
        XCTAssertEqual(StubURLProtocol.requests.filter(\.isOpenPage).map(\.isSummary), [false, false])

        // La automática y Mergeadas siguen al elegido.
        await model.refreshInBackgroundIfDue(now: later)
        await model.loadMoreMerged()
        XCTAssertEqual(StubURLProtocol.requests.last(where: \.isOpenPage)?.variables["name"] as? String, "other")
        let search = StubURLProtocol.requests.last(where: \.isSearch)?.variables["query"] as? String
        XCTAssertEqual(search?.contains("repo:acme/other "), true)

        await model.selectRepository(Self.project)
        XCTAssertEqual(model.pullRequests.map(\.repository), ["acme/project"])
        withExtendedLifetime(subscription) {}
    }

    func testChangingTheRepositoryDiscardsTheBackgroundRefresh() async {
        let server = Server()
        let model = model(server.reply)
        await model.refresh()
        let reached = expectation(description: "La automática ha pedido las PR")
        server.onOpenPage = {
            server.onOpenPage = {}
            reached.fulfill()
            Thread.sleep(forTimeInterval: 0.2)
        }
        let moment = later
        let background = Task { await model.refreshInBackgroundIfDue(now: moment) }
        await fulfillment(of: [reached], timeout: 5)
        var shown: Set<String> = []
        await model.selectRepository(Self.other)
        let subscription = model.$pullRequests.sink { shown.formUnion($0.map(\.repository)) }
        await background.value

        XCTAssertEqual(shown, ["acme/other"])
        withExtendedLifetime(subscription) {}
    }

    func testTheAppAlwaysStartsWithTheConfiguredRepository() async {
        let first = model(Self.twoRepositories)
        await first.refresh()
        await first.selectRepository(Self.other)
        XCTAssertEqual(first.configuredRepository, Self.project)

        let second = model(Self.twoRepositories)
        await second.refresh()
        XCTAssertEqual(second.repository, Self.project)

        // Conectar desde Ajustes también vuelve al que está escrito allí.
        await second.selectRepository(Self.other)
        _ = await second.retry()
        XCTAssertEqual(second.repository, Self.project)
        XCTAssertEqual(second.pullRequests.map(\.repository), ["acme/project"])
    }

    func testARepositoryThatFailsLetsMeChooseAnother() async {
        let model = model { request in
            request.variables["name"] as? String == "other" ? StubResponse(status: 500) : Self.onePull(request)
        }
        await model.refresh()

        await model.selectRepository(Self.other)
        XCTAssertEqual(model.phase, .ready)
        XCTAssertTrue(model.hasFailedToLoad)
        XCTAssertTrue(model.pullRequests.isEmpty)

        await model.selectRepository(Self.project)
        XCTAssertFalse(model.hasFailedToLoad)
        XCTAssertEqual(model.pullRequests.map(\.repository), ["acme/project"])
    }

    func testTheRepositoriesAreReadOnceAndFromEveryPage() async {
        var fails = true
        let model = model { request in
            guard request.path == "/user/repos" else { return Self.onePull(request) }
            if request.url.query?.contains("page=2") == true {
                return fails ? StubResponse(status: 500) : .json([["name": "web", "owner": ["login": "eva"]]])
            }
            let next = "https://api.github.com/user/repos?per_page=100&page=2"
            return .json([["name": "other", "owner": ["login": "acme"]]], headers: ["Link": "<\(next)>; rel=\"next\""])
        }
        await model.loadRepositories()
        XCTAssertEqual(model.repositories.map(\.fullName), ["acme/other"])
        XCTAssertNotNil(model.repositoriesError)

        fails = false
        await model.loadRepositories()
        XCTAssertEqual(model.repositories.map(\.fullName), ["acme/other", "eva/web"])
        XCTAssertNil(model.repositoriesError)

        let count = StubURLProtocol.requests.count
        await model.loadRepositories()
        XCTAssertEqual(StubURLProtocol.requests.count, count)
    }

    func testTheSelectorOffersTheConfiguredRepositoryFirstAndWithoutRepeating() {
        let others = [Self.other, RepositoryName(owner: "Acme", name: "Project"), RepositoryName(owner: "eva", name: "web")]
        func options(_ search: String) -> [String] {
            RepositoryName.options(first: [Self.project, nil], others: others, matching: search).map(\.fullName)
        }
        XCTAssertEqual(options(""), ["acme/project", "acme/other", "eva/web"])
        XCTAssertEqual(options(" ACME/o "), ["acme/other"])
        XCTAssertEqual(options("nada"), [])
    }

    // MARK: Actualización automática

    /// Respuestas que cambian durante el test.
    private final class Server: @unchecked Sendable {
        var pulls = [1]
        var failure: StubResponse?
        var onOpenPage: () -> Void = {}

        func reply(_ request: StubRequest) -> StubResponse {
            if request.isChanged { return StubGitHub.changed(request, from: pulls.map { StubGitHub.pull($0) }) }
            guard request.isOpenPage else {
                return request.isSearch
                    ? .json(["data": ["search": ["issueCount": 0, "nodes": [Any]()] as [String: Any]]])
                    : request.path == "/user" ? StubGitHub.user : .json([Any]())
            }
            onOpenPage()
            return failure ?? StubGitHub.openPage(pulls.map { StubGitHub.pull($0) }, total: pulls.count)
        }
    }

    private var openPageCount: Int { StubURLProtocol.requests.filter(\.isOpenPage).count }
    private var later: Date { .now.addingTimeInterval(11 * 60) }

    func testTheBackgroundRefreshBringsNewDataWithoutTouchingTheRest() async {
        let server = Server()
        let model = model(server.reply)
        await model.refresh()
        await model.loadMoreMerged()
        XCTAssertEqual(model.mergedLimit, MergedSearch.pageSize)
        // Un autor que ya no tiene PR: una carga manual lo quitaría del filtro.
        model.candidateFilter.author = "eva"
        server.pulls = [1, 2, 3]
        var warnings = 0
        let subscription = model.backgroundWillChange.sink { warnings += 1 }
        var wasBlocked = false
        let blocking = model.$isLoading.sink { wasBlocked = wasBlocked || $0 }

        await model.refreshInBackgroundIfDue(now: later)

        XCTAssertEqual(model.pullRequests.map(\.id), [1, 2, 3])
        XCTAssertEqual(model.candidateFilter.author, "eva")
        XCTAssertEqual(model.mergedLimit, MergedSearch.pageSize)
        XCTAssertFalse(wasBlocked)
        XCTAssertFalse(model.isRefreshingInBackground)
        XCTAssertEqual(warnings, 1)
        withExtendedLifetime((subscription, blocking)) {}
    }

    func testEveryRefreshReusesTheActivityOfTheLastOne() async {
        let server = Server()
        let model = model(server.reply)
        await model.refresh()
        server.pulls = [1, 2]
        await model.refreshInBackgroundIfDue(now: later)
        server.pulls = [1, 2, 3]
        await model.refresh()

        XCTAssertEqual(model.pullRequests.map(\.id), [1, 2, 3])
        XCTAssertEqual(StubURLProtocol.requests.filter(\.isOpenPage).map(\.isSummary), [false, true, true])
        XCTAssertEqual(StubURLProtocol.requests.filter(\.isChanged).map(\.ids), [["id-2"], ["id-3"]])
    }

    func testTheBackgroundRefreshWaitsForItsMoment() async {
        let server = Server()
        let model = model(server.reply)
        // Antes de la primera carga no hay nada que actualizar.
        await model.refreshInBackgroundIfDue(now: later)
        XCTAssertEqual(openPageCount, 0)
        await model.refresh()
        XCTAssertEqual(openPageCount, 1)

        await model.refreshInBackgroundIfDue(now: .now)
        model.isShowingSettings = true
        await model.refreshInBackgroundIfDue(now: later)
        model.isShowingSettings = false
        defaults.set(0, forKey: SettingsKey.autoRefreshMinutes)
        await model.refreshInBackgroundIfDue(now: later)
        defaults.removeObject(forKey: SettingsKey.autoRefreshMinutes)
        // Otro repositorio escrito en Ajustes, pero aún sin conectar.
        defaults.set("other", forKey: SettingsKey.repository)
        await model.refreshInBackgroundIfDue(now: later)
        XCTAssertEqual(openPageCount, 1)

        defaults.set("project", forKey: SettingsKey.repository)
        await model.refreshInBackgroundIfDue(now: later)
        XCTAssertEqual(openPageCount, 2)
    }

    func testOnlyTheBackgroundRefreshNotifiesAndOnlyIfEnabled() async {
        let server = Server()
        let model = model(server.reply)
        var notices: [ReviewNotice] = []
        model.notify = { notices.append($0) }
        var moment = Date.now
        func refreshLater() async {
            moment = moment.addingTimeInterval(11 * 60)
            await model.refreshInBackgroundIfDue(now: moment)
        }
        await model.refresh()

        // Desactivados por defecto; al activarlos no se avisa de lo anterior.
        server.pulls = [1, 2]
        await refreshLater()
        XCTAssertEqual(model.pullRequests.count, 2)
        defaults.set(true, forKey: SettingsKey.sendsNotifications)
        await refreshLater()
        XCTAssertEqual(notices, [])

        server.pulls = [1, 2, 3]
        await refreshLater()
        XCTAssertEqual(notices.map(\.title), ["Nueva PR para revisar"])
        XCTAssertEqual(notices.first?.body.hasPrefix("#3 "), true)

        // Lo que trae una carga manual ya está a la vista.
        server.pulls = [1, 2, 3, 4]
        await model.refresh()
        await refreshLater()
        XCTAssertEqual(notices.count, 1)
    }

    func testChangingTheRulesIsNotNews() async {
        let server = Server()
        let model = model(server.reply)
        var notices: [ReviewNotice] = []
        model.notify = { notices.append($0) }
        defaults.set(true, forKey: SettingsKey.sendsNotifications)
        defaults.set("ana", forKey: SettingsKey.ignoredAuthors)
        await model.refresh()
        XCTAssertEqual(model.count(in: .candidates), 0)

        defaults.set("", forKey: SettingsKey.ignoredAuthors)
        model.applyRules()
        XCTAssertEqual(model.count(in: .candidates), 1)
        await model.refreshInBackgroundIfDue(now: later)
        XCTAssertEqual(notices, [])
    }

    func testAFailedBackgroundRefreshKeepsTheData() async {
        let server = Server()
        let model = model(server.reply)
        await model.refresh()

        server.failure = StubResponse(status: 500)
        await model.refreshInBackgroundIfDue(now: later)
        XCTAssertEqual(model.pullRequests.map(\.id), [1])
        XCTAssertEqual(model.phase, .ready)
        XCTAssertNotNil(model.backgroundError)
        XCTAssertNil(model.errorMessage)

        // Tampoco un 401 echa de la app; pero la automática deja de insistir.
        server.failure = StubResponse(status: 401)
        await model.refreshInBackgroundIfDue(now: later.addingTimeInterval(11 * 60))
        XCTAssertEqual(model.phase, .ready)
        let count = openPageCount
        await model.refreshInBackgroundIfDue(now: later.addingTimeInterval(1_000 * 60))
        XCTAssertEqual(openPageCount, count)

        server.failure = nil
        await model.refresh()
        XCTAssertNil(model.backgroundError)
    }

    /// Pulsa «Actualizar» mientras la automática espera la respuesta de GitHub.
    private func refreshDuringTheBackgroundOne(_ model: ReviewDeskModel, _ server: Server) async {
        let reached = expectation(description: "La automática ha pedido las PR")
        server.onOpenPage = {
            server.onOpenPage = {}
            reached.fulfill()
            // Da tiempo a que empiece la manual antes de responder.
            Thread.sleep(forTimeInterval: 0.2)
        }
        let moment = later
        let background = Task { await model.refreshInBackgroundIfDue(now: moment) }
        await fulfillment(of: [reached], timeout: 5)
        await model.refresh()
        await background.value
    }

    func testACancelledBackgroundRefreshDoesNotReportItsError() async {
        let server = Server()
        let model = model(server.reply)
        await model.refresh()
        server.failure = StubResponse(status: 500)

        await refreshDuringTheBackgroundOne(model, server)

        XCTAssertNotNil(model.errorMessage)
        XCTAssertNil(model.backgroundError)
        XCTAssertEqual(model.pullRequests.map(\.id), [1])
    }

    func testAManualRefreshReplacesTheBackgroundOne() async {
        let server = Server()
        let model = model(server.reply)
        await model.refresh()
        server.pulls = [1, 2]
        var warnings = 0
        let subscription = model.backgroundWillChange.sink { warnings += 1 }

        await refreshDuringTheBackgroundOne(model, server)

        XCTAssertEqual(warnings, 0, "La automática cancelada no debe cambiar los datos")
        XCTAssertEqual(model.pullRequests.map(\.id), [1, 2])
        XCTAssertNil(model.backgroundError)
        XCTAssertFalse(model.isRefreshingInBackground)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(openPageCount, 3)
        withExtendedLifetime(subscription) {}
    }

    func testTheSectionShortcutsFollowTheSidebarOrder() {
        XCTAssertEqual(ReviewSection.allCases.map(\.shortcut.character), ["1", "2", "3", "4"])
    }
}
