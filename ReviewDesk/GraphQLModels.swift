import Foundation

/// Error de una respuesta GraphQL.
struct GraphQLErrorMessage: Decodable {
    /// Un campo o la posición en una lista.
    enum PathComponent: Decodable, Equatable {
        case field(String), index(Int)

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let index = try? container.decode(Int.self) {
                self = .index(index)
            } else {
                self = .field(try container.decode(String.self))
            }
        }
    }

    let message: String
    let type: String?
    let path: [PathComponent]?

    /// Falta permiso para ver a quién se pidió review: no afecta al resto de datos.
    var isAboutReviewRequests: Bool { path?.contains(.field("reviewRequests")) ?? false }

    /// Falta parte de las reviews, los comentarios o los hilos.
    var isAboutActivity: Bool {
        ["reviews", "comments", "reviewThreads"].contains { path?.contains(.field($0)) ?? false }
    }
}

struct GraphQLPageInfo: Decodable {
    let hasNextPage: Bool
    let endCursor: String?
}

/// Conexión GraphQL: los campos que la consulta no pide quedan en nil.
struct GraphQLConnection<Node: Decodable>: Decodable {
    let totalCount: Int?
    let pageInfo: GraphQLPageInfo?
    let nodes: [Node?]?

    var items: [Node] { (nodes ?? []).compactMap { $0 } }
    var hasMore: Bool { pageInfo?.hasNextPage ?? false }

    /// Cursor de la página siguiente, solo si esta llegó llena: una página con
    /// menos elementos (o vacía) indica que ya no hay más.
    func nextCursor(pageSize: Int) -> String? {
        guard (nodes ?? []).count >= pageSize else { return nil }
        return pageInfo?.endCursor
    }
}

/// Autor GraphQL. Los bots llegan sin el sufijo «[bot]» que usa REST; se
/// añade para que las reglas (p. ej. `dependabot[bot]`) sigan funcionando.
struct GraphQLActor: Decodable {
    let login: String
    let typename: String?
    let name: String?

    enum CodingKeys: String, CodingKey {
        case login, name
        case typename = "__typename"
    }

    var user: GitHubUser {
        let isBot = typename == "Bot"
        let restLogin = isBot && !login.lowercased().hasSuffix("[bot]") ? login + "[bot]" : login
        return GitHubUser(login: restLogin, type: typename, name: name)
    }
}

/// Una PR abierta tal como la devuelve `GitHubClient.openPullRequestsQuery`.
struct GraphQLPullRequest: Decodable {
    struct Name: Decodable { let name: String }
    struct RequestedReviewer: Decodable {
        let typename: String?
        let login: String?
        let combinedSlug: String?

        enum CodingKeys: String, CodingKey {
            case login, combinedSlug
            case typename = "__typename"
        }
    }
    struct ReviewRequest: Decodable {
        let requestedReviewer: RequestedReviewer?

        /// GitHub no dice a quién (null) o solo que es un equipo.
        var isUnreadable: Bool {
            guard let requestedReviewer else { return true }
            return requestedReviewer.typename == "Team" && requestedReviewer.combinedSlug == nil
        }
    }
    struct CommitRef: Decodable { let oid: String }
    struct Review: Decodable {
        let author: GraphQLActor?
        let state: String
        let submittedAt: Date?
        let body: String?
        let url: URL?
        let commit: CommitRef?
    }
    struct DatabaseId: Decodable { let databaseId: Int? }
    struct Comment: Decodable {
        let databaseId: Int?
        let author: GraphQLActor?
        let url: URL?
        let createdAt: Date?
        let replyTo: DatabaseId?
    }
    struct Thread: Decodable {
        let isResolved: Bool
        let comments: GraphQLConnection<Comment>?
    }
    struct Rollup: Decodable { let state: String }
    struct Commit: Decodable { let statusCheckRollup: Rollup? }
    struct CommitNode: Decodable { let commit: Commit? }

