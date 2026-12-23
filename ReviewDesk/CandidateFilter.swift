import Foundation

enum DraftFilter: String, CaseIterable, Identifiable, Codable {
    case readyOnly
    case draftOnly
    case all

    var id: String { rawValue }
    var title: String {
        switch self {
        case .readyOnly: "Abiertos"
        case .draftOnly: "Draft"
        case .all: "Todos"
        }
    }
}

enum MilestoneFilter: Hashable, Codable {
    case all
    case none
    case titled(String)
}

enum CandidateSortOrder: String, CaseIterable, Identifiable, Codable {
    /// De mayor a menor `recommendationScore`; en empate, primero la más antigua.
    case recommended
    case createdOldestFirst
    case createdNewestFirst
    case updatedNewestFirst
    case updatedOldestFirst
    case approvedNewestFirst
    case approvedOldestFirst

    /// Solo «Mergeadas» ordena por fecha de merge (`approved…`).
    static let openOptions: [CandidateSortOrder] = [
        .createdOldestFirst, .createdNewestFirst, .updatedNewestFirst, .updatedOldestFirst
    ]
    /// Solo «Para revisar» ordena por recomendación.
    static let candidateOptions: [CandidateSortOrder] = [.recommended] + openOptions
    static let approvedOptions: [CandidateSortOrder] = [.approvedNewestFirst, .approvedOldestFirst] + openOptions

    var id: String { rawValue }
    var title: String {
        switch self {
        case .recommended: "Recomendadas"
        case .createdOldestFirst: "Creación: más antiguas"
        case .createdNewestFirst: "Creación: más recientes"
        case .updatedNewestFirst: "Actualización: más recientes"
        case .updatedOldestFirst: "Actualización: más antiguas"
        case .approvedNewestFirst: "Merge: más recientes"
        case .approvedOldestFirst: "Merge: más antiguas"
        }
    }

    var isAscending: Bool {
        switch self {
        case .recommended, .createdOldestFirst, .updatedOldestFirst, .approvedOldestFirst: true
        case .createdNewestFirst, .updatedNewestFirst, .approvedNewestFirst: false
        }
    }

    var usesUpdatedDate: Bool {
        switch self {
        case .updatedNewestFirst, .updatedOldestFirst: true
        case .recommended, .createdOldestFirst, .createdNewestFirst,
             .approvedNewestFirst, .approvedOldestFirst: false
        }
    }

    var usesApprovalDate: Bool {
        self == .approvedNewestFirst || self == .approvedOldestFirst
    }

    func date(for item: PullRequestItem) -> Date {
        switch self {
        case .recommended, .createdOldestFirst, .createdNewestFirst:
            item.pullRequest.createdAt
        case .updatedNewestFirst, .updatedOldestFirst:
            item.pullRequest.updatedAt ?? item.pullRequest.createdAt
        case .approvedNewestFirst, .approvedOldestFirst:
            item.date
        }
    }
}

/// Apartados de «Comentadas» cuando se pide poner algo arriba, en su orden.
enum CommentedGroup: Int, CaseIterable, Identifiable {
    case lostApproval, myTurn, rest

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .lostApproval: "Approve perdido"
        case .myTurn: "Te toca"
        case .rest: "Resto comentadas"
        }
    }
}

struct CandidateFilter: Equatable, Codable {
    static let mineDefault = CandidateFilter(draftFilter: .all, sortOrder: .createdNewestFirst)
    static let commentedDefault = CandidateFilter(draftFilter: .all, sortOrder: .createdNewestFirst)
    static let approvedDefault = CandidateFilter(draftFilter: .all, sortOrder: .approvedNewestFirst)

    var author: String?
    var milestone: MilestoneFilter = .all
    var draftFilter: DraftFilter = .readyOnly
    var sortOrder: CandidateSortOrder = .createdOldestFirst
    var prioritizeLostApproval = false
    var prioritizeMyTurn = false
    /// Texto que debe contener el título, en cualquier parte (como LIKE %texto%); vacío = todas.
    var titlePrefix = ""

    func matchesTitle(_ pullRequest: PullRequest) -> Bool {
        let prefix = titlePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty else { return true }
        return pullRequest.title.range(of: prefix, options: .caseInsensitive) != nil
    }

    func hasActiveFilters(
        defaultDraft: DraftFilter = .readyOnly,
        defaultSort: CandidateSortOrder = .createdOldestFirst
    ) -> Bool {
        author != nil
            || milestone != .all
            || !titlePrefix.isEmpty
            || draftFilter != defaultDraft
            || sortOrder != defaultSort
            || prioritizeLostApproval
            || prioritizeMyTurn
    }

    func matchesDraft(_ pullRequest: PullRequest) -> Bool {
        switch draftFilter {
        case .readyOnly: !pullRequest.draft
        case .draftOnly: pullRequest.draft
        case .all: true
        }
    }

