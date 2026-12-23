import SwiftUI

enum CIStatus: String, Decodable {
    case success, failure, pending, error
    var label: String {
        switch self {
        case .success: "CI verde"
        case .failure, .error: "CI fallido"
        case .pending: "CI pendiente"
        }
    }
    var symbol: String {
        switch self {
        case .success: "checkmark.circle.fill"
        case .failure, .error: "xmark.circle.fill"
        case .pending: "clock"
        }
    }
    var color: Color {
        switch self {
        case .success: .green
        case .failure, .error: .red
        case .pending: .orange
        }
    }
}

struct PullRequest: Decodable {
    let number: Int
    let title: String
    let state: String
    let createdAt: Date
    let updatedAt: Date?
    let user: GitHubUser
    let htmlUrl: URL
    let draft: Bool
    let additions: Int?
    let deletions: Int?
    let changedFiles: Int?
    let mergeableState: String?
    let head: PullHead?
    let labels: [GitHubLabel]
    let milestone: GitHubMilestone?
    let requestedReviewers: [GitHubUser]?
    /// Equipos a los que se ha pedido review, como «organización/equipo».
    var requestedTeams: [String]? = nil
    /// Peticiones que GitHub no deja leer: un equipo, sin permiso para ver cuál.
    var unreadableReviewRequests: Int? = nil
    var ciStatus: CIStatus?
    var ciError: String?
    /// Solo en «Mergeadas»: cuándo se mergeó, quién lo hizo y en qué rama.
    var mergedAt: Date? = nil
    var mergedBy: GitHubUser? = nil
    var baseRefName: String? = nil
}

struct PullHead: Decodable { let sha: String }

struct GitHubUser: Decodable {
    let login: String
    let type: String?
    /// Nombre visible del perfil; solo lo trae GraphQL y puede faltar.
    var name: String? = nil
}

/// Equipo del usuario conectado (`GET /user/teams`).
struct GitHubTeam: Decodable {
    struct Parent: Decodable { let slug: String }
    let slug: String
    let organization: GitHubUser
    let parent: Parent?

    /// Este equipo y el que lo contiene: una petición al de arriba también me llega.
    var combinedSlugs: [String] {
        ([slug] + [parent?.slug].compactMap { $0 }).map { "\(organization.login)/\($0)" }
    }
}
struct GitHubLabel: Decodable { let name: String }
struct GitHubMilestone: Decodable, Hashable { let title: String }

struct GitHubReview: Decodable {
    let user: GitHubUser?
    let state: String
    let submittedAt: Date?
    let commitId: String?
    let body: String?
    let htmlUrl: URL?

    init(
        user: GitHubUser?,
        state: String,
        submittedAt: Date?,
        commitId: String?,
        body: String? = nil,
        htmlUrl: URL? = nil
    ) {
        self.user = user
        self.state = state
        self.submittedAt = submittedAt
        self.commitId = commitId
        self.body = body
        self.htmlUrl = htmlUrl
    }
}

struct GitHubComment: Decodable {
    let id: Int?
    let inReplyToId: Int?
    let user: GitHubUser?
    let htmlUrl: URL?
    let createdAt: Date?

    init(
        id: Int? = nil,
        inReplyToId: Int? = nil,
        user: GitHubUser?,
        htmlUrl: URL? = nil,
        createdAt: Date? = nil
    ) {
        self.id = id
        self.inReplyToId = inReplyToId
        self.user = user
        self.htmlUrl = htmlUrl
        self.createdAt = createdAt
    }
}

struct GitHubBranch: Decodable { let name: String }

/// Repositorio al que llega el token (`GET /user/repos`).
struct GitHubRepository: Decodable {
    let name: String
    let owner: GitHubUser
}