    /// Solo lo pide la consulta ligera, para pedir después las que han cambiado.
    let id: String?
    let number: Int
    let title: String
    let state: String
    let createdAt: Date
    let updatedAt: Date?
    let url: URL
    let isDraft: Bool
    let additions: Int?
    let deletions: Int?
    let changedFiles: Int?
    let mergeable: String?
    let mergeStateStatus: String?
    let headRefOid: String?
    let author: GraphQLActor?
    let labels: GraphQLConnection<Name>?
    let milestone: GitHubMilestone?
    let reviewRequests: GraphQLConnection<ReviewRequest>?
    let reviews: GraphQLConnection<Review>?
    let comments: GraphQLConnection<Comment>?
    let reviewThreads: GraphQLConnection<Thread>?
    let commits: GraphQLConnection<CommitNode>?
    /// Solo los pide la búsqueda de mergeadas (`mergedPullRequestsQuery`).
    let mergedAt: Date?
    let mergedBy: GraphQLActor?
    let baseRefName: String?

    /// `statusCheckRollup` junta commit statuses y check runs.
    static func ciStatus(rollupState: String?) -> CIStatus? {
        switch rollupState {
        case "SUCCESS": .success
        case "FAILURE": .failure
        case "ERROR": .error
        case "PENDING", "EXPECTED": .pending
        default: nil
        }
    }

    /// Equivalente al `mergeable_state` de REST («dirty», «clean», «behind»…).
    static func mergeableState(mergeStateStatus: String?, mergeable: String?) -> String? {
        if mergeable == "CONFLICTING" { return "dirty" }
        return mergeStateStatus?.lowercased()
    }

    var rollupState: String? {
        commits?.items.last?.commit?.statusCheckRollup?.state
    }

    var pullRequest: PullRequest {
        PullRequest(
            number: number,
            title: title,
            // REST solo distingue «open» y «closed»: una PR mergeada está «closed».
            state: state == "MERGED" ? "closed" : state.lowercased(),
            createdAt: createdAt,
            updatedAt: updatedAt,
            user: author?.user ?? GitHubUser(login: "ghost", type: nil),
            htmlUrl: url,
            draft: isDraft,
            additions: additions,
            deletions: deletions,
            changedFiles: changedFiles,
            mergeableState: Self.mergeableState(mergeStateStatus: mergeStateStatus, mergeable: mergeable),
            head: headRefOid.map(PullHead.init(sha:)),
            labels: labels?.items.map { GitHubLabel(name: $0.name) } ?? [],
            milestone: milestone,
            requestedReviewers: reviewRequests?.items.compactMap { request in
                request.requestedReviewer?.login.map { GitHubUser(login: $0, type: "User") }
            },
            requestedTeams: reviewRequests?.items.compactMap { $0.requestedReviewer?.combinedSlug },
            unreadableReviewRequests: reviewRequests?.items.filter(\.isUnreadable).count,
            ciStatus: Self.ciStatus(rollupState: rollupState),
            mergedAt: mergedAt,
            mergedBy: mergedBy?.user,
            baseRefName: baseRefName
        )
    }

    var reviewList: [GitHubReview] {
        (reviews?.items ?? []).map { review in
            GitHubReview(
                user: review.author?.user,
                state: review.state,
                submittedAt: review.submittedAt,
                commitId: review.commit?.oid,
                body: review.body,
                htmlUrl: review.url
            )
        }
    }

    var issueComments: [GitHubComment] {
        (comments?.items ?? []).map { comment in
            GitHubComment(user: comment.author?.user, htmlUrl: comment.url, createdAt: comment.createdAt)
        }
    }

    /// Comentarios en línea, sacados de los hilos de review.
    var inlineComments: [GitHubComment] {
        (reviewThreads?.items ?? []).flatMap { thread in
            (thread.comments?.items ?? []).map { comment in
                GitHubComment(
                    id: comment.databaseId,
                    inReplyToId: comment.replyTo?.databaseId,
                    user: comment.author?.user,
                    htmlUrl: comment.url,
                    createdAt: comment.createdAt
                )
            }
        }
    }

    var threads: [ReviewThreadInfo] {
        (reviewThreads?.items ?? []).map { thread in
            let root = thread.comments?.items.first?.author
            return ReviewThreadInfo(
                rootAuthorLogin: root?.user.login,
                rootAuthorIsBot: root?.typename == "Bot",
                isResolved: thread.isResolved,
                commentCount: thread.comments?.totalCount ?? thread.comments?.items.count ?? 0
            )
        }
    }

