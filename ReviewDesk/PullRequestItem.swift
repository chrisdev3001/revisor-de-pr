import SwiftUI

enum MyApprovalStatus: Equatable {
    case none
    /// Aprobada por mí en el commit actual (aún no mergeada).
    case approved
    /// Aprobé esta PR, pero perdió mi aprobación (review descartada o nuevos commits).
    case lost
}

/// Motivo por el que una PR no aparece en «Para revisar».
enum CandidateExclusion: CaseIterable {
    case closed, mine, reviewedByMe
    case rules, draft, notDraft, changesRequested, conflicts, failedCI

    /// «por CI», para el resumen de ocultas. Es nil si la PR no está oculta, sino en
    /// otra pestaña (o ya no está abierta).
    var summary: String? {
        switch self {
        case .closed, .mine, .reviewedByMe: nil
        case .rules: "por reglas"
        case .draft: "por draft"
        case .notDraft: "por no ser draft"
        case .changesRequested: "por cambios pedidos"
        case .conflicts: "por conflictos"
        case .failedCI: "por CI"
        }
    }
}

enum ConflictStatus: Equatable {
    case conflicts, clean, unconfirmed

    init(mergeableState: String?) {
        switch mergeableState {
        case "dirty": self = .conflicts
        case "clean", "behind", "unstable": self = .clean
        default: self = .unconfirmed
        }
    }

    var label: String {
        switch self {
        case .conflicts: "Conflictos"
        case .clean: "Sin conflictos"
        case .unconfirmed: "Sin confirmar"
        }
    }

    var symbol: String {
        switch self {
        case .conflicts: "exclamationmark.triangle.fill"
        case .clean: "checkmark.circle"
        case .unconfirmed: "questionmark.circle"
        }
    }

    var color: Color {
        switch self {
        case .conflicts: .orange
        case .clean: .green
        case .unconfirmed: .secondary
        }
    }

    var help: String {
        switch self {
        case .conflicts: "Tiene conflictos con la rama base"
        case .clean: "Sin conflictos con la rama base"
        case .unconfirmed: "GitHub no ha confirmado si tiene conflictos"
        }
    }
}

struct ReviewThreadInfo: Equatable {
    let rootAuthorLogin: String?
    let rootAuthorIsBot: Bool
    let isResolved: Bool
    let commentCount: Int
}

struct PullRequestFindings: Equatable {
    let total: Int
    let resolved: Int

    var isAllResolved: Bool {
        total > 0 && resolved >= total
    }

    var summaryText: String {
        let minorLabel = total == 1 ? "minor" : "minors"
        let resolvedLabel = resolved == 1 ? "corregido" : "corregidos"
        return "\(total) \(minorLabel) / \(resolved) \(resolvedLabel)"
    }

    /// Resumen de «mis comentarios»: «2 comentarios / 2 aplicados».
    var commentsSummaryText: String {
        let commentLabel = total == 1 ? "comentario" : "comentarios"
        let appliedLabel = resolved == 1 ? "aplicado" : "aplicados"
        return "\(total) \(commentLabel) / \(resolved) \(appliedLabel)"
    }

    /// Mis hilos de review: aplicado = resuelto o respondido, igual que los hallazgos.
    static func summarizeMine(threads: [ReviewThreadInfo], login: String) -> PullRequestFindings? {
        let mine = threads.filter {
            $0.rootAuthorLogin?.caseInsensitiveCompare(login) == .orderedSame
        }
        guard !mine.isEmpty else { return nil }
        return PullRequestFindings(
            total: mine.count,
            resolved: mine.filter { $0.isResolved || $0.commentCount > 1 }.count
        )
    }

    static func summarize(
        threads: [ReviewThreadInfo],
        pullRequestAuthor: String
    ) -> PullRequestFindings? {
        let teammateThreads = threads.filter { thread in
            if thread.rootAuthorIsBot { return false }
            if let login = thread.rootAuthorLogin {
                if login.lowercased().hasSuffix("[bot]") { return false }
                if login.caseInsensitiveCompare(pullRequestAuthor) == .orderedSame { return false }
            }
            return true
        }
        guard !teammateThreads.isEmpty else { return nil }
        let resolvedCount = teammateThreads.filter { $0.isResolved || $0.commentCount > 1 }.count
        return PullRequestFindings(total: teammateThreads.count, resolved: resolvedCount)
    }

