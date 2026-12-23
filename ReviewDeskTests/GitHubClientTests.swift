import XCTest
@testable import ReviewDesk

/// Respuesta HTTP simulada.
struct StubResponse {
    var status = 200
    var headers: [String: String] = [:]
    var body = Data("{}".utf8)

    static func json(_ value: Any, status: Int = 200, headers: [String: String] = [:]) -> StubResponse {
        // Los valores son literales de los tests: siempre son JSON válido.
        let body = try! JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
        return StubResponse(status: status, headers: headers, body: body)
    }
}

/// Petición recibida, con el cuerpo GraphQL ya leído.
struct StubRequest {
    let method: String
    let url: URL
    let headers: [String: String]
    let cachePolicy: URLRequest.CachePolicy
    let graphQL: [String: Any]?

    var path: String { url.path }
    var query: String { graphQL?["query"] as? String ?? "" }
    var variables: [String: Any] { graphQL?["variables"] as? [String: Any] ?? [:] }
    /// Una página de PR abiertas (y no los hilos de una PR ni una búsqueda).
    var isOpenPage: Bool { query.contains("pullRequests(states: OPEN") }
    /// Una página de PR abiertas sin su actividad.
    var isSummary: Bool { isOpenPage && !query.contains("...Activity") }
    /// Las PR que han cambiado, por su identificador.
    var isChanged: Bool { query.contains("nodes(ids: $ids)") }
    var ids: [String] { variables["ids"] as? [String] ?? [] }
    var isThreads: Bool { query.contains("pullRequest(number: $number)") }
    var isSearch: Bool { query.contains("search(query: $query") }
    /// Cuántas PR pide la página.
    var pageSize: Int? {
        let pattern = isSearch ? /ISSUE, first: (\d+)/ : /OPEN, first: (\d+)/
        return query.firstMatch(of: pattern).flatMap { Int($0.1) }
    }
}

/// Sustituye a la red: ninguna petición sale del proceso de tests.
final class StubURLProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: ((StubRequest) -> StubResponse)?
    nonisolated(unsafe) private static var received: [StubRequest] = []

    static var requests: [StubRequest] { lock.withLock { received } }

    static func session(_ handler: @escaping (StubRequest) -> StubResponse) -> URLSession {
        lock.withLock {
            self.handler = handler
            received = []
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let body = request.httpBodyStream.map(Self.read)
        let stub = StubRequest(
            method: request.httpMethod ?? "",
            url: url,
            headers: request.allHTTPHeaderFields ?? [:],
            cachePolicy: request.cachePolicy,
            graphQL: body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        )
        let reply = Self.lock.withLock {
            Self.received.append(stub)
            return Self.handler?(stub) ?? StubResponse(status: 500)
        }
        let response = HTTPURLResponse(
            url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(contentsOf: buffer[..<count])
        }
        return data
    }
}

/// Respuestas de GitHub para los tests de carga.
enum StubGitHub {
    static let user = StubResponse.json(["login": "yo", "type": "User"])

    static func client(_ handler: @escaping (StubRequest) -> StubResponse) -> GitHubClient {
        GitHubClient(
            token: "token-de-prueba",
            baseURL: URL(string: "https://api.github.com")!,
            session: StubURLProtocol.session(handler)
        )
    }

    static func connection(_ nodes: [Any] = [], hasNextPage: Bool = false) -> [String: Any] {
        ["totalCount": nodes.count, "pageInfo": ["hasNextPage": hasNextPage, "endCursor": NSNull()], "nodes": nodes]
    }

    /// Cuanto mayor es el número, más reciente es la PR.
    static func date(_ number: Int) -> String {
        Date(timeIntervalSince1970: 1_790_000_000 + Double(number) * 60).ISO8601Format()
    }

    /// `isComplete` falso simula una PR con más reviews de las que caben en la página.
    static func pull(_ number: Int, isComplete: Bool = true, extra: [String: Any] = [:]) -> [String: Any] {
        [
            "id": "id-\(number)", "number": number, "title": "PR \(number)", "state": "OPEN",
            "createdAt": date(number), "updatedAt": date(number),
            "url": "https://github.com/acme/project/pull/\(number)",
            "isDraft": false, "additions": 1, "deletions": 1, "changedFiles": 1,
            "mergeable": "MERGEABLE", "mergeStateStatus": "CLEAN", "headRefOid": "head",
            "author": ["login": "ana", "__typename": "User"],
            "labels": ["nodes": []], "reviewRequests": ["nodes": []],
            "reviews": connection(hasNextPage: !isComplete),
            "comments": connection(), "reviewThreads": connection(),
            "commits": ["nodes": [["commit": ["statusCheckRollup": ["state": "SUCCESS"]]]]]
        ].merging(extra) { _, new in new }
    }

