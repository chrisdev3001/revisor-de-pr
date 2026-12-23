import Foundation

/// GitHub corta con un 502 o un 504 las consultas GraphQL que tardan demasiado:
/// la misma página se reintenta pidiendo menos PR.
enum GraphQLPageSize {
    static let fallbacks = [10, 5]

    /// Devuelve el resultado y el tamaño con el que funcionó, para seguir con él.
    static func retryingOnTimeout<T>(
        startingAt size: Int,
        _ request: (Int) async throws -> T
    ) async throws -> (T, Int) {
        var size = size
        while true {
            do {
                return (try await request(size), size)
            } catch GitHubError.server(let details) where [502, 504].contains(details.statusCode) {
                guard let smaller = fallbacks.first(where: { $0 < size }) else {
                    throw GitHubError.server(details)
                }
                size = smaller
            }
        }
    }
}

struct GitHubClient: Sendable {
    let token: String
    let baseURL: URL
    /// Los tests la sustituyen por una con respuestas simuladas.
    var session = URLSession.shared
    private static let maxConcurrentPulls = 6
    /// PR por consulta GraphQL. Mientras una página llegue llena se pide la
    /// siguiente; una página con menos (o vacía) indica que no hay más.
    static let pullRequestsPageSize = 10
    /// PR por página de la consulta ligera, que no trae la actividad.
    static let summaryPageSize = 30

    func currentUser() async throws -> GitHubUser {
        try await get("/user")
    }

    /// Repositorios a los que llega el token, primero los de actividad más reciente.
    /// `onPage` recibe los que van llegando: una organización puede tener miles.
    func repositories(onPage: @MainActor ([RepositoryName]) -> Void) async throws {
        var nextPath: String? = "/user/repos?per_page=100&sort=pushed"
        var names: [RepositoryName] = []
        while let path = nextPath {
            let (page, link): ([GitHubRepository], String?) = try await getPage(path)
            names += page.map { RepositoryName(owner: $0.owner.login, name: $0.name) }
            await onPage(names)
            nextPath = link
        }
    }

    /// Mis equipos como «organización/equipo» en minúsculas, o nil si no se pueden
    /// leer (falta permiso): la carga sigue sin saber si una petición es a mi equipo.
    private func currentUserTeams() async -> Set<String>? {
        guard let teams: [GitHubTeam] = try? await getAllPages("/user/teams?per_page=100") else { return nil }
        return Set(teams.flatMap(\.combinedSlugs).map { $0.lowercased() })
    }