    static func summarize(
        inlineComments: [GitHubComment],
        pullRequestAuthor: String
    ) -> PullRequestFindings? {
        summarize(threads: threads(from: inlineComments), pullRequestAuthor: pullRequestAuthor)
    }

    /// Hilos aproximados desde los comentarios en línea (sin saber si están resueltos).
    static func threads(from inlineComments: [GitHubComment]) -> [ReviewThreadInfo] {
        let repliesByRootId = Dictionary(grouping: inlineComments.compactMap { comment -> Int? in
            comment.inReplyToId
        }) { $0 }
        let roots = inlineComments.filter { $0.inReplyToId == nil }
        return roots.map { root in
            let replyCount = root.id.flatMap { repliesByRootId[$0]?.count } ?? 0
            return ReviewThreadInfo(
                rootAuthorLogin: root.user?.login,
                rootAuthorIsBot: root.user?.type == "Bot",
                isResolved: false,
                commentCount: 1 + replyCount
            )
        }
    }
}

struct PullRequestItem: Identifiable {
    let pullRequest: PullRequest
    let repository: String
    let currentUserLogin: String
    let hasMyActivity: Bool
    let hasMyComments: Bool
    let latestMyCommentUrl: URL?
    let myApprovalStatus: MyApprovalStatus
    let findings: PullRequestFindings?
    /// Mis hilos de review (comentarios en línea míos) y cuántos están aplicados.
    var myComments: PullRequestFindings? = nil
    /// Logins con un approve vigente; solo se calcula para las PR abiertas.
    var approvers: [String] = []
    /// Logins cuya última decisión es pedir cambios; solo en las PR abiertas.
    var changesRequestedBy: [String] = []
    /// Nombre de perfil de cada approver (por login), si GitHub lo dio.
    var approverNames: [String: String] = [:]
    let approvalDate: Date?
    let humanReviewCount: Int
    let hasCurrentHeadReviewByMe: Bool
    let changesRequestedOnCurrentHead: Bool
    let hasFixesAfterReview: Bool
    /// El head actual no es el commit de mi última review. Falso si no se sabe
    /// (sin review mía, o sin alguno de los dos commits).
    var hasCommitsSinceMyReview = false
    let hasOtherCurrentHeadApproval: Bool
    /// Me han pedido review a mí o a uno de mis equipos.
    let isReviewRequested: Bool
    /// El equipo mío al que se la han pedido, si no es a mí directamente.
    var requestedTeamOfMine: String? = nil
    /// Hay una petición a un equipo y no se sabe si es mío (falta permiso).
    var hasUnconfirmedTeamRequest = false
    var rules: ReviewRules = .default

    var id: Int { pullRequest.number }