    var activity: PullRequestActivity {
        PullRequestActivity(
            reviews: reviewList, issueComments: issueComments, inlineComments: inlineComments, threads: threads
        )
    }

    /// Nil si falta algún dato o hay hilos que no cupieron: no se podría saber si ha cambiado.
    var activityStamp: ActivityStamp? {
        guard let updatedAt, let headRefOid, let reviewCount = reviews?.totalCount,
              let commentCount = comments?.totalCount, let reviewThreads, !reviewThreads.hasMore else { return nil }
        return ActivityStamp(
            updatedAt: updatedAt, head: headRefOid, reviewCount: reviewCount, commentCount: commentCount,
            resolvedThreads: reviewThreads.items.map(\.isResolved)
        )
    }

    /// Falso si alguna lista quedó cortada (o no llegó): esas PR se completan por REST.
    var hasCompleteActivity: Bool {
        guard let reviews, let comments, let reviewThreads,
              !reviews.hasMore, !comments.hasMore, !reviewThreads.hasMore else { return false }
        return reviewThreads.items.allSatisfy { thread in
            guard let threadComments = thread.comments else { return false }
            return threadComments.items.count >= (threadComments.totalCount ?? 0)
        }
    }
}

/// Respuesta de una página de PR abiertas.
struct GraphQLPullRequestsResponse: Decodable {
    struct DataPayload: Decodable {
        struct Repository: Decodable {
            let pullRequests: GraphQLConnection<GraphQLPullRequest>
        }
        let repository: Repository?
    }
    let data: DataPayload?
    let errors: [GraphQLErrorMessage]?

    static func decode(_ data: Data) throws -> GraphQLPullRequestsResponse {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: data)
    }
}

/// Respuesta de `GitHubClient.changedPullRequestsQuery`: null en las que no se pueden leer.
struct GraphQLNodesResponse: Decodable {
    struct DataPayload: Decodable { let nodes: [GraphQLPullRequest?]? }
    let data: DataPayload?
    let errors: [GraphQLErrorMessage]?

    static func decode(_ data: Data) throws -> GraphQLNodesResponse {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: data)
    }
}

/// Respuesta de una página de `search` (o solo su recuento).
struct GraphQLSearchResponse: Decodable {
    struct DataPayload: Decodable {
        struct Search: Decodable {
            let issueCount: Int
            let pageInfo: GraphQLPageInfo?
            let nodes: [GraphQLPullRequest?]?

            var connection: GraphQLConnection<GraphQLPullRequest> {
                GraphQLConnection(totalCount: issueCount, pageInfo: pageInfo, nodes: nodes)
            }
        }
        let search: Search?
    }
    let data: DataPayload?
    let errors: [GraphQLErrorMessage]?

    static func decode(_ data: Data) throws -> GraphQLSearchResponse {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: data)
    }
}

struct GraphQLReviewThreadsResponse: Decodable {
    struct DataPayload: Decodable {
        struct Repository: Decodable {
            struct PullRequestNode: Decodable {
                struct Connection: Decodable {
                    struct PageInfo: Decodable {
                        let hasNextPage: Bool
                        let endCursor: String?
                    }
                    struct ThreadNode: Decodable {
                        struct CommentsConnection: Decodable {
                            struct CommentNode: Decodable {
                                struct Author: Decodable {
                                    let login: String
                                    let typename: String?

                                    enum CodingKeys: String, CodingKey {
                                        case login
                                        case typename = "__typename"
                                    }
                                }
                                let author: Author?
                            }
                            let totalCount: Int
                            let nodes: [CommentNode?]
                        }
                        let isResolved: Bool
                        let comments: CommentsConnection
                    }
                    let pageInfo: PageInfo
                    let nodes: [ThreadNode?]
                }
                let reviewThreads: Connection
            }
            let pullRequest: PullRequestNode?
        }
        let repository: Repository?
    }
    let data: DataPayload?
    let errors: [GraphQLErrorMessage]?
}