    /// Con `cache` de una carga anterior solo se pide la actividad de las PR que han
    /// cambiado; lo demás (CI, conflictos, reviews pedidas…) se pide siempre. Devuelve
    /// la caché para la carga siguiente, solo con las PR que siguen abiertas.
    func load(
        owner: String,
        repository: String,
        cache: ActivityCache = ActivityCache(),
        onPage: @MainActor ([PullRequestItem], Int) -> Void = { _, _ in }
    ) async throws -> (login: String, items: [PullRequestItem], cache: ActivityCache) {
        let login = try await currentUser().login
        let fullName = "\(owner)/\(repository)"
        var newCache = ActivityCache(key: "\(baseURL.absoluteString)|\(fullName)|\(login)")
        let usesCache = cache.key == newCache.key && !cache.isEmpty
        // Solo PR abiertas: las aprobadas (también cerradas) se cargan aparte, mes a mes.
        var items: [PullRequestItem] = []
        var cursor: String? = nil
        var pageSize = usesCache ? Self.summaryPageSize : Self.pullRequestsPageSize
        var includesTeams = true
        // Se piden una sola vez, y solo si alguna PR espera a un equipo.
        var myTeams: Set<String>? = []
        var hasAskedForTeams = false

        /// Sin permiso para leer equipos GitHub puede rechazar toda la consulta: se
        /// repite sin ellos, y las siguientes ya no los piden.
        func requestingTeams(_ request: (Bool) async throws -> OpenPage) async throws -> OpenPage {
            do {
                return try await request(includesTeams)
            } catch let error as GitHubError where includesTeams && error.isGraphQLWithoutData {
                includesTeams = false
                return try await request(false)
            }
        }

        repeat {
            let page: OpenPage
            (page, pageSize) = try await GraphQLPageSize.retryingOnTimeout(startingAt: pageSize) { size in
                try await requestingTeams { includesTeams in
                    try await fetchOpenPullRequests(
                        owner: owner, repository: repository, cursor: cursor, pageSize: size,
                        includesTeams: includesTeams, includesActivity: !usesCache
                    )
                }
            }
            let nodes = page.connection.items
            if !hasAskedForTeams, nodes.contains(where: { $0.pullRequest.requestedTeams?.isEmpty == false }) {
                hasAskedForTeams = true
                myTeams = await currentUserTeams()
            }

            var loaded: [(pull: PullRequest, activity: PullRequestActivity)] = []
            var incomplete: [PullRequest] = []
            var canStore = !page.hasActivityErrors
            /// Reparte las PR recibidas con su actividad.
            func receive(_ page: OpenPage) {
                for node in page.connection.items {
                    if node.hasCompleteActivity {
                        loaded.append((page.pullRequest(node), node.activity))
                    } else {
                        incomplete.append(page.pullRequest(node))
                    }
                }
            }

            if usesCache {
                var changed: [GraphQLPullRequest] = []
                for node in nodes {
                    if let activity = cache.activity(of: node.number, stamp: node.activityStamp) {
                        loaded.append((page.pullRequest(node), activity))
                    } else {
                        changed.append(node)
                    }
                }
                var size = Self.pullRequestsPageSize
                var pending = changed[...]
                while !pending.isEmpty {
                    let details: OpenPage
                    (details, size) = try await GraphQLPageSize.retryingOnTimeout(startingAt: size) { size in
                        try await requestingTeams { includesTeams in
                            try await fetchPullRequests(ids: pending.prefix(size).compactMap(\.id), includesTeams: includesTeams)
                        }
                    }
                    let received = Set(details.connection.items.map(\.number))
                    // Lo que GitHub no devuelva se completa por REST.
                    incomplete += pending.prefix(size).filter { !received.contains($0.number) }.map(page.pullRequest)
                    // Puede haberse cerrado entre una consulta y la otra.
                    receive(details.onlyOpen)
                    canStore = canStore && !details.hasActivityErrors
                    pending = pending.dropFirst(size)
                }
            } else {
                receive(page)
            }
            // PR con más actividad de la que trae la consulta: se completan por REST.
            loaded += try await forEachConcurrently(incomplete) { pull in
                (pull, try await restActivity(of: pull.number, owner: owner, repository: repository))
            }

            // El sello es de antes de pedir la actividad: si algo cambia entre medias,
            // la próxima carga vuelve a pedirla.
            let stamps = Dictionary(nodes.map { ($0.number, $0.activityStamp) }) { first, _ in first }
            for (pull, activity) in loaded {
                items.append(PullRequestItem.open(
                    pull: pull, repository: fullName, login: login,
                    reviews: activity.reviews, issueComments: activity.issueComments,
                    inlineComments: activity.inlineComments, threads: activity.threads, myTeams: myTeams
                ))
                if canStore { newCache.store(activity, of: pull.number, stamp: stamps[pull.number] ?? nil) }
            }
            await onPage(items, max(page.connection.totalCount ?? 0, items.count))
            cursor = page.connection.nextCursor(pageSize: pageSize)
        } while cursor != nil
        return (login, items.sorted { $0.pullRequest.createdAt < $1.pullRequest.createdAt }, newCache)
    }

    /// PR abiertas de una consulta GraphQL, con lo que GitHub no dejó leer.
    private struct OpenPage {
        var connection: GraphQLConnection<GraphQLPullRequest>
        var errors: [GraphQLErrorMessage]

        /// Falta parte de la actividad: guardarla repetiría el hueco en cada carga.
        var hasActivityErrors: Bool { errors.contains(where: \.isAboutActivity) }

        var onlyOpen: OpenPage {
            OpenPage(
                connection: GraphQLConnection(
                    totalCount: nil, pageInfo: nil, nodes: connection.items.filter { $0.state == "OPEN" }
                ),
                errors: errors
            )
        }