    func with(rules: ReviewRules) -> PullRequestItem {
        var copy = self
        copy.rules = rules
        return copy
    }
    /// En «Mergeadas», la fecha de merge; en las abiertas, la de mi aprobación.
    var date: Date { pullRequest.mergedAt ?? approvalDate ?? pullRequest.createdAt }
    var hasLostMyApproval: Bool { myApprovalStatus == .lost }
    /// Mi approve sigue vigente: no hace falta ofrecer «Aprobar». No depende de
    /// hallazgos, comentarios ni conflictos.
    var hasMyActiveApproval: Bool { myApprovalStatus == .approved }
    /// Lo que le falta a la PR para estar en orden: conflictos, minors sin corregir
    /// o comentarios míos sin aplicar. Vacío si no hay nada pendiente.
    var pendingWork: [String] {
        var pending: [String] = []
        if hasConflicts { pending.append("tiene conflictos con la rama base") }
        if let findings, !findings.isAllResolved {
            pending.append("\(findings.total - findings.resolved) de \(findings.total) minors sin corregir")
        }
        if let myComments, !myComments.isAllResolved {
            pending.append("\(myComments.total - myComments.resolved) de \(myComments.total) comentarios tuyos sin aplicar")
        }
        return pending
    }
    /// La aprobé y hay trabajo pendiente, o perdió mi aprobación: el icono de
    /// «Approve» se muestra en naranja.
    var approvalNeedsAttention: Bool {
        switch myApprovalStatus {
        case .approved: !pendingWork.isEmpty
        case .lost: true
        case .none: false
        }
    }
    /// Tooltip del icono de «Approve».
    var approvalHelpText: String? {
        let pending = pendingWork
        let detail = pending.isEmpty ? "" : "\n" + pending.map { "• \($0)" }.joined(separator: "\n")
        switch myApprovalStatus {
        case .approved where pending.isEmpty: return nil
        case .approved: return "Esta PR tiene trabajo por hacer" + detail
        case .lost:
            return pending.isEmpty
                ? "Perdió tu aprobación"
                : "Perdió tu aprobación y tiene trabajo por hacer" + detail
        case .none: return nil
        }
    }
    /// A quién se le ha pedido review y aún no ha respondido.
    var awaitedReviewers: [String] {
        (pullRequest.requestedReviewers?.map(\.login) ?? []) + (pullRequest.requestedTeams ?? [])
    }
    /// «@ana, @acme/web, un equipo sin confirmar», o nil si no se espera a nadie.
    var awaitedText: String? {
        var names = awaitedReviewers.map { "@\($0)" }
        if let unreadable = pullRequest.unreadableReviewRequests, unreadable > 0 {
            names.append(unreadable == 1 ? "un equipo sin confirmar" : "\(unreadable) equipos sin confirmar")
        }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }
    /// Lo que impide dar mi PR por lista para mergear. Una señal sin confirmar
    /// también lo impide: nunca cuenta como correcta.
    var mergeBlockers: [String] {
        var blockers: [String] = []
        if pullRequest.draft { blockers.append("está en draft") }
        if !changesRequestedBy.isEmpty { blockers.append("tiene cambios pedidos") }
        if approvers.isEmpty { blockers.append("no tiene ningún approve") }
        switch pullRequest.ciStatus {
        case .success: break
        case .pending: blockers.append("el CI está pendiente")
        case .failure, .error: blockers.append("el CI ha fallado")
        case nil: blockers.append("el CI está sin confirmar")
        }
        switch pullRequest.mergeableState {
        case "clean": break
        case "dirty": blockers.append("tiene conflictos con la rama base")
        case "behind": blockers.append("la rama no está al día con la rama base")
        case "blocked": blockers.append("GitHub bloquea el merge (p. ej. faltan reviews o checks obligatorios)")
        case "unstable": blockers.append("algún check no ha pasado")
        default: blockers.append("GitHub no ha confirmado si se puede mergear")
        }
        return blockers
    }
    var isReadyToMerge: Bool { belongsInMine && mergeBlockers.isEmpty }
    /// GitHub marca la PR como «dirty» cuando tiene conflictos con la rama base.
    var hasConflicts: Bool { pullRequest.mergeableState == "dirty" }
    var conflictStatus: ConflictStatus { ConflictStatus(mergeableState: pullRequest.mergeableState) }
    var belongsInCommented: Bool {
        pullRequest.state == "open" && !isMine
            && (hasMyActivity || hasMyComments || myApprovalStatus != .none)
    }
    var isMine: Bool {
        pullRequest.user.login.caseInsensitiveCompare(currentUserLogin) == .orderedSame
    }
    /// «Te toca»: hay commits que aún no he revisado en una PR de «Comentadas».
    var isMyTurn: Bool { belongsInCommented && hasCommitsSinceMyReview }
    var belongsInMine: Bool { pullRequest.state == "open" && isMine }
    /// Los hilos se cargan para «Comentadas» y para «Mis PR»; en las mías hacen
    /// falta aunque todavía no haya respondido a nadie.
    static func needsFindings(
        for pullRequest: PullRequest,
        login: String,
        hasMyActivity: Bool,
        hasMyComments: Bool,
        myApprovalStatus: MyApprovalStatus
    ) -> Bool {
        guard pullRequest.state == "open" else { return false }
        let isMine = pullRequest.user.login.caseInsensitiveCompare(login) == .orderedSame
        return isMine || hasMyActivity || hasMyComments || myApprovalStatus != .none
    }
    var isOtherAuthorsOpenPullRequest: Bool {
        pullRequest.state == "open"
            && !isMine
            && !rules.ignoredAuthors.contains(pullRequest.user.login.lowercased())
    }
    var isUnreviewedOpenPullRequest: Bool {
        isOtherAuthorsOpenPullRequest && !hasMyActivity && !hasMyComments && myApprovalStatus == .none
    }
    var reason: String? {
        guard isCandidate else { return nil }
        let size = (pullRequest.additions ?? 0) + (pullRequest.deletions ?? 0)
        let sizeLabel = size <= 50 ? "pequeña" : size <= 300 ? "mediana" : "grande"
        let ci = pullRequest.ciStatus == .success ? "CI verde" : "CI sin confirmar"
        let conflicts = ["clean", "behind", "unstable"].contains(pullRequest.mergeableState ?? "")
            ? "sin conflictos"
            : "conflictos sin confirmar"
        let reviews = humanReviewCount == 0 ? "sin reviews humanas" : "\(humanReviewCount) reviewer(s) humano(s)"
        let followUp = hasFixesAfterReview ? "re-review: commits posteriores a reviews" : nil
        let requested: String? = if let requestedTeamOfMine {
            "han pedido review a tu equipo \(requestedTeamOfMine)"
        } else if isReviewRequested {
            "te han pedido review"
        } else if hasUnconfirmedTeamRequest {
            "review pedida a un equipo, sin confirmar si es tuyo"
        } else {
            nil
        }
        return ([sizeLabel, ci, conflicts, reviews, followUp, requested].compactMap { $0 }).joined(separator: " · ")
    }