    static func openPage(
        _ pulls: [[String: Any]], total: Int, cursor: String? = nil, errors: [[String: Any]]? = nil
    ) -> StubResponse {
        let page: [String: Any] = [
            "totalCount": total,
            "pageInfo": ["hasNextPage": cursor != nil, "endCursor": cursor as Any? ?? NSNull()],
            "nodes": pulls
        ]
        var body: [String: Any] = ["data": ["repository": ["pullRequests": page]]]
        body["errors"] = errors
        return .json(body)
    }

    /// Responde a `isChanged` con las PR pedidas, y null en las que no están.
    static func changed(_ request: StubRequest, from pulls: [[String: Any]]) -> StubResponse {
        .json(["data": ["nodes": request.ids.map { id -> Any in
            pulls.first { $0["id"] as? String == id } ?? NSNull()
        }]])
    }

    static func threads(resolved: [Bool], cursor: String? = nil) -> StubResponse {
        let nodes = resolved.map { isResolved in
            [
                "isResolved": isResolved,
                "comments": ["totalCount": 1, "nodes": [["author": ["login": "yo", "__typename": "User"]]]]
            ] as [String: Any]
        }
        let page: [String: Any] = [
            "pageInfo": ["hasNextPage": cursor != nil, "endCursor": cursor as Any? ?? NSNull()], "nodes": nodes
        ]
        return .json(["data": ["repository": ["pullRequest": ["reviewThreads": page]]]])
    }

    static func review(_ state: String, by login: String, commit: String = "head") -> [String: Any] {
        [
            "user": ["login": login, "type": "User"], "state": state,
            "submitted_at": "2026-11-02T10:00:00Z", "commit_id": commit, "body": ""
        ]
    }

    static func inlineComment(_ id: Int, by login: String) -> [String: Any] {
        [
            "id": id, "user": ["login": login, "type": "User"], "created_at": "2026-11-02T10:00:00Z",
            "html_url": "https://github.com/acme/project/pull/1#discussion_r\(id)"
        ]
    }
}

/// `GitHubClient` completo contra respuestas simuladas.
final class GitHubClientTests: XCTestCase {
    private var openPages: [StubRequest] { StubURLProtocol.requests.filter(\.isOpenPage) }
    private var restPaths: [String] {
        StubURLProtocol.requests.filter { $0.method == "GET" }.map(\.path)
    }

    /// Carga y devuelve el error, que debe producirse.
    private func loadError(_ client: GitHubClient) async throws -> GitHubError {
        do {
            _ = try await client.load(owner: "acme", repository: "project")
        } catch {
            return try XCTUnwrap(error as? GitHubError)
        }
        throw UnexpectedSuccess()
    }

    // MARK: Paginación

    /// Una respuesta guardada nunca se usa sin preguntar a GitHub si sigue valiendo.
    func testRESTRequestsAlwaysRevalidateTheCache() async throws {
        _ = try await StubGitHub.client { _ in StubGitHub.user }.currentUser()
        XCTAssertEqual(StubURLProtocol.requests.map(\.cachePolicy), [.reloadRevalidatingCacheData])
    }

    func testLoadsEveryPageAndShowsEachOneAsItArrives() async throws {
        let client = StubGitHub.client { request in
            guard request.isOpenPage else { return StubGitHub.user }
            return request.variables["cursor"] == nil
                ? StubGitHub.openPage((1...10).map { StubGitHub.pull($0) }, total: 13, cursor: "c1")
                : StubGitHub.openPage((11...13).map { StubGitHub.pull($0) }, total: 13)
        }
        let shown = Shown()

        let result = try await client.load(owner: "acme", repository: "project") { items, total in
            shown.pages.append([items.count, total])
        }

        XCTAssertEqual(result.login, "yo")
        XCTAssertEqual(result.items.map(\.id), Array(1...13))
        let shownPages = await shown.pages
        XCTAssertEqual(shownPages, [[10, 13], [13, 13]])
        XCTAssertEqual(openPages.map { $0.variables["cursor"] as? String }, [nil, "c1"])
        XCTAssertEqual(openPages.map(\.pageSize), [10, 10])
        XCTAssertEqual(openPages.first?.variables["owner"] as? String, "acme")
        XCTAssertEqual(openPages.first?.variables["name"] as? String, "project")
    }