        /// Datos parciales: GitHub deja en null lo que no pudo leer (p. ej. el CI sin permiso).
        func pullRequest(_ node: GraphQLPullRequest) -> PullRequest {
            var pull = node.pullRequest
            if pull.ciStatus == nil, let error = errors.first(where: { !$0.isAboutReviewRequests }) {
                pull.ciError = "GitHub no devolvió todos los datos: «\(error.message)»"
            }
            return pull
        }
    }

    /// Lo que se pide de cada PR, abierta o aprobada: datos básicos, reviews,
    /// comentarios e hilos (con `isResolved`).
    static let activityFragment = """
    fragment Activity on PullRequest {
      number title state createdAt updatedAt url isDraft baseRefName
      author { login __typename }
      labels(first: 100) { nodes { name } }
      milestone { title }
      reviews(first: 100) {
        totalCount
        pageInfo { hasNextPage endCursor }
        nodes { author { login __typename ... on User { name } } state submittedAt body url commit { oid } }
      }
      comments(first: 100) {
        totalCount
        pageInfo { hasNextPage endCursor }
        nodes { author { login __typename } url createdAt }
      }
      reviewThreads(first: 50) {
        pageInfo { hasNextPage endCursor }
        nodes {
          isResolved
          comments(first: 20) {
            totalCount
            nodes {
              databaseId url createdAt
              author { login __typename }
              replyTo { databaseId }
            }
          }
        }
      }
    }
    """

    /// Lo que cambia sin que cambie `updatedAt` (CI, conflictos) o solo tienen las PR abiertas.
    /// `includesTeams` pide el nombre de los equipos, que requiere permiso de la organización.
    private static func openFields(includesTeams: Bool) -> String { """
            additions deletions changedFiles
            mergeable mergeStateStatus headRefOid
            reviewRequests(first: 100) { nodes { requestedReviewer {
              __typename ... on User { login } \(includesTeams ? "... on Team { combinedSlug }" : "")
            } } }
            commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
    """ }

    /// De la actividad, solo lo que hace falta para saber si ha cambiado (`ActivityStamp`).
    private static let summaryFields = """
            id number title state createdAt updatedAt url isDraft baseRefName
            author { login __typename }
            labels(first: 100) { nodes { name } }
            milestone { title }
            reviews { totalCount }
            comments { totalCount }
            reviewThreads(first: 100) { pageInfo { hasNextPage endCursor } nodes { isResolved } }
    """

    /// Consulta GraphQL de solo lectura: una página de PR abiertas con su tamaño,
    /// conflictos, reviews solicitadas y el CI del último commit. Con `includesActivity`
    /// trae también las reviews, los comentarios y los hilos.
    static func openPullRequestsQuery(pageSize: Int, includesTeams: Bool, includesActivity: Bool = true) -> String { """
    query($owner: String!, $name: String!, $cursor: String) {
      repository(owner: $owner, name: $name) {
        pullRequests(states: OPEN, first: \(pageSize), after: $cursor,
                     orderBy: {field: CREATED_AT, direction: ASC}) {
          totalCount
          pageInfo { hasNextPage endCursor }
          nodes {
            \(includesActivity ? "...Activity" : summaryFields)
            \(openFields(includesTeams: includesTeams))
          }
        }
      }
    }
    """ + (includesActivity ? activityFragment : "") }

    /// Consulta GraphQL de solo lectura: las PR abiertas que han cambiado, con su actividad.
    static func changedPullRequestsQuery(includesTeams: Bool) -> String { """
    query($ids: [ID!]!) {
      nodes(ids: $ids) {
        ... on PullRequest {
          ...Activity
          \(openFields(includesTeams: includesTeams))
        }
      }
    }
    """ + activityFragment }

    /// Consulta GraphQL de solo lectura: una página de `pageSize`
    /// PR de la búsqueda de mergeadas (`MergedSearch.query`), con su actividad,
    /// quién la mergeó y cuándo. Se pagina con `updated:<` en la búsqueda, no con cursor.
    static func mergedPullRequestsQuery(pageSize: Int) -> String { """
    query($query: String!) {
      search(query: $query, type: ISSUE, first: \(pageSize)) {
        issueCount
        nodes { ... on PullRequest { ...Activity mergedAt mergedBy { login __typename } } }
      }
    }
    """ + activityFragment }