    var recommendationScore: Int {
        let size = (pullRequest.additions ?? 0) + (pullRequest.deletions ?? 0)
        let sizeScore = size <= 50 ? 4 : size <= 200 ? 3 : size <= 500 ? 1 : -3
        let fileScore = (pullRequest.changedFiles ?? Int.max) <= 5 ? 1 : 0
        let ageDays = max(0, Calendar.current.dateComponents([.day], from: pullRequest.createdAt, to: .now).day ?? 0)
        let ageScore = min(2, ageDays / 3)
        let ciScore = pullRequest.ciStatus == .success ? 2 : pullRequest.ciStatus == .pending ? -1 : 0
        let reviewerScore = humanReviewCount == 0 ? 2 : 0
        let reReviewScore = hasFixesAfterReview ? 1 : 0
        let approvalScore = hasOtherCurrentHeadApproval ? -1 : 0
        let multipleReviewersScore = humanReviewCount >= 2 ? -2 : 0
        let behindScore = pullRequest.mergeableState == "behind" ? -1 : 0
        let requestedScore = isReviewRequested ? 3 : 0
        return sizeScore + fileScore + ageScore + ciScore + reviewerScore + reReviewScore
            + approvalScore + multipleReviewersScore + behindScore + requestedScore
    }

    func isCandidate(draftFilter: DraftFilter) -> Bool {
        exclusion(draftFilter: draftFilter) == nil
    }

    /// Por qué no está en «Para revisar», o nil si está. Un solo motivo por PR: el
    /// primero que se cumple, de lo que menos a lo que más puede cambiar por sí solo.
    func exclusion(draftFilter: DraftFilter) -> CandidateExclusion? {
        if pullRequest.state != "open" { return .closed }
        if isMine { return .mine }
        if hasMyActivity || hasMyComments || myApprovalStatus != .none
            || hasCurrentHeadReviewByMe || approvalDate != nil { return .reviewedByMe }
        if rules.ignoredAuthors.contains(pullRequest.user.login.lowercased())
            || Self.isBlocked(pullRequest, rules: rules) { return .rules }
        if draftFilter == .readyOnly && pullRequest.draft { return .draft }
        if draftFilter == .draftOnly && !pullRequest.draft { return .notDraft }
        if changesRequestedOnCurrentHead { return .changesRequested }
        if hasConflicts { return .conflicts }
        if pullRequest.ciStatus == .failure || pullRequest.ciStatus == .error { return .failedCI }
        return nil
    }