    func matchesAuthor(_ pullRequest: PullRequest) -> Bool {
        guard let author else { return true }
        return pullRequest.user.login.caseInsensitiveCompare(author) == .orderedSame
    }

    func matchesMilestone(_ pullRequest: PullRequest) -> Bool {
        switch milestone {
        case .all:
            true
        case .none:
            pullRequest.milestone == nil
        case .titled(let title):
            pullRequest.milestone?.title.localizedCaseInsensitiveCompare(title) == .orderedSame
        }
    }

    /// Hay un filtro que puede dejar fuera PR de «Aprobadas» (el orden no cuenta).
    var narrowsApproved: Bool { author != nil || milestone != .all || !titlePrefix.isEmpty }

    func applyToApproved(to items: [PullRequestItem]) -> [PullRequestItem] {
        let filtered = items.filter { item in
            matchesAuthor(item.pullRequest) && matchesMilestone(item.pullRequest)
                && matchesTitle(item.pullRequest)
        }
        return sort(filtered)
    }

    func lostApprovalCount(in items: [PullRequestItem]) -> Int {
        applyToCommented(to: items).filter(\.hasLostMyApproval).count
    }

    func myTurnCount(in items: [PullRequestItem]) -> Int {
        applyToCommented(to: items).filter(\.isMyTurn).count
    }

    /// Apartado de una PR de «Comentadas» según lo que se haya pedido poner arriba.
    func commentedGroup(of item: PullRequestItem) -> CommentedGroup {
        if prioritizeLostApproval && item.hasLostMyApproval { return .lostApproval }
        if prioritizeMyTurn && item.isMyTurn { return .myTurn }
        return .rest
    }

    func apply(to items: [PullRequestItem]) -> [PullRequestItem] {
        let filtered = items.filter { item in
            item.isCandidate(draftFilter: draftFilter)
                && matchesAuthor(item.pullRequest)
                && matchesMilestone(item.pullRequest)
                && matchesTitle(item.pullRequest)
        }
        return sort(filtered)
    }

    /// «12 ocultas: 5 por CI, 4 por conflictos, 3 por reglas», o nil si no hay.
    /// Cuenta solo las que cumplen el autor, el milestone y el título elegidos: así,
    /// buscar una PR que no aparece dice por qué.
    func hiddenSummary(in items: [PullRequestItem]) -> String? {
        let reasons = items
            .filter { matchesAuthor($0.pullRequest) && matchesMilestone($0.pullRequest) && matchesTitle($0.pullRequest) }
            .compactMap { $0.exclusion(draftFilter: draftFilter)?.summary }
        guard !reasons.isEmpty else { return nil }
        let detail = Dictionary(grouping: reasons) { $0 }
            .map { (reason: $0.key, count: $0.value.count) }
            .sorted { ($1.count, $0.reason) < ($0.count, $1.reason) }
            .map { "\($0.count) \($0.reason)" }
            .joined(separator: ", ")
        return "\(reasons.count) \(reasons.count == 1 ? "oculta" : "ocultas"): \(detail)"
    }

    func applyToCommented(to items: [PullRequestItem]) -> [PullRequestItem] {
        let filtered = items.filter { item in
            item.belongsInCommented
                && matchesDraft(item.pullRequest)
                && matchesAuthor(item.pullRequest)
                && matchesMilestone(item.pullRequest)
                && matchesTitle(item.pullRequest)
        }
        return sort(filtered) { commentedGroup(of: $0).rawValue }
    }

    func applyToMine(to items: [PullRequestItem]) -> [PullRequestItem] {
        let filtered = items.filter { item in
            item.belongsInMine
                && matchesDraft(item.pullRequest)
                && matchesAuthor(item.pullRequest)
                && matchesMilestone(item.pullRequest)
                && matchesTitle(item.pullRequest)
        }
        return sort(filtered)
    }

    /// `group`: las de menor valor van antes, sea cual sea el orden elegido.
    private func sort(
        _ items: [PullRequestItem],
        group: (PullRequestItem) -> Int = { _ in 0 }
    ) -> [PullRequestItem] {
        items.sorted { lhs, rhs in
            if group(lhs) != group(rhs) { return group(lhs) < group(rhs) }
            if sortOrder == .recommended && lhs.recommendationScore != rhs.recommendationScore {
                return lhs.recommendationScore > rhs.recommendationScore
            }
            let lhsDate = sortOrder.date(for: lhs)
            let rhsDate = sortOrder.date(for: rhs)
            if lhsDate != rhsDate {
                return sortOrder.isAscending ? lhsDate < rhsDate : lhsDate > rhsDate
            }
            if lhs.recommendationScore != rhs.recommendationScore {
                return lhs.recommendationScore > rhs.recommendationScore
            }
            return lhs.pullRequest.number < rhs.pullRequest.number
        }
    }
}