    private func fetchOpenPullRequests(
        owner: String,
        repository: String,
        cursor: String?,
        pageSize: Int,
        includesTeams: Bool,
        includesActivity: Bool
    ) async throws -> OpenPage {
        var variables: [String: Any] = ["owner": owner, "name": repository]
        if let cursor { variables["cursor"] = cursor }
        let payload = try JSONSerialization.data(withJSONObject: [
            "query": Self.openPullRequestsQuery(
                pageSize: pageSize, includesTeams: includesTeams, includesActivity: includesActivity
            ),
            "variables": variables
        ])
        let (data, http) = try await postGraphQL(payload)
        let response = try GraphQLPullRequestsResponse.decode(data)
        guard let connection = response.data?.repository?.pullRequests else {
            let errors = response.errors ?? []
            if errors.contains(where: { $0.type == "NOT_FOUND" }),
               !GitHubError.fromGraphQL(http, message: nil).isRateLimit {
                // La petición REST da el 404 real, con sus cabeceras (scopes del token).
                do {
                    _ = try await send("/repos/\(owner)/\(repository)")
                } catch GitHubError.notFound(let details) {
                    throw GitHubError.repositoryNotFound("\(owner)/\(repository)", details)
                }
            }
            throw GitHubError.fromGraphQL(http, message: errors.first?.message)
        }
        return OpenPage(connection: connection, errors: response.errors ?? [])
    }

    private func fetchPullRequests(ids: [String], includesTeams: Bool) async throws -> OpenPage {
        let payload = try JSONSerialization.data(withJSONObject: [
            "query": Self.changedPullRequestsQuery(includesTeams: includesTeams),
            "variables": ["ids": ids]
        ])
        let (data, http) = try await postGraphQL(payload)
        let response = try GraphQLNodesResponse.decode(data)
        guard let nodes = response.data?.nodes else {
            throw GitHubError.fromGraphQL(http, message: response.errors?.first?.message)
        }
        return OpenPage(
            connection: GraphQLConnection(totalCount: nil, pageInfo: nil, nodes: nodes),
            errors: response.errors ?? []
        )
    }

    /// Ejecuta `work` para cada PR, con `maxConcurrentPulls` a la vez.
    /// `onEach` recibe cuántas van terminadas.
    private func forEachConcurrently<T: Sendable>(
        _ pulls: [PullRequest],
        onEach: (Int) async -> Void = { _ in },
        _ work: @escaping @Sendable (PullRequest) async throws -> T
    ) async throws -> [T] {
        guard !pulls.isEmpty else { return [] }
        return try await withThrowingTaskGroup(of: T.self, returning: [T].self) { group in
            var nextIndex = 0
            var loaded: [T] = []
            while nextIndex < min(Self.maxConcurrentPulls, pulls.count) {
                let pull = pulls[nextIndex]
                nextIndex += 1
                group.addTask { try await work(pull) }
            }
            while let value = try await group.next() {
                loaded.append(value)
                await onEach(loaded.count)
                if nextIndex < pulls.count {
                    let pull = pulls[nextIndex]
                    nextIndex += 1
                    group.addTask { try await work(pull) }
                }
            }
            return loaded
        }
    }

    /// Actividad de una PR pedida por REST, para las que no cupieron en la consulta GraphQL.
    private func restActivity(
        of number: Int,
        owner: String,
        repository: String
    ) async throws -> PullRequestActivity {
        async let reviewsTask: [GitHubReview] = getAllPages(
            "/repos/\(owner)/\(repository)/pulls/\(number)/reviews?per_page=100"
        )
        async let issueCommentsTask: [GitHubComment] = getAllPages(
            "/repos/\(owner)/\(repository)/issues/\(number)/comments?per_page=100"
        )
        async let inlineCommentsTask: [GitHubComment] = getAllPages(
            "/repos/\(owner)/\(repository)/pulls/\(number)/comments?per_page=100"
        )
        let (reviews, conversation, codeComments) = try await (reviewsTask, issueCommentsTask, inlineCommentsTask)
        let (threads, isApproximate) = try await reviewThreads(
            owner: owner, repository: repository, number: number, inlineComments: codeComments
        )
        return PullRequestActivity(
            reviews: reviews, issueComments: conversation, inlineComments: codeComments,
            threads: threads, hasApproximateThreads: isApproximate
        )
    }