    var isCandidate: Bool {
        isCandidate(draftFilter: .readyOnly)
    }

    static func isBlocked(_ pullRequest: PullRequest, rules: ReviewRules = .default) -> Bool {
        pullRequest.labels.contains { rules.blockingLabels.contains($0.name.lowercased()) }
            || rules.blockingTitleTerms.contains { pullRequest.title.localizedCaseInsensitiveContains($0) }
    }

    static func hasComments(
        by login: String,
        reviews: [GitHubReview],
        issueComments: [GitHubComment],
        inlineComments: [GitHubComment]
    ) -> Bool {
        if issueComments.contains(where: { $0.user?.login.caseInsensitiveCompare(login) == .orderedSame }) {
            return true
        }
        if inlineComments.contains(where: { $0.user?.login.caseInsensitiveCompare(login) == .orderedSame }) {
            return true
        }
        return reviews.contains { review in
            guard review.user?.login.caseInsensitiveCompare(login) == .orderedSame else { return false }
            return isCommentReview(review)
        }
    }

    private static func isCommentReview(_ review: GitHubReview) -> Bool {
        if review.state == "COMMENTED" || review.state == "CHANGES_REQUESTED" {
            return true
        }
        if let body = review.body?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty {
            return true
        }
        return false
    }

    static func latestCommentURL(
        by login: String,
        reviews: [GitHubReview],
        issueComments: [GitHubComment],
        inlineComments: [GitHubComment]
    ) -> URL? {
        var candidates: [(date: Date, order: Int, url: URL)] = []
        var order = 0

        for comment in issueComments {
            guard comment.user?.login.caseInsensitiveCompare(login) == .orderedSame,
                  let url = comment.htmlUrl else { continue }
            candidates.append((comment.createdAt ?? .distantPast, order, url))
            order += 1
        }
        for comment in inlineComments {
            guard comment.user?.login.caseInsensitiveCompare(login) == .orderedSame,
                  let url = comment.htmlUrl else { continue }
            candidates.append((comment.createdAt ?? .distantPast, order, url))
            order += 1
        }
        for review in reviews {
            guard review.user?.login.caseInsensitiveCompare(login) == .orderedSame,
                  isCommentReview(review),
                  let url = review.htmlUrl else { continue }
            candidates.append((review.submittedAt ?? .distantPast, order, url))
            order += 1
        }

        return candidates.max { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            return lhs.order < rhs.order
        }?.url
    }

    /// La última review con decisión (aprobar, pedir cambios o descartada) de `login`.
    /// Un COMMENTED posterior no cambia la decisión.
    private static func latestDecision(in reviews: [GitHubReview], by login: String) -> GitHubReview? {
        let decisionStates = Set(["APPROVED", "DISMISSED", "CHANGES_REQUESTED"])
        let decisions = reviews.enumerated().filter { _, review in
            review.user?.login.caseInsensitiveCompare(login) == .orderedSame
                && decisionStates.contains(review.state)
        }
        return decisions.max(by: { lhs, rhs in
            let leftDate = lhs.element.submittedAt ?? .distantPast
            let rightDate = rhs.element.submittedAt ?? .distantPast
            if leftDate != rightDate { return leftDate < rightDate }
            return lhs.offset < rhs.offset
        })?.element
    }

    /// Quién tiene la PR aprobada ahora (su última decisión es APPROVED), sin el
    /// autor, ordenados por login. Igual que `myApprovalStatus`, un approve que
    /// GitHub mantiene en APPROVED tras nuevos commits sigue contando.
    static func currentApprovers(in reviews: [GitHubReview], excluding author: String) -> [String] {
        reviewers(whoseDecisionIs: "APPROVED", in: reviews, excluding: author)
    }