    func testAFullLastPageIsFollowedByAnEmptyOne() async throws {
        let client = StubGitHub.client { request in
            guard request.isOpenPage else { return StubGitHub.user }
            return request.variables["cursor"] == nil
                ? StubGitHub.openPage((1...10).map { StubGitHub.pull($0) }, total: 10, cursor: "c1")
                : StubGitHub.openPage([], total: 10)
        }

        let result = try await client.load(owner: "acme", repository: "project")

        XCTAssertEqual(result.items.count, 10)
        XCTAssertEqual(openPages.count, 2)
    }

    func testARepositoryWithoutOpenPullRequestsLoadsEmpty() async throws {
        let client = StubGitHub.client { $0.isOpenPage ? StubGitHub.openPage([], total: 0) : StubGitHub.user }

        let result = try await client.load(owner: "acme", repository: "project")

        XCTAssertTrue(result.items.isEmpty)
        XCTAssertEqual(openPages.count, 1)
    }

    // MARK: Solo lectura y token

    func testOnlyReadsAndSendsTheTokenToTheAPIHost() async throws {
        let client = StubGitHub.client { request in
            if request.isOpenPage { return StubGitHub.openPage([StubGitHub.pull(1, isComplete: false)], total: 1) }
            return request.path == "/user" ? StubGitHub.user : .json([Any]())
        }

        _ = try await client.load(owner: "acme", repository: "project")

        for request in StubURLProtocol.requests {
            XCTAssertEqual(request.url.host, "api.github.com")
            XCTAssertEqual(request.headers["Authorization"], "Bearer token-de-prueba")
            if request.method == "POST" {
                XCTAssertEqual(request.path, "/graphql")
                XCTAssertTrue(request.query.hasPrefix("query("))
                XCTAssertFalse(request.query.contains("mutation"))
            } else {
                XCTAssertEqual(request.method, "GET")
            }
        }
    }