    /// Hilos de review. Si GraphQL falla (salvo rate limit o 401) se aproximan
    /// con los comentarios en línea, sin saber si están resueltos.
    private func reviewThreads(
        owner: String,
        repository: String,
        number: Int,
        inlineComments: [GitHubComment]
    ) async throws -> (threads: [ReviewThreadInfo], isApproximate: Bool) {
        guard !inlineComments.isEmpty else { return ([], false) }
        do {
            return (try await fetchReviewThreads(owner: owner, repository: repository, number: number), false)
        } catch let error as GitHubError where error.isRateLimit || error.isUnauthorized {
            throw error
        } catch {
            return (PullRequestFindings.threads(from: inlineComments), true)
        }
    }

    private func fetchReviewThreads(
        owner: String,
        repository: String,
        number: Int
    ) async throws -> [ReviewThreadInfo] {
        // Consulta GraphQL de solo lectura: la API REST no expone `isResolved` en hilos de review.
        let query = """
        query($owner: String!, $name: String!, $number: Int!, $cursor: String) {
          repository(owner: $owner, name: $name) {
            pullRequest(number: $number) {
              reviewThreads(first: 100, after: $cursor) {
                pageInfo {
                  hasNextPage
                  endCursor
                }
                nodes {
                  isResolved
                  comments(first: 1) {
                    totalCount
                    nodes {
                      author {
                        login
                        __typename
                      }
                    }
                  }
                }
              }
            }
          }
        }
        """
        var threads: [ReviewThreadInfo] = []
        var cursor: String? = nil

        while true {
            var variables: [String: Any] = [
                "owner": owner,
                "name": repository,
                "number": number
            ]
            if let cursor {
                variables["cursor"] = cursor
            }
            let payload = try JSONSerialization.data(withJSONObject: [
                "query": query,
                "variables": variables
            ])
            let (data, http) = try await postGraphQL(payload)
            let response = try JSONDecoder().decode(GraphQLReviewThreadsResponse.self, from: data)
            if let firstError = response.errors?.first, response.data?.repository?.pullRequest == nil {
                throw GitHubError.fromGraphQL(http, message: firstError.message)
            }
            guard let connection = response.data?.repository?.pullRequest?.reviewThreads else {
                break
            }
            for node in connection.nodes.compactMap({ $0 }) {
                let author = node.comments.nodes.compactMap({ $0 }).first?.author
                threads.append(ReviewThreadInfo(
                    rootAuthorLogin: author?.login,
                    rootAuthorIsBot: author?.typename == "Bot",
                    isResolved: node.isResolved,
                    commentCount: node.comments.totalCount
                ))
            }
            if connection.pageInfo.hasNextPage, let nextCursor = connection.pageInfo.endCursor {
                cursor = nextCursor
            } else {
                break
            }
        }
        return threads
    }