    /// Logins cuya última decisión es `state`, sin el autor y ordenados.
    static func reviewers(
        whoseDecisionIs state: String,
        in reviews: [GitHubReview],
        excluding author: String
    ) -> [String] {
        var seen = Set<String>()
        let logins = reviews.compactMap(\.user?.login).filter {
            $0.caseInsensitiveCompare(author) != .orderedSame && seen.insert($0.lowercased()).inserted
        }
        return logins
            .filter { latestDecision(in: reviews, by: $0)?.state == state }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    static func myApprovalStatus(
        in reviews: [GitHubReview],
        by login: String,
        currentHead: String?
    ) -> MyApprovalStatus {
        guard let latest = latestDecision(in: reviews, by: login) else {
            return .none
        }

        switch latest.state {
        case "APPROVED":
            // GitHub pasa la review a DISMISSED cuando nuevos cambios invalidan el approve;
            // si sigue en APPROVED (p. ej. tras un Update branch), el check sigue vigente.
            return .approved
        case "DISMISSED":
            return .lost
        default:
            return .none
        }
    }

    static func latestRecentApproval(
        in reviews: [GitHubReview],
        by login: String,
        since cutoff: Date
    ) -> Date? {
        reviews
            .filter { $0.user?.login.caseInsensitiveCompare(login) == .orderedSame && $0.state == "APPROVED" }
            .compactMap(\.submittedAt)
            .filter { $0 >= cutoff }
            .max()
    }
}

extension PullRequestItem {
    /// Fila de «Mergeadas»: cualquier PR mergeada, la haya aprobado
    /// `login` o no (la columna «Approve» indica si la aprobó).
    static func merged(
        pull: PullRequest,
        repository: String,
        login: String,
        reviews: [GitHubReview],
        issueComments: [GitHubComment],
        inlineComments: [GitHubComment],
        threads: [ReviewThreadInfo]
    ) -> PullRequestItem {
        let approvalDate = latestRecentApproval(in: reviews, by: login, since: .distantPast)
        return PullRequestItem(
            pullRequest: pull,
            repository: repository,
            currentUserLogin: login,
            hasMyActivity: false,
            hasMyComments: hasComments(
                by: login, reviews: reviews, issueComments: issueComments, inlineComments: inlineComments
            ),
            latestMyCommentUrl: latestCommentURL(
                by: login, reviews: reviews, issueComments: issueComments, inlineComments: inlineComments
            ),
            myApprovalStatus: myApprovalStatus(in: reviews, by: login, currentHead: nil),
            findings: PullRequestFindings.summarize(threads: threads, pullRequestAuthor: pull.user.login),
            myComments: PullRequestFindings.summarizeMine(threads: threads, login: login),
            approvalDate: approvalDate,
            humanReviewCount: 0,
            hasCurrentHeadReviewByMe: false,
            changesRequestedOnCurrentHead: false,
            hasFixesAfterReview: false,
            hasOtherCurrentHeadApproval: false,
            isReviewRequested: false
        )
    }