    func testAPaginationLinkToAnotherHostIsNotFollowed() async throws {
        let client = StubGitHub.client { request in
            if request.isOpenPage { return StubGitHub.openPage([StubGitHub.pull(1, isComplete: false)], total: 1) }
            if request.path == "/user" { return StubGitHub.user }
            return .json([Any](), headers: ["Link": #"<https://otro.example/pagina2>; rel="next""#])
        }

        let error = try await loadError(client)

        guard case .invalidURL = error else { return XCTFail("Error inesperado: \(error)") }
        XCTAssertFalse(StubURLProtocol.requests.contains { $0.url.host != "api.github.com" })
    }

    // MARK: Reintento con páginas más pequeñas

    func testAGatewayErrorRetriesThePageWithFivePullRequestsAndKeepsThatSize() async throws {
        for status in [502, 504] {
            let client = StubGitHub.client { request in
                guard request.isOpenPage else { return StubGitHub.user }
                if request.pageSize != 5 { return StubResponse(status: status) }
                return request.variables["cursor"] == nil
                    ? StubGitHub.openPage((1...5).map { StubGitHub.pull($0) }, total: 7, cursor: "c1")
                    : StubGitHub.openPage((6...7).map { StubGitHub.pull($0) }, total: 7)
            }

            let result = try await client.load(owner: "acme", repository: "project")

            XCTAssertEqual(result.items.map(\.id), Array(1...7), "HTTP \(status)")
            XCTAssertEqual(openPages.map(\.pageSize), [10, 5, 5], "HTTP \(status)")
            XCTAssertEqual(openPages.map { $0.variables["cursor"] as? String }, [nil, nil, "c1"], "HTTP \(status)")
        }
    }

    func testFailsWhenTheSmallPageAlsoTimesOut() async throws {
        let error = try await loadError(StubGitHub.client { request in
            request.isOpenPage ? StubResponse(status: 504) : StubGitHub.user
        })

        guard case .server(let details) = error else { return XCTFail("Error inesperado: \(error)") }
        XCTAssertEqual(details.statusCode, 504)
        XCTAssertEqual(openPages.map(\.pageSize), [10, 5])
    }

    // MARK: Errores

    func testARejectedTokenStopsTheLoadBeforeAskingForPullRequests() async throws {
        let error = try await loadError(StubGitHub.client { _ in
            .json(["message": "Bad credentials"], status: 401)
        })

        XCTAssertTrue(error.isUnauthorized)
        XCTAssertTrue(error.localizedDescription.contains("«Bad credentials»"))
        XCTAssertEqual(StubURLProtocol.requests.map(\.path), ["/user"])
    }

    func testATokenRevokedBetweenPagesFailsAsUnauthorized() async throws {
        let error = try await loadError(StubGitHub.client { request in
            guard request.isOpenPage else { return StubGitHub.user }
            return request.variables["cursor"] == nil
                ? StubGitHub.openPage((1...10).map { StubGitHub.pull($0) }, total: 12, cursor: "c1")
                : StubResponse(status: 401)
        })

        XCTAssertTrue(error.isUnauthorized)
    }

    func testTheRateLimitIsReportedAndNotRetried() async throws {
        let limits: [StubResponse] = [
            .json([String: Any](), status: 403, headers: ["X-RateLimit-Remaining": "0"]),
            .json([String: Any](), status: 403, headers: ["Retry-After": "60"]),
            .json([String: Any](), status: 429),
            // GraphQL avisa con un 200 sin datos.
            .json(["errors": [["message": "API rate limit exceeded", "type": "RATE_LIMITED"]]],
                  headers: ["X-RateLimit-Remaining": "0"])
        ]
        for (index, limit) in limits.enumerated() {
            let error = try await loadError(StubGitHub.client { $0.isOpenPage ? limit : StubGitHub.user })

            XCTAssertTrue(error.isRateLimit, "Caso \(index)")
            XCTAssertEqual(openPages.count, 1, "Caso \(index)")
        }
    }

    func testAMissingRepositoryIsCheckedByRestToReportTheTokenScopes() async throws {
        let error = try await loadError(StubGitHub.client { request in
            if request.isOpenPage {
                return .json(["data": ["repository": NSNull()], "errors": [["message": "No", "type": "NOT_FOUND"]]])
            }
            if request.path == "/user" { return StubGitHub.user }
            return .json(["message": "Not Found"], status: 404, headers: ["X-OAuth-Scopes": "read:user"])
        })

        guard case .repositoryNotFound(let name, let details) = error else {
            return XCTFail("Error inesperado: \(error)")
        }
        XCTAssertEqual(name, "acme/project")
        XCTAssertEqual(details.classicScopes, "read:user")
        XCTAssertEqual(restPaths, ["/user", "/repos/acme/project"])
    }

    func testPartialDataLeavesTheCIUnconfirmed() async throws {
        let withoutCI = StubGitHub.pull(1, extra: ["commits": ["nodes": [["commit": ["statusCheckRollup": NSNull()]]]]])
        let client = StubGitHub.client { request in
            request.isOpenPage
                ? StubGitHub.openPage([withoutCI, StubGitHub.pull(2)], total: 2, errors: [["message": "Sin permiso"]])
                : StubGitHub.user
        }

        let items = try await client.load(owner: "acme", repository: "project").items

        XCTAssertNil(items[0].pullRequest.ciStatus)
        XCTAssertTrue(items[0].pullRequest.ciError?.contains("«Sin permiso»") == true)
        XCTAssertTrue(items[0].isCandidate)
        XCTAssertEqual(items[1].pullRequest.ciStatus, .success)
        XCTAssertNil(items[1].pullRequest.ciError)
    }

    // MARK: Reviews pedidas a equipos

    private static func requests(_ reviewers: [Any]) -> [String: Any] {
        ["reviewRequests": ["nodes": reviewers.map { ["requestedReviewer": $0] }]]
    }
    private static let webTeam: [String: Any] = ["__typename": "Team", "combinedSlug": "acme/web"]
    private static let opsTeam: [String: Any] = ["__typename": "Team", "combinedSlug": "acme/ops"]

    func testAReviewRequestedToMyTeamCountsAsRequestedToMe() async throws {
        let client = StubGitHub.client { request in
            if request.isOpenPage {
                return StubGitHub.openPage([
                    StubGitHub.pull(1, extra: Self.requests([Self.webTeam])),
                    StubGitHub.pull(2, extra: Self.requests([Self.opsTeam])),
                    // También en una PR que se completa por REST; y mandan mis peticiones directas.
                    StubGitHub.pull(3, isComplete: false, extra: Self.requests([Self.webTeam])),
                    StubGitHub.pull(4, extra: Self.requests([Self.webTeam, ["__typename": "User", "login": "yo"]]))
                ], total: 4)
            }
            switch request.path {
            case "/user": return StubGitHub.user
            // Soy del equipo «frontend», que está dentro de «web».
            case "/user/teams": return .json([
                ["slug": "frontend", "organization": ["login": "Acme"], "parent": ["slug": "web"]]
            ])
            default: return .json([Any]())
            }
        }

        let items = try await client.load(owner: "acme", repository: "project").items

        XCTAssertEqual(items.map(\.isReviewRequested), [true, false, true, true])
        XCTAssertEqual(items.map(\.requestedTeamOfMine), ["acme/web", nil, "acme/web", nil])
        XCTAssertFalse(items.contains(where: \.hasUnconfirmedTeamRequest))
        XCTAssertTrue(items[0].reason?.contains("han pedido review a tu equipo acme/web") == true)
        XCTAssertGreaterThan(items[0].recommendationScore, items[1].recommendationScore)
        XCTAssertEqual(items[3].awaitedText, "@yo, @acme/web")
        XCTAssertEqual(restPaths.filter { $0 == "/user/teams" }.count, 1)
    }

    func testMyTeamsAreNotReadWhenNoTeamIsRequested() async throws {
        let client = StubGitHub.client { request in
            request.isOpenPage ? StubGitHub.openPage([StubGitHub.pull(1)], total: 1) : StubGitHub.user
        }

        _ = try await client.load(owner: "acme", repository: "project")

        XCTAssertEqual(restPaths, ["/user"])
    }

    func testWithoutPermissionToReadMyTeamsTheRequestIsUnconfirmed() async throws {
        let client = StubGitHub.client { request in
            if request.isOpenPage {
                return StubGitHub.openPage([StubGitHub.pull(1, extra: Self.requests([Self.webTeam]))], total: 1)
            }
            return request.path == "/user" ? StubGitHub.user : StubResponse(status: 403)
        }

        let item = try await client.load(owner: "acme", repository: "project").items[0]

        XCTAssertFalse(item.isReviewRequested)
        XCTAssertTrue(item.hasUnconfirmedTeamRequest)
        XCTAssertTrue(item.isCandidate)
        XCTAssertTrue(item.reason?.contains("sin confirmar si es tuyo") == true)
    }

    func testATeamHiddenByGitHubDoesNotBlameTheCI() async throws {
        let hidden = StubGitHub.pull(1, extra: Self.requests([NSNull()]).merging(
            ["commits": ["nodes": [["commit": ["statusCheckRollup": NSNull()]]]]]
        ) { _, new in new })
        let error: [String: Any] = [
            "message": "Resource not accessible by personal access token", "type": "FORBIDDEN",
            "path": ["repository", "pullRequests", "nodes", 0, "reviewRequests", "nodes", 0, "requestedReviewer"]
        ]
        let client = StubGitHub.client { request in
            request.isOpenPage ? StubGitHub.openPage([hidden], total: 1, errors: [error]) : StubGitHub.user
        }

        let item = try await client.load(owner: "acme", repository: "project").items[0]

        XCTAssertTrue(item.hasUnconfirmedTeamRequest)
        XCTAssertEqual(item.awaitedText, "un equipo sin confirmar")
        XCTAssertNil(item.pullRequest.ciError)
        XCTAssertEqual(openPages.count, 1)
    }

    func testAQueryRejectedForItsTeamFieldsIsRepeatedWithoutThem() async throws {
        let client = StubGitHub.client { request in
            guard request.isOpenPage else { return StubGitHub.user }
            if request.query.contains("combinedSlug") {
                return .json(["errors": [["message": "Falta read:org", "type": "INSUFFICIENT_SCOPES"]]])
            }
            return request.variables["cursor"] == nil
                ? StubGitHub.openPage(
                    (1...10).map { StubGitHub.pull($0, extra: Self.requests([["__typename": "Team"]])) },
                    total: 11, cursor: "c1"
                )
                : StubGitHub.openPage([StubGitHub.pull(11)], total: 11)
        }

        let items = try await client.load(owner: "acme", repository: "project").items

        XCTAssertEqual(items.count, 11)
        XCTAssertTrue(items[0].hasUnconfirmedTeamRequest)
        XCTAssertFalse(items[10].hasUnconfirmedTeamRequest)
        // La segunda página ya no vuelve a intentarlo.
        XCTAssertEqual(openPages.map { $0.query.contains("combinedSlug") }, [true, false, false])
    }

    func testAQueryThatAlwaysFailsStillReportsItsError() async throws {
        let error = try await loadError(StubGitHub.client { request in
            request.isOpenPage ? .json(["errors": [["message": "Algo falló"]]]) : StubGitHub.user
        })

        XCTAssertTrue(error.localizedDescription.contains("«Algo falló»"))
        XCTAssertEqual(openPages.count, 2)
    }

    // MARK: PR completadas por REST

    /// PR 1 cortada, con dos páginas de reviews. `threads` responde a la consulta de hilos.
    private func incompleteClient(
        threads: @escaping (StubRequest) -> StubResponse
    ) -> GitHubClient {
        StubGitHub.client { request in
            if request.isOpenPage {
                return StubGitHub.openPage([StubGitHub.pull(1, isComplete: false), StubGitHub.pull(2)], total: 2)
            }
            if request.isThreads { return threads(request) }
            switch request.path {
            case "/user":
                return StubGitHub.user
            case "/repos/acme/project/pulls/1/reviews":
                if request.url.query?.contains("page=2") == true {
                    return .json([StubGitHub.review("APPROVED", by: "luis")])
                }
                let next = "https://api.github.com/repos/acme/project/pulls/1/reviews?per_page=100&page=2"
                return .json(
                    [StubGitHub.review("COMMENTED", by: "yo", commit: "anterior")],
                    headers: ["Link": "<\(next)>; rel=\"next\", <\(next)>; rel=\"last\""]
                )
            case "/repos/acme/project/issues/1/comments":
                return .json([Any]())
            case "/repos/acme/project/pulls/1/comments":
                return .json([StubGitHub.inlineComment(5, by: "yo"), StubGitHub.inlineComment(6, by: "yo")])
            default:
                return StubResponse(status: 404)
            }
        }
    }

    func testAPullRequestThatDoesNotFitThePageIsCompletedByRest() async throws {
        let client = incompleteClient { request in
            request.variables["cursor"] == nil
                ? StubGitHub.threads(resolved: [true], cursor: "t1")
                : StubGitHub.threads(resolved: [false])
        }

        let items = try await client.load(owner: "acme", repository: "project").items

        XCTAssertEqual(items.map(\.id), [1, 2])
        let completed = items[0]
        XCTAssertTrue(completed.belongsInCommented)
        XCTAssertEqual(completed.approvers, ["luis"])
        XCTAssertEqual(completed.humanReviewCount, 2)
        XCTAssertEqual(completed.myComments, PullRequestFindings(total: 2, resolved: 1))
        // Los datos de la consulta GraphQL se conservan.
        XCTAssertEqual(completed.pullRequest.ciStatus, .success)
        // La PR que sí cupo no pide nada por REST.
        XCTAssertFalse(restPaths.contains { $0.contains("/2/") })
    }

    func testThreadsAreApproximatedFromTheCommentsWhenGraphQLFails() async throws {
        let items = try await incompleteClient { _ in StubResponse(status: 500) }
            .load(owner: "acme", repository: "project").items

        XCTAssertEqual(items[0].myComments, PullRequestFindings(total: 2, resolved: 0))
    }

    func testARateLimitWhileCompletingAPullRequestFailsTheLoad() async throws {
        let error = try await loadError(incompleteClient { _ in StubResponse(status: 429) })

        XCTAssertTrue(error.isRateLimit)
    }

    // MARK: Caché incremental

    private static func thread(isResolved: Bool) -> [String: Any] {
        ["isResolved": isResolved, "comments": ["totalCount": 1, "nodes": [
            ["author": ["login": "yo", "__typename": "User"], "url": "https://github.com/x", "createdAt": StubGitHub.date(1)]
        ]]]
    }

    /// GitHub simulado cuyas PR cambian entre una carga y la siguiente.
    private final class Repository: @unchecked Sendable {
        var pulls: [[String: Any]] = []
        /// Lo que devuelve la consulta de las que han cambiado, si no es `pulls`.
        var changed: [[String: Any]]?
        var override: (StubRequest) -> StubResponse? = { _ in nil }

        func reply(_ request: StubRequest) -> StubResponse {
            if let response = override(request) { return response }
            if request.isOpenPage { return StubGitHub.openPage(pulls, total: pulls.count) }
            if request.isChanged { return StubGitHub.changed(request, from: changed ?? pulls) }
            return request.path == "/user" ? StubGitHub.user : .json([Any]())
        }
    }

    private var changedIDs: [[String]] { StubURLProtocol.requests.filter(\.isChanged).map(\.ids) }

    func testAReloadOnlyAsksForTheActivityThatChanged() async throws {
        let review: [String: Any] = [
            "author": ["login": "yo", "__typename": "User"], "state": "COMMENTED",
            "submittedAt": StubGitHub.date(1), "body": "", "url": "https://github.com/x", "commit": ["oid": "head"]
        ]
        let reviewed: [String: Any] = ["reviews": StubGitHub.connection([review])]
        let resolvable = { StubGitHub.pull(3, extra: ["reviewThreads": StubGitHub.connection([Self.thread(isResolved: $0)])]) }
        let repository = Repository()
        repository.pulls = [
            StubGitHub.pull(1, extra: reviewed), StubGitHub.pull(2), resolvable(false), StubGitHub.pull(4), StubGitHub.pull(5)
        ]
        let client = StubGitHub.client(repository.reply)
        let first = try await client.load(owner: "acme", repository: "project")
        XCTAssertFalse(openPages[0].isSummary)

        // La 1 solo cambia el CI; la 2 se actualiza; en la 3 se resuelve un hilo, que no
        // cambia `updatedAt`; la 4 tiene otro commit; la 5 se cierra y la 6 es nueva.
        repository.pulls = [
            StubGitHub.pull(1, extra: ["commits": ["nodes": [["commit": ["statusCheckRollup": ["state": "FAILURE"]]]]]]
                .merging(reviewed) { _, new in new }),
            StubGitHub.pull(2, extra: ["updatedAt": StubGitHub.date(90)].merging(reviewed) { _, new in new }),
            resolvable(true),
            StubGitHub.pull(4, extra: ["headRefOid": "otro"]),
            StubGitHub.pull(6)
        ]
        let second = try await client.load(owner: "acme", repository: "project", cache: first.cache)

        XCTAssertEqual(openPages.map(\.isSummary), [false, true])
        XCTAssertEqual(changedIDs, [["id-2", "id-3", "id-4", "id-6"]])
        XCTAssertEqual(second.items.map(\.id), [1, 2, 3, 4, 6])
        XCTAssertEqual(second.items[0].pullRequest.ciStatus, .failure)
        XCTAssertTrue(second.items[0].hasCurrentHeadReviewByMe, "La review sale de la caché")
        XCTAssertTrue(second.items[1].hasCurrentHeadReviewByMe)
        XCTAssertEqual(first.items[2].myComments, PullRequestFindings(total: 1, resolved: 0))
        XCTAssertEqual(second.items[2].myComments, PullRequestFindings(total: 1, resolved: 1))
        XCTAssertEqual(second.items[3].pullRequest.head?.sha, "otro")

        // Sin cambios no se pide ninguna.
        _ = try await client.load(owner: "acme", repository: "project", cache: second.cache)
        XCTAssertEqual(changedIDs.count, 1)
    }

    func testTheCacheOfAnotherRepositoryOrUserIsNotUsed() async throws {
        let repository = Repository()
        repository.pulls = [StubGitHub.pull(1)]
        let client = StubGitHub.client(repository.reply)
        let cache = try await client.load(owner: "acme", repository: "project").cache

        _ = try await client.load(owner: "acme", repository: "other", cache: cache)
        repository.override = { $0.path == "/user" ? .json(["login": "ana", "type": "User"]) : nil }
        _ = try await client.load(owner: "acme", repository: "project", cache: cache)

        XCTAssertEqual(openPages.map(\.isSummary), [false, false, false])
    }

    func testManyChangesAreRequestedInBatchesThatShrinkOnATimeout() async throws {
        let repository = Repository()
        repository.pulls = [StubGitHub.pull(1)]
        let client = StubGitHub.client(repository.reply)
        let cache = try await client.load(owner: "acme", repository: "project").cache

        repository.pulls = (1...13).map { StubGitHub.pull($0) }
        repository.override = { $0.isChanged && $0.ids.count > 5 ? StubResponse(status: 502) : nil }
        let items = try await client.load(owner: "acme", repository: "project", cache: cache).items

        XCTAssertEqual(items.map(\.id), Array(1...13))
        XCTAssertEqual(changedIDs.map(\.count), [10, 5, 5, 2])
    }

    func testAChangedPullRequestThatClosesOrCannotBeReadMeanwhile() async throws {
        let repository = Repository()
        repository.pulls = [StubGitHub.pull(1)]
        let client = StubGitHub.client(repository.reply)
        let cache = try await client.load(owner: "acme", repository: "project").cache

        repository.pulls = (1...3).map { StubGitHub.pull($0) }
        repository.changed = [StubGitHub.pull(2, extra: ["state": "MERGED"])]
        let items = try await client.load(owner: "acme", repository: "project", cache: cache).items

        XCTAssertEqual(items.map(\.id), [1, 3])
        XCTAssertTrue(restPaths.contains("/repos/acme/project/pulls/3/reviews"))
        XCTAssertFalse(restPaths.contains("/repos/acme/project/pulls/2/reviews"))
    }

    func testIncompleteActivityIsAskedForAgain() async throws {
        let repository = Repository()
        repository.pulls = [StubGitHub.pull(1)]
        let client = StubGitHub.client(repository.reply)

        // GitHub no dejó leer parte de las reviews.
        repository.override = { request in
            request.isOpenPage ? StubGitHub.openPage(repository.pulls, total: 1, errors: [
                ["message": "No", "path": ["repository", "pullRequests", "nodes", 0, "reviews", "nodes", 0]]
            ]) : nil
        }
        let partial = try await client.load(owner: "acme", repository: "project").cache
        XCTAssertTrue(partial.isEmpty)

        // Los hilos se dedujeron de los comentarios.
        repository.pulls = [StubGitHub.pull(1, isComplete: false)]
        repository.override = { request in
            if request.isThreads { return StubResponse(status: 500) }
            return request.path.hasSuffix("/pulls/1/comments") ? .json([StubGitHub.inlineComment(5, by: "yo")]) : nil
        }
        let approximate = try await client.load(owner: "acme", repository: "project").cache
        XCTAssertTrue(approximate.isEmpty)

        // Completada por REST sin problemas sí se guarda.
        repository.override = { _ in nil }
        let complete = try await client.load(owner: "acme", repository: "project").cache
        XCTAssertFalse(complete.isEmpty)
    }

    // MARK: Mergeadas

    func testTheMergedSearchSkipsKnownPullRequestsAndCompletesTheRestByRest() async throws {
        let merged: [String: Any] = ["state": "MERGED", "mergedAt": StubGitHub.date(9)]
        let nodes = [
            StubGitHub.pull(1, extra: merged),
            StubGitHub.pull(2, extra: merged),
            StubGitHub.pull(3, isComplete: false, extra: merged)
        ]
        let client = StubGitHub.client { request in
            if request.isSearch {
                guard request.pageSize == 5 else { return StubResponse(status: 502) }
                let search: [String: Any] = ["issueCount": 8, "nodes": nodes]
                return .json(["data": ["search": search]])
            }
            guard request.path.hasSuffix("/reviews") else { return .json([Any]()) }
            return .json([StubGitHub.review("APPROVED", by: "yo")])
        }

        let result = try await client.mergedPullRequests(
            owner: "acme", repository: "project", login: "yo",
            base: "develop", author: "ana", before: nil, skipping: [1]
        )

        XCTAssertEqual(result.items.map(\.id).sorted(), [2, 3])
        XCTAssertEqual(result.items.first { $0.id == 3 }?.myApprovalStatus, .approved)
        XCTAssertEqual(result.found.map(\.number), [1, 2, 3])
        XCTAssertEqual(result.totalCount, 8)
        XCTAssertEqual(
            StubURLProtocol.requests.first?.variables["query"] as? String,
            "is:pr is:merged repo:acme/project base:develop author:ana sort:updated-desc"
        )
    }

    func testOnlyTheOfferedBranchesAreReadFromEveryPage() async throws {
        let client = StubGitHub.client { request in
            if request.url.query?.contains("page=2") == true { return .json([["name": "release/2.0"]]) }
            let next = "https://api.github.com/repos/acme/project/branches?per_page=100&page=2"
            return .json([["name": "develop"], ["name": "main"]], headers: ["Link": "<\(next)>; rel=\"next\""])
        }

        let branches = try await client.offeredBranches(owner: "acme", repository: "project")

        XCTAssertEqual(branches, ["develop", "release/2.0"])
    }
}

/// La carga terminó bien cuando el test esperaba un error.
private struct UnexpectedSuccess: Error {}

/// Páginas que `load` ha ido mostrando.
@MainActor
private final class Shown {
    nonisolated init() {}
    var pages: [[Int]] = []
}