    /// Una página de PR mergeadas en `base` (de `author`, o de todos si es nil),
    /// actualizadas antes de `before`. `items` trae las de la página sin las de
    /// `skipping` y `found`, todas las de la página.
    func mergedPullRequests(
        owner: String,
        repository: String,
        login: String,
        base: String,
        author: String?,
        before: Date?,
        skipping: Set<Int>
    ) async throws -> (items: [PullRequestItem], found: [(number: Int, updatedAt: Date)], totalCount: Int) {
        let query = MergedSearch.query(
            owner: owner, repository: repository, base: base, author: author, before: before
        )
        let fullName = "\(owner)/\(repository)"
        let (page, _) = try await GraphQLPageSize.retryingOnTimeout(startingAt: MergedSearch.pageSize) { size in
            try await search(Self.mergedPullRequestsQuery(pageSize: size), variables: ["query": query])
        }

        var items: [PullRequestItem] = []
        var incomplete: [PullRequest] = []
        for node in page.items where !skipping.contains(node.number) {
            if node.hasCompleteActivity {
                items.append(PullRequestItem.merged(
                    pull: node.pullRequest, repository: fullName, login: login,
                    reviews: node.reviewList, issueComments: node.issueComments,
                    inlineComments: node.inlineComments, threads: node.threads
                ))
            } else {
                incomplete.append(node.pullRequest)
            }
        }
        // PR con más actividad de la que trae una página: se completan por REST.
        items += try await forEachConcurrently(incomplete) { pull in
            let activity = try await restActivity(of: pull.number, owner: owner, repository: repository)
            return PullRequestItem.merged(
                pull: pull, repository: fullName, login: login,
                reviews: activity.reviews, issueComments: activity.issueComments,
                inlineComments: activity.inlineComments, threads: activity.threads
            )
        }
        let found = page.items.map { (number: $0.number, updatedAt: $0.updatedAt ?? $0.createdAt) }
        return (items, found, page.totalCount ?? found.count)
    }

    /// Nombres de las ramas `develop` y `release/*` del repositorio (REST, solo lectura).
    func offeredBranches(owner: String, repository: String) async throws -> [String] {
        let branches: [GitHubBranch] = try await getAllPages(
            "/repos/\(owner)/\(repository)/branches?per_page=100"
        )
        return branches.map(\.name).filter(MergedSearch.isOfferedBranch)
    }

    private func search(
        _ graphQLQuery: String,
        variables: [String: Any]
    ) async throws -> GraphQLConnection<GraphQLPullRequest> {
        let payload = try JSONSerialization.data(withJSONObject: [
            "query": graphQLQuery,
            "variables": variables
        ])
        let (data, http) = try await postGraphQL(payload)
        let response = try GraphQLSearchResponse.decode(data)
        guard let search = response.data?.search else {
            throw GitHubError.fromGraphQL(http, message: response.errors?.first?.message)
        }
        return search.connection
    }

    private func postGraphQL(_ body: Data) async throws -> (Data, HTTPURLResponse) {
        guard let url = GitHubAPI.graphQLURL(base: baseURL) else { throw GitHubError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // `mergeStateStatus` fue una vista previa; en GitHub Enterprise Server antiguos aún lo es.
        request.setValue(
            "application/vnd.github+json, application/vnd.github.merge-info-preview+json",
            forHTTPHeaderField: "Accept"
        )
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GitHubError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw GitHubError.from(http, body: data)
        }
        return (data, http)
    }

    private func send(_ path: String) async throws -> (Data, HTTPURLResponse) {
        guard let url = GitHubAPI.url(for: path, base: baseURL) else { throw GitHubError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        // GitHub deja reutilizar cada respuesta durante un minuto: sin esto, actualizar
        // podría traer datos viejos. `URLSession` ya añade `If-None-Match` y, si nada
        // cambió, la respuesta (304) no gasta cuota.
        request.cachePolicy = .reloadRevalidatingCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GitHubError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw GitHubError.from(http, body: data)
        }
        return (data, http)
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        let (data, http) = try await send(path)
        return try GitHubResponse.decode(T.self, from: data, http: http)
    }

    private func getAllPages<T: Decodable>(_ path: String) async throws -> [T] {
        var nextPath: String? = path
        var values: [T] = []
        while let currentPath = nextPath {
            let (page, link): ([T], String?) = try await getPage(currentPath)
            values.append(contentsOf: page)
            nextPath = link
        }
        return values
    }

    private func getPage<T: Decodable>(_ path: String) async throws -> ([T], String?) {
        let (data, http) = try await send(path)
        return (try GitHubResponse.decode([T].self, from: data, http: http), nextPage(http))
    }

    private func nextPage(_ http: HTTPURLResponse) -> String? {
        let links = (http.value(forHTTPHeaderField: "Link") ?? "").components(separatedBy: ",")
        return links.first { $0.contains("rel=\"next\"") }
            .flatMap { $0.firstMatch(of: /<([^>]+)>/)?.1 }
            .map(String.init)
    }
}