    /// Calcula los indicadores de una PR abierta a partir de su actividad.
    /// `threads` se usa solo si la PR va en Comentadas o es mía (`needsFindings`).
    /// `myTeams` son mis equipos («organización/equipo», en minúsculas), o nil si
    /// no se pudieron leer.
    static func open(
        pull: PullRequest,
        repository: String,
        login: String,
        reviews pullReviews: [GitHubReview],
        issueComments conversation: [GitHubComment],
        inlineComments codeComments: [GitHubComment],
        threads: [ReviewThreadInfo],
        myTeams: Set<String>? = []
    ) -> PullRequestItem {
        let isMe = { (user: GitHubUser?) in user?.login.caseInsensitiveCompare(login) == .orderedSame }
        let hasActivity = pullReviews.contains { isMe($0.user) }
            || conversation.contains { isMe($0.user) }
            || codeComments.contains { isMe($0.user) }
        let hasMyComments = hasComments(
            by: login, reviews: pullReviews, issueComments: conversation, inlineComments: codeComments
        )
        let latestMyCommentUrl = latestCommentURL(
            by: login, reviews: pullReviews, issueComments: conversation, inlineComments: codeComments
        )
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: .now)!
        let approvalDate = latestRecentApproval(in: pullReviews, by: login, since: cutoff)
        let humans = pullReviews.filter {
            guard let user = $0.user,
                  user.login.caseInsensitiveCompare(pull.user.login) != .orderedSame else { return false }
            return user.type != "Bot" && !user.login.hasSuffix("[bot]")
        }
        let currentHead = pull.head?.sha
        let approvalStatus = myApprovalStatus(in: pullReviews, by: login, currentHead: currentHead)
        let needsFindings = needsFindings(
            for: pull, login: login,
            hasMyActivity: hasActivity, hasMyComments: hasMyComments, myApprovalStatus: approvalStatus
        )
        let findings = needsFindings
            ? PullRequestFindings.summarize(threads: threads, pullRequestAuthor: pull.user.login)
            : nil
        let myComments = needsFindings
            ? PullRequestFindings.summarizeMine(threads: threads, login: login)
            : nil
        let latestMyReview = pullReviews
            .filter { isMe($0.user) && $0.submittedAt != nil }
            .max { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
        let latestHumanReview = humans
            .filter { $0.submittedAt != nil }
            .max { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
        let latestMyReviewIsCurrent = latestMyReview?.commitId != nil
            && latestMyReview?.commitId == currentHead
        let hasCommitsSinceMyReview = currentHead != nil
            && latestMyReview?.commitId != nil
            && !latestMyReviewIsCurrent
        let hasCurrentHeadReviewByMe = latestMyReviewIsCurrent
            && ["APPROVED", "COMMENTED"].contains(latestMyReview?.state ?? "")
        let changesRequestedOnCurrentHead = currentHead != nil && humans.contains {
            $0.state == "CHANGES_REQUESTED" && $0.commitId == currentHead
        }
        let hasFixesAfterReview = currentHead != nil
            && latestHumanReview?.commitId != nil
            && latestHumanReview?.commitId != currentHead
        let hasOtherCurrentHeadApproval = humans.contains {
            $0.state == "APPROVED" && $0.commitId != nil && $0.commitId == currentHead && !isMe($0.user)
        }
        let isRequestedDirectly = pull.requestedReviewers?.contains { isMe($0) } ?? false
        let requestedTeams = pull.requestedTeams ?? []
        let requestedTeamOfMine = isRequestedDirectly
            ? nil
            : requestedTeams.first { myTeams?.contains($0.lowercased()) == true }
        let isReviewRequested = isRequestedDirectly || requestedTeamOfMine != nil
        let hasUnconfirmedTeamRequest = !isReviewRequested
            && ((pull.unreadableReviewRequests ?? 0) > 0 || (myTeams == nil && !requestedTeams.isEmpty))
        return PullRequestItem(
            pullRequest: pull,
            repository: repository,
            currentUserLogin: login,
            hasMyActivity: hasActivity,
            hasMyComments: hasMyComments,
            latestMyCommentUrl: latestMyCommentUrl,
            myApprovalStatus: approvalStatus,
            findings: findings,
            myComments: myComments,
            approvers: currentApprovers(in: pullReviews, excluding: pull.user.login),
            changesRequestedBy: reviewers(
                whoseDecisionIs: "CHANGES_REQUESTED", in: pullReviews, excluding: pull.user.login
            ),
            approverNames: Dictionary(
                pullReviews.compactMap { review in
                    review.user.flatMap { user in user.name.map { (user.login, $0) } }
                },
                uniquingKeysWith: { _, last in last }
            ),
            approvalDate: approvalDate,
            humanReviewCount: Set(humans.compactMap { $0.user?.login.lowercased() }).count,
            hasCurrentHeadReviewByMe: hasCurrentHeadReviewByMe,
            changesRequestedOnCurrentHead: changesRequestedOnCurrentHead,
            hasFixesAfterReview: hasFixesAfterReview,
            hasCommitsSinceMyReview: hasCommitsSinceMyReview,
            hasOtherCurrentHeadApproval: hasOtherCurrentHeadApproval,
            isReviewRequested: isReviewRequested,
            requestedTeamOfMine: requestedTeamOfMine,
            hasUnconfirmedTeamRequest: hasUnconfirmedTeamRequest
        )
    }
}
