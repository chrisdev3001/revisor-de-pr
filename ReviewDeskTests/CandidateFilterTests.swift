import XCTest
@testable import ReviewDesk

final class CandidateFilterTests: XCTestCase {
    func testConflictStatusNeverTreatsAnUnknownStateAsClean() {
        XCTAssertEqual(ConflictStatus(mergeableState: "dirty"), .conflicts)
        for state in ["clean", "behind", "unstable"] {
            XCTAssertEqual(ConflictStatus(mergeableState: state), .clean)
        }
        for state in [nil, "unknown", "blocked", "draft"] {
            XCTAssertEqual(ConflictStatus(mergeableState: state), .unconfirmed)
        }
    }

    func testTokenInputAcceptsClassicAndFineGrainedFormatsAndRejectsWhitespace() throws {
        let classic = "ghp_" + "example"
        let fineGrained = "github_pat_" + "example"
        XCTAssertEqual(try validatedToken(" \n\(classic) "), classic)
        XCTAssertEqual(try validatedToken(fineGrained), fineGrained)
        XCTAssertEqual(try validatedToken("legacy-format"), "legacy-format")
        XCTAssertThrowsError(try validatedToken(" \n"))
    }

    func testCandidateRequiresOpenReadyUnblockedPullRequestWithoutHumanReview() {
        let eligible = item()
        XCTAssertTrue(eligible.isCandidate)
        XCTAssertFalse(item(state: "closed").isCandidate)
        XCTAssertFalse(item(draft: true).isCandidate)
        XCTAssertFalse(item(mergeableState: "dirty").isCandidate)
        XCTAssertFalse(item(ciStatus: .failure).isCandidate)
        XCTAssertFalse(item(ciStatus: .error).isCandidate)
        XCTAssertFalse(item(hasMyActivity: true).isCandidate)
        XCTAssertFalse(item(hasMyComments: true).isCandidate)
        XCTAssertFalse(item(myApprovalStatus: .approved).isCandidate)
        XCTAssertFalse(item(myApprovalStatus: .lost).isCandidate)
        XCTAssertTrue(item(humanReviewCount: 1).isCandidate)
        XCTAssertFalse(item(hasCurrentHeadReviewByMe: true).isCandidate)
        XCTAssertFalse(item(changesRequestedOnCurrentHead: true).isCandidate)
        XCTAssertFalse(item(authorLogin: "myuser").isCandidate)
        XCTAssertFalse(item(authorLogin: "dependabot[bot]").isCandidate)
        XCTAssertFalse(item(title: "WIP: changes").isCandidate)
        XCTAssertFalse(item(labels: [GitHubLabel(name: "do-not-review")]).isCandidate)
    }

    func testAReviewOnAnOlderCommitRemainsEligibleForRereview() {
        let rereview = item(hasMyActivity: false, humanReviewCount: 1, hasFixesAfterReview: true)

        XCTAssertTrue(rereview.isCandidate)
        XCTAssertTrue(rereview.reason?.contains("re-review: commits posteriores a reviews") == true)
    }

    func testPendingOrUnavailableCIDoesNotPretendToBeGreenOrExcludeThePullRequest() {
        XCTAssertTrue(item(ciStatus: nil).isCandidate)
        XCTAssertTrue(item(ciStatus: .pending).isCandidate)
        XCTAssertEqual(
            item(ciStatus: nil).reason,
            "pequeña · CI sin confirmar · sin conflictos · sin reviews humanas"
        )
    }

    func testRecentApprovalUsesTheSubmittedAtDateAndOnlyApprovedReviews() {
        let approvedDate = Date.now.addingTimeInterval(-60)
        let cutoff = Date.now.addingTimeInterval(-30 * 24 * 60 * 60)
        let recent = GitHubReview(
            user: GitHubUser(login: "myuser", type: "User"),
            state: "APPROVED",
            submittedAt: approvedDate,
            commitId: "older-sha"
        )
        let comment = GitHubReview(
            user: GitHubUser(login: "myuser", type: "User"),
            state: "COMMENTED",
            submittedAt: .now,
            commitId: "current-sha"
        )
        let otherReviewer = GitHubReview(
            user: GitHubUser(login: "someone-else", type: "User"),
            state: "APPROVED",
            submittedAt: .now,
            commitId: "current-sha"
        )

        XCTAssertEqual(
            PullRequestItem.latestRecentApproval(in: [recent, comment, otherReviewer], by: "myuser", since: cutoff),
            approvedDate
        )
        XCTAssertNil(PullRequestItem.latestRecentApproval(in: [recent], by: "myuser", since: .now))
    }

    func testCurrentApproversKeepsOnlyReviewersWhoseLatestDecisionIsApproval() {
        func review(_ login: String, _ state: String, _ time: TimeInterval) -> GitHubReview {
            GitHubReview(
                user: GitHubUser(login: login, type: "User"), state: state,
                submittedAt: Date(timeIntervalSince1970: time), commitId: "head-1"
            )
        }
        let reviews = [
            review("zoe", "APPROVED", 1_000),
            review("zoe", "COMMENTED", 2_000),        // un comentario no quita el approve
            review("Ana", "APPROVED", 1_000),
            review("ana", "APPROVED", 3_000),         // mismo usuario, se cuenta una vez
            review("bob", "APPROVED", 1_000),
            review("bob", "DISMISSED", 2_000),        // approve perdido
            review("carl", "APPROVED", 1_000),
            review("carl", "CHANGES_REQUESTED", 2_000),
            review("myuser", "COMMENTED", 1_000),     // el autor respondiendo
            review("dan", "COMMENTED", 1_000)
        ]

        XCTAssertEqual(
            PullRequestItem.currentApprovers(in: reviews, excluding: "myuser"),
            ["Ana", "zoe"]
        )
        XCTAssertEqual(PullRequestItem.currentApprovers(in: [], excluding: "myuser"), [])
    }

    func testMyApprovalStatusTracksActiveLostDismissedAndReapprovedStates() {
        let me = GitHubUser(login: "myuser", type: "User")
        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)
        let t3 = Date(timeIntervalSince1970: 3_000)

        XCTAssertEqual(
            PullRequestItem.myApprovalStatus(in: [], by: "myuser", currentHead: "head-1"),
            .none
        )

        let activeApproval = GitHubReview(user: me, state: "APPROVED", submittedAt: t1, commitId: "head-1")
        let laterComment = GitHubReview(user: me, state: "COMMENTED", submittedAt: t2, commitId: "head-1")
        XCTAssertEqual(
            PullRequestItem.myApprovalStatus(in: [activeApproval, laterComment], by: "myuser", currentHead: "head-1"),
            .approved
        )

        // Si GitHub mantiene el estado en APPROVED aunque cambie el head (p. ej. Update branch), sigue aprobada.
        XCTAssertEqual(
            PullRequestItem.myApprovalStatus(in: [activeApproval], by: "myuser", currentHead: "head-2"),
            .approved
        )

        let dismissed = GitHubReview(user: me, state: "DISMISSED", submittedAt: t1, commitId: "head-1")
        XCTAssertEqual(
            PullRequestItem.myApprovalStatus(in: [dismissed], by: "myuser", currentHead: "head-2"),
            .lost
        )

        let reapproved = GitHubReview(user: me, state: "APPROVED", submittedAt: t2, commitId: "head-2")
        XCTAssertEqual(
            PullRequestItem.myApprovalStatus(in: [dismissed, reapproved], by: "myuser", currentHead: "head-2"),
            .approved
        )

        let changesRequested = GitHubReview(user: me, state: "CHANGES_REQUESTED", submittedAt: t3, commitId: "head-2")
        XCTAssertEqual(
            PullRequestItem.myApprovalStatus(in: [reapproved, changesRequested], by: "myuser", currentHead: "head-2"),
            .none
        )
    }

    func testHasCommentsDistinguishesCommentsFromPlainApproval() {
        let me = GitHubUser(login: "myuser", type: "User")
        let plainApproval = GitHubReview(user: me, state: "APPROVED", submittedAt: .now, commitId: "sha", body: "")
        let approvalWithText = GitHubReview(user: me, state: "APPROVED", submittedAt: .now, commitId: "sha", body: "LGTM!")
        let commentedReview = GitHubReview(user: me, state: "COMMENTED", submittedAt: .now, commitId: "sha")

        XCTAssertFalse(PullRequestItem.hasComments(by: "myuser", reviews: [plainApproval], issueComments: [], inlineComments: []))
        XCTAssertTrue(PullRequestItem.hasComments(by: "myuser", reviews: [approvalWithText], issueComments: [], inlineComments: []))
        XCTAssertTrue(PullRequestItem.hasComments(by: "myuser", reviews: [commentedReview], issueComments: [], inlineComments: []))
        XCTAssertTrue(PullRequestItem.hasComments(by: "myuser", reviews: [], issueComments: [GitHubComment(user: me)], inlineComments: []))
        XCTAssertTrue(PullRequestItem.hasComments(by: "myuser", reviews: [], issueComments: [], inlineComments: [GitHubComment(user: me)]))
    }

    func testLatestCommentURLPicksMostRecentCommentOrReviewByCurrentUser() {
        let me = GitHubUser(login: "myuser", type: "User")
        let other = GitHubUser(login: "other", type: "User")
        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)
        let t3 = Date(timeIntervalSince1970: 3_000)
        let issueURL = URL(string: "https://github.com/acme/project/pull/1#issuecomment-1")!
        let inlineURL = URL(string: "https://github.com/acme/project/pull/1#discussion_r2")!
        let reviewURL = URL(string: "https://github.com/acme/project/pull/1#pullrequestreview-3")!
        let plainApproveURL = URL(string: "https://github.com/acme/project/pull/1#pullrequestreview-4")!

        let issueComment = GitHubComment(user: me, htmlUrl: issueURL, createdAt: t1)
        let inlineComment = GitHubComment(user: me, htmlUrl: inlineURL, createdAt: t3)
        let reviewComment = GitHubReview(user: me, state: "COMMENTED", submittedAt: t2, commitId: "sha", htmlUrl: reviewURL)
        let plainApprove = GitHubReview(
            user: me,
            state: "APPROVED",
            submittedAt: Date(timeIntervalSince1970: 4_000),
            commitId: "sha",
            body: "",
            htmlUrl: plainApproveURL
        )
        let otherComment = GitHubComment(
            user: other,
            htmlUrl: URL(string: "https://github.com/acme/project/pull/1#issuecomment-99")!,
            createdAt: Date(timeIntervalSince1970: 5_000)
        )

        XCTAssertEqual(
            PullRequestItem.latestCommentURL(
                by: "myuser",
                reviews: [reviewComment, plainApprove],
                issueComments: [issueComment, otherComment],
                inlineComments: [inlineComment]
            ),
            inlineURL
        )
        XCTAssertNil(
            PullRequestItem.latestCommentURL(
                by: "myuser",
                reviews: [plainApprove],
                issueComments: [otherComment],
                inlineComments: []
            )
        )
    }

    func testCandidateFilterFiltersByAuthorMilestoneAndDraftState() {
        let pr1 = item(number: 1, draft: false, authorLogin: "alice", milestone: "Sprint 1")
        let pr2 = item(number: 2, draft: true, authorLogin: "alice", milestone: "Sprint 1")
        let pr3 = item(number: 3, draft: false, authorLogin: "bob", milestone: nil)
        let pr4 = item(number: 4, draft: false, authorLogin: "bob", milestone: "Sprint 2")
        let all = [pr1, pr2, pr3, pr4]

        var byAuthor = CandidateFilter()
        byAuthor.author = "ALICE"
        XCTAssertEqual(byAuthor.apply(to: all).map(\.id), [1])

        var draftOnly = CandidateFilter()
        draftOnly.draftFilter = .draftOnly
        XCTAssertEqual(draftOnly.apply(to: all).map(\.id), [2])

        var allDraftStates = CandidateFilter()
        allDraftStates.author = "alice"
        allDraftStates.draftFilter = .all
        XCTAssertEqual(allDraftStates.apply(to: all).map(\.id), [1, 2])

        var withoutMilestone = CandidateFilter()
        withoutMilestone.milestone = .none
        XCTAssertEqual(withoutMilestone.apply(to: all).map(\.id), [3])

        var byMilestone = CandidateFilter()
        byMilestone.milestone = .titled("sprint 2")
        XCTAssertEqual(byMilestone.apply(to: all).map(\.id), [4])
    }

    func testCandidateFilterSortsByCreatedAndUpdatedDates() {
        let d1 = Date(timeIntervalSince1970: 1_000)
        let d2 = Date(timeIntervalSince1970: 2_000)
        let d3 = Date(timeIntervalSince1970: 3_000)

        let olderRecentlyUpdated = item(number: 1, createdAt: d1, updatedAt: d3)
        let middle = item(number: 2, createdAt: d2, updatedAt: d2)
        let newerOldUpdate = item(number: 3, createdAt: d3, updatedAt: d1)
        let all = [middle, newerOldUpdate, olderRecentlyUpdated]

        var filter = CandidateFilter()
        filter.sortOrder = .createdOldestFirst
        XCTAssertEqual(filter.apply(to: all).map(\.id), [1, 2, 3])

        filter.sortOrder = .createdNewestFirst
        XCTAssertEqual(filter.apply(to: all).map(\.id), [3, 2, 1])

        filter.sortOrder = .updatedNewestFirst
        XCTAssertEqual(filter.apply(to: all).map(\.id), [1, 2, 3])

        filter.sortOrder = .updatedOldestFirst
        XCTAssertEqual(filter.apply(to: all).map(\.id), [3, 2, 1])
    }

    func testEveryExclusionHasItsOwnReason() {
        let cases: [(PullRequestItem, CandidateExclusion?)] = [
            (item(), nil),
            (item(ciStatus: nil), nil),
            (item(ciStatus: .pending), nil),
            (item(mergeableState: "unknown"), nil),
            (item(state: "closed"), .closed),
            (item(authorLogin: "myuser"), .mine),
            (item(hasMyActivity: true), .reviewedByMe),
            (item(hasMyComments: true), .reviewedByMe),
            (item(myApprovalStatus: .lost), .reviewedByMe),
            (item(approvalDate: .now), .reviewedByMe),
            (item(hasCurrentHeadReviewByMe: true), .reviewedByMe),
            (item(authorLogin: "dependabot[bot]"), .rules),
            (item(title: "WIP: changes"), .rules),
            (item(labels: [GitHubLabel(name: "Hold")]), .rules),
            (item(draft: true), .draft),
            (item(changesRequestedOnCurrentHead: true), .changesRequested),
            (item(mergeableState: "dirty"), .conflicts),
            (item(ciStatus: .failure), .failedCI),
            (item(ciStatus: .error), .failedCI)
        ]
        for (index, (item, expected)) in cases.enumerated() {
            XCTAssertEqual(item.exclusion(draftFilter: .readyOnly), expected, "Caso \(index)")
            XCTAssertEqual(item.isCandidate, expected == nil, "Caso \(index)")
        }
        XCTAssertEqual(item().exclusion(draftFilter: .draftOnly), .notDraft)
        XCTAssertNil(item(draft: true).exclusion(draftFilter: .draftOnly))
        XCTAssertNil(item(draft: true).exclusion(draftFilter: .all))
    }

    func testTheHiddenSummaryCountsEachPullRequestOnce() {
        let all = [
            item(number: 1),
            item(number: 2, ciStatus: .failure),
            item(number: 3, ciStatus: .error, authorLogin: "ana"),
            item(number: 4, mergeableState: "dirty", ciStatus: .failure),   // solo por conflictos
            item(number: 5, title: "WIP: login"),
            // En otra pestaña: no están ocultas.
            item(number: 6, authorLogin: "myuser"),
            item(number: 7, hasMyComments: true)
        ]
        var filter = CandidateFilter()
        XCTAssertEqual(filter.hiddenSummary(in: all), "4 ocultas: 2 por CI, 1 por conflictos, 1 por reglas")
        XCTAssertNil(filter.hiddenSummary(in: [all[0], all[5], all[6]]))

        // Buscar una PR concreta dice por qué no aparece.
        filter.titlePrefix = "login"
        XCTAssertTrue(filter.apply(to: all).isEmpty)
        XCTAssertEqual(filter.hiddenSummary(in: all), "1 oculta: 1 por reglas")

        filter = CandidateFilter()
        filter.author = "ana"
        XCTAssertEqual(filter.hiddenSummary(in: all), "1 oculta: 1 por CI")
    }

    func testTheRecommendedOrderPutsTheBestScoreFirstAndBreaksTiesByAge() {
        let d1 = Date(timeIntervalSince1970: 1_000)
        let d2 = Date(timeIntervalSince1970: 2_000)
        let d3 = Date(timeIntervalSince1970: 3_000)
        // Con reviews humanas puntúa menos, aunque sea la más antigua.
        let reviewed = item(number: 1, createdAt: d1, humanReviewCount: 2)
        let newer = item(number: 2, createdAt: d3)
        let older = item(number: 3, createdAt: d2)
        let all = [reviewed, newer, older]
        XCTAssertLessThan(reviewed.recommendationScore, newer.recommendationScore)
        XCTAssertEqual(newer.recommendationScore, older.recommendationScore)

        var filter = CandidateFilter()
        XCTAssertEqual(filter.apply(to: all).map(\.id), [1, 3, 2])

        filter.sortOrder = .recommended
        XCTAssertEqual(filter.apply(to: all).map(\.id), [3, 2, 1])
        XCTAssertTrue(filter.hasActiveFilters())
        XCTAssertFalse(filter.sortOrder.usesUpdatedDate)

        // Misma puntuación y misma fecha: por número, para que el orden sea estable.
        let twins = [item(number: 9, createdAt: d1), item(number: 8, createdAt: d1)]
        XCTAssertEqual(filter.apply(to: twins).map(\.id), [8, 9])
    }

    func testOnlyCandidatesOfferTheRecommendedOrder() {
        XCTAssertTrue(CandidateSortOrder.candidateOptions.contains(.recommended))
        XCTAssertFalse(CandidateSortOrder.openOptions.contains(.recommended))
        XCTAssertFalse(CandidateSortOrder.approvedOptions.contains(.recommended))
    }

    func testApprovedFilterFiltersByAuthorAndSortsByApprovalDate() {
        let d1 = Date(timeIntervalSince1970: 1_000)
        let d2 = Date(timeIntervalSince1970: 2_000)
        let all = [
            item(number: 1, state: "closed", createdAt: d2, approvalDate: d1),
            item(number: 2, state: "closed", createdAt: d1, approvalDate: d2),
            item(number: 3, state: "closed", approvalDate: d2, authorLogin: "bob")
        ]

        var filter = CandidateFilter.approvedDefault
        filter.author = "contributor"
        XCTAssertEqual(filter.applyToApproved(to: all).map(\.id), [2, 1])

        filter.sortOrder = .approvedOldestFirst
        XCTAssertEqual(filter.applyToApproved(to: all).map(\.id), [1, 2])

        filter.sortOrder = .createdNewestFirst
        XCTAssertEqual(filter.applyToApproved(to: all).map(\.id), [1, 2])
    }

    func testCommentedTabContainsAllCommentedAndApprovedPRsAndCanPrioritizeLostApprovals() {
        let d1 = Date(timeIntervalSince1970: 1_000)
        let d2 = Date(timeIntervalSince1970: 2_000)
        let d3 = Date(timeIntervalSince1970: 3_000)
        let d4 = Date(timeIntervalSince1970: 4_000)

        let unreviewed = item(number: 1, createdAt: d1)
        let commentedOnly = item(
            number: 2,
            createdAt: d3,
            hasMyActivity: true,
            hasMyComments: true,
            hasCurrentHeadReviewByMe: true
        )
        let lostApproval = item(
            number: 3,
            createdAt: d2,
            hasMyActivity: true,
            myApprovalStatus: .lost,
            approvalDate: d2
        )
        let approvedOpen = item(
            number: 4,
            createdAt: d4,
            hasMyActivity: true,
            myApprovalStatus: .approved,
            approvalDate: d4
        )
        let all = [unreviewed, commentedOnly, lostApproval, approvedOpen]

        // "Para revisar" solo incluye las que nunca he comentado ni aprobado.
        XCTAssertEqual(CandidateFilter().apply(to: all).map(\.id), [1])

        // "Comentadas" contiene las comentadas, aprobadas abiertas y con approve perdido.
        var commentedFilter = CandidateFilter(draftFilter: .all, sortOrder: .createdNewestFirst)
        XCTAssertEqual(commentedFilter.applyToCommented(to: all).map(\.id), [4, 2, 3])
        XCTAssertEqual(commentedFilter.lostApprovalCount(in: all), 1)

        // Con el switch de approve perdido primero, #3 sube al principio.
        commentedFilter.prioritizeLostApproval = true
        XCTAssertEqual(commentedFilter.applyToCommented(to: all).map(\.id), [3, 4, 2])
    }

    func testItIsMyTurnOnlyWhenTheHeadIsNewerThanMyLastReview() {
        let onHead = opened(reviews: [review("myuser", "COMMENTED", at: 1, commit: "head")])
        XCTAssertTrue(onHead.belongsInCommented)
        XCTAssertFalse(onHead.isMyTurn)

        XCTAssertTrue(opened(reviews: [review("myuser", "COMMENTED", at: 1, commit: "old")]).isMyTurn)
        XCTAssertTrue(opened(reviews: [review("MyUser", "APPROVED", at: 1, commit: "old")]).isMyTurn)

        // Cuenta mi última review, no la primera ni el orden en que llegan.
        XCTAssertFalse(opened(reviews: [
            review("myuser", "COMMENTED", at: 2, commit: "head"),
            review("myuser", "CHANGES_REQUESTED", at: 1, commit: "old")
        ]).isMyTurn)
        // La review de otra persona no cuenta como mía.
        XCTAssertTrue(opened(reviews: [
            review("myuser", "COMMENTED", at: 1, commit: "old"),
            review("ana", "APPROVED", at: 2, commit: "head")
        ]).isMyTurn)
    }

    func testItIsNotMyTurnWhenTheReviewedCommitIsUnknown() {
        // Solo comentarios, sin review: no se sabe qué commit vi.
        let onlyComments = opened(issueComments: [GitHubComment(user: GitHubUser(login: "myuser", type: "User"))])
        XCTAssertTrue(onlyComments.belongsInCommented)
        XCTAssertFalse(onlyComments.isMyTurn)
        XCTAssertFalse(opened(reviews: [review("myuser", "COMMENTED", at: 1, commit: nil)]).isMyTurn)
        XCTAssertFalse(opened(head: nil, reviews: [review("myuser", "COMMENTED", at: 1, commit: "old")]).isMyTurn)
    }

    func testMyOwnPullRequestIsNeverMyTurnToReview() {
        let mine = opened(author: "myuser", reviews: [review("myuser", "COMMENTED", at: 1, commit: "old")])
        XCTAssertTrue(mine.belongsInMine)
        XCTAssertFalse(mine.isMyTurn)
    }

    func testMyTurnCanGoFirstInCommentedAfterTheLostApprovals() {
        let old = review("myuser", "COMMENTED", at: 1, commit: "old")
        let all = [
            opened(number: 1, reviews: [review("myuser", "COMMENTED", at: 1, commit: "head")]),
            opened(number: 2, reviews: [old]),
            opened(number: 3, reviews: [review("myuser", "DISMISSED", at: 1, commit: "old")]),
            opened(number: 4, reviews: [old])
        ]
        var filter = CandidateFilter(draftFilter: .all, sortOrder: .createdOldestFirst)
        XCTAssertEqual(filter.applyToCommented(to: all).map(\.id), [1, 2, 3, 4])
        XCTAssertEqual(filter.commentedGroup(of: all[1]), .rest)
        XCTAssertEqual(filter.myTurnCount(in: all), 3)

        filter.prioritizeMyTurn = true
        XCTAssertTrue(filter.hasActiveFilters(defaultDraft: .all))
        XCTAssertEqual(filter.applyToCommented(to: all).map(\.id), [2, 3, 4, 1])

        filter.prioritizeLostApproval = true
        XCTAssertEqual(filter.applyToCommented(to: all).map(\.id), [3, 2, 4, 1])
        XCTAssertEqual(all.map(filter.commentedGroup), [.rest, .myTurn, .lostApproval, .myTurn])
    }

    func testMyPullRequestIsReadyOnlyWithEverySignalConfirmed() {
        let approval = review("ana", "APPROVED", at: 1, commit: "head")
        func mine(
            draft: Bool = false, ci: CIStatus? = .success, merge: String? = "clean", reviews: [GitHubReview]
        ) -> PullRequestItem {
            opened(author: "myuser", draft: draft, ciStatus: ci, mergeableState: merge, reviews: reviews)
        }
        XCTAssertTrue(mine(reviews: [approval]).isReadyToMerge)
        XCTAssertEqual(mine(reviews: [approval]).mergeBlockers, [])

        XCTAssertEqual(mine(reviews: []).mergeBlockers, ["no tiene ningún approve"])
        XCTAssertEqual(mine(draft: true, reviews: [approval]).mergeBlockers, ["está en draft"])
        for ci in [nil, .pending, .failure, .error] as [CIStatus?] {
            XCTAssertEqual(mine(ci: ci, reviews: [approval]).mergeBlockers.count, 1, "\(String(describing: ci))")
        }
        XCTAssertEqual(mine(ci: nil, reviews: [approval]).mergeBlockers, ["el CI está sin confirmar"])
        for merge in [nil, "unknown", "dirty", "behind", "blocked", "unstable", "draft"] {
            XCTAssertEqual(mine(merge: merge, reviews: [approval]).mergeBlockers.count, 1, merge ?? "nil")
        }
        // Solo se dice de mis PR.
        XCTAssertFalse(opened(reviews: [approval]).isReadyToMerge)
    }

    func testMyPullRequestShowsWhoRequestedChangesAndWhoIsAwaited() {
        let pr = opened(author: "myuser", requested: ["eva"], reviews: [
            review("ana", "CHANGES_REQUESTED", at: 1, commit: "old"),
            review("ana", "COMMENTED", at: 2, commit: "head"),          // comentar no retira la petición
            review("bob", "CHANGES_REQUESTED", at: 1, commit: "old"),
            review("bob", "APPROVED", at: 2, commit: "head"),
            review("carl", "CHANGES_REQUESTED", at: 1, commit: "old"),
            review("carl", "DISMISSED", at: 2, commit: "old")
        ])
        XCTAssertEqual(pr.changesRequestedBy, ["ana"])
        XCTAssertEqual(pr.approvers, ["bob"])
        XCTAssertEqual(pr.awaitedReviewers, ["eva"])
        XCTAssertFalse(pr.isReadyToMerge)
        XCTAssertEqual(pr.mergeBlockers, ["tiene cambios pedidos"])

        // Con un approve y todo en verde está lista aunque falte alguien por responder.
        let waiting = opened(author: "myuser", requested: ["eva"], reviews: [review("ana", "APPROVED", at: 1, commit: "head")])
        XCTAssertEqual(waiting.awaitedReviewers, ["eva"])
        XCTAssertTrue(waiting.isReadyToMerge)
    }

    func testMyPullRequestsAppearOnlyInTheMineTab() {
        let all = [
            item(number: 1, authorLogin: "myuser"),
            item(number: 2, hasMyActivity: true, hasMyComments: true, authorLogin: "MyUser"),
            item(number: 3, draft: true, authorLogin: "myuser"),
            item(number: 4, state: "closed", authorLogin: "myuser"),
            item(number: 5, hasMyComments: true),
            item(number: 6)
        ]
        let filter = CandidateFilter(draftFilter: .all)

        XCTAssertEqual(Set(filter.applyToMine(to: all).map(\.id)), [1, 2, 3])
        XCTAssertEqual(filter.applyToCommented(to: all).map(\.id), [5])
        XCTAssertEqual(filter.apply(to: all).map(\.id), [6])
    }

    func testFindingsSummarizeCountsResolvedAndRepliedTeammateThreadsAndExcludesAuthorAndBots() {
        let threads = [
            // Resuelto sin respuesta -> corregido
            ReviewThreadInfo(rootAuthorLogin: "myuser", rootAuthorIsBot: false, isResolved: true, commentCount: 1),
            // No resuelto pero con respuesta -> corregido
            ReviewThreadInfo(rootAuthorLogin: "teammate", rootAuthorIsBot: false, isResolved: false, commentCount: 2),
            // Resuelto y con respuesta -> corregido (no cuenta doble)
            ReviewThreadInfo(rootAuthorLogin: "teammate2", rootAuthorIsBot: false, isResolved: true, commentCount: 3),
            // Pendiente (ni resuelto ni respondido)
            ReviewThreadInfo(rootAuthorLogin: "myuser", rootAuthorIsBot: false, isResolved: false, commentCount: 1),
            // Del autor de la PR -> se ignora
            ReviewThreadInfo(rootAuthorLogin: "PR-Author", rootAuthorIsBot: false, isResolved: false, commentCount: 1),
            // De un bot (por tipo o sufijo) -> se ignora
            ReviewThreadInfo(rootAuthorLogin: "copilot", rootAuthorIsBot: true, isResolved: false, commentCount: 1),
            ReviewThreadInfo(rootAuthorLogin: "sonarcloud[bot]", rootAuthorIsBot: false, isResolved: false, commentCount: 1)
        ]

        let partial = PullRequestFindings.summarize(threads: threads, pullRequestAuthor: "pr-author")
        XCTAssertEqual(partial, PullRequestFindings(total: 4, resolved: 3))
        XCTAssertEqual(partial?.summaryText, "4 minors / 3 corregidos")
        XCTAssertEqual(partial?.isAllResolved, false)

        let allDone = PullRequestFindings.summarize(
            threads: [
                ReviewThreadInfo(rootAuthorLogin: "myuser", rootAuthorIsBot: false, isResolved: true, commentCount: 1),
                ReviewThreadInfo(rootAuthorLogin: "teammate", rootAuthorIsBot: false, isResolved: false, commentCount: 2)
            ],
            pullRequestAuthor: "pr-author"
        )
        XCTAssertEqual(allDone, PullRequestFindings(total: 2, resolved: 2))
        XCTAssertEqual(allDone?.summaryText, "2 minors / 2 corregidos")
        XCTAssertEqual(allDone?.isAllResolved, true)

        let single = PullRequestFindings(total: 1, resolved: 1)
        XCTAssertEqual(single.summaryText, "1 minor / 1 corregido")
        XCTAssertTrue(single.isAllResolved)

        XCTAssertNil(PullRequestFindings.summarize(
            threads: [
                ReviewThreadInfo(rootAuthorLogin: "pr-author", rootAuthorIsBot: false, isResolved: false, commentCount: 1),
                ReviewThreadInfo(rootAuthorLogin: "dependabot[bot]", rootAuthorIsBot: true, isResolved: false, commentCount: 1)
            ],
            pullRequestAuthor: "pr-author"
        ))
    }

    func testFindingsFallbackFromRestInlineCommentsTracksRepliesPerThread() {
        let reviewer = GitHubUser(login: "myuser", type: "User")
        let author = GitHubUser(login: "pr-author", type: "User")
        let bot = GitHubUser(login: "review-bot", type: "Bot")

        let comments = [
            GitHubComment(id: 10, inReplyToId: nil, user: reviewer),
            GitHubComment(id: 11, inReplyToId: 10, user: author),
            GitHubComment(id: 20, inReplyToId: nil, user: reviewer),
            GitHubComment(id: 30, inReplyToId: nil, user: author),
            GitHubComment(id: 40, inReplyToId: nil, user: bot)
        ]

        let summary = PullRequestFindings.summarize(inlineComments: comments, pullRequestAuthor: "pr-author")
        XCTAssertEqual(summary, PullRequestFindings(total: 2, resolved: 1))
        XCTAssertEqual(summary?.summaryText, "2 minors / 1 corregido")
        XCTAssertEqual(summary?.isAllResolved, false)
    }

    func testFindingsAreLoadedForMyPullRequestsEvenBeforeIReply() {
        func needs(_ item: PullRequestItem) -> Bool {
            PullRequestItem.needsFindings(
                for: item.pullRequest, login: item.currentUserLogin,
                hasMyActivity: item.hasMyActivity, hasMyComments: item.hasMyComments,
                myApprovalStatus: item.myApprovalStatus
            )
        }
        XCTAssertTrue(needs(item(authorLogin: "MyUser")))
        XCTAssertFalse(needs(item(state: "closed", authorLogin: "myuser")))
        XCTAssertFalse(needs(item()))
        XCTAssertTrue(needs(item(hasMyActivity: true)))
        XCTAssertTrue(needs(item(hasMyComments: true)))
        XCTAssertTrue(needs(item(myApprovalStatus: .lost)))
        XCTAssertFalse(needs(item(state: "closed", hasMyActivity: true)))
    }

    func testCustomRulesReplaceTheDefaultExclusions() {
        let rules = ReviewRules(ignoredAuthors: ["release-bot"], blockingLabels: ["needs-design"], blockingTitleTerms: ["[skip]"])
        XCTAssertTrue(item(authorLogin: "dependabot[bot]").with(rules: rules).isCandidate)
        XCTAssertFalse(item(authorLogin: "Release-Bot").with(rules: rules).isCandidate)
        XCTAssertFalse(item(labels: [GitHubLabel(name: "Needs-Design")]).with(rules: rules).isCandidate)
        XCTAssertFalse(item(title: "Bump [SKIP] version").with(rules: rules).isCandidate)
        XCTAssertTrue(item(title: "WIP: draft idea").with(rules: rules).isCandidate)
    }

    func testTitleFilterHidesNonFeaturePullRequests() {
        var filter = CandidateFilter()
        let feature = item(title: "[proj-123] Añade filtro")
        let deploy = item(title: "DEPLOY release 1.8.9")
        XCTAssertEqual(filter.apply(to: [feature, deploy]).count, 2)
        XCTAssertFalse(filter.hasActiveFilters())

        filter.titlePrefix = " [PROJ- "
        XCTAssertTrue(filter.hasActiveFilters())
        XCTAssertEqual(filter.apply(to: [feature, deploy]).map(\.pullRequest.title), ["[proj-123] Añade filtro"])
        XCTAssertTrue(filter.matchesTitle(item(title: "Fix [PROJ-1]").pullRequest))
        XCTAssertFalse(filter.matchesTitle(item(title: "Fix PROJ 1").pullRequest))
    }

    func testAnApprovedPullRequestInOrderStaysGreen() {
        let approved = item(myApprovalStatus: .approved, findings: PullRequestFindings(total: 3, resolved: 3))

        XCTAssertTrue(approved.pendingWork.isEmpty)
        XCTAssertFalse(approved.approvalNeedsAttention)
        XCTAssertNil(approved.approvalHelpText)
        XCTAssertTrue(approved.hasMyActiveApproval)
    }

    func testAnApprovedPullRequestWithPendingWorkNeedsAttention() {
        var approved = item(
            mergeableState: "dirty",
            myApprovalStatus: .approved,
            findings: PullRequestFindings(total: 13, resolved: 12)
        )
        approved.myComments = PullRequestFindings(total: 1, resolved: 0)

        XCTAssertEqual(approved.pendingWork, [
            "tiene conflictos con la rama base",
            "1 de 13 minors sin corregir",
            "1 de 1 comentarios tuyos sin aplicar",
        ])
        XCTAssertTrue(approved.approvalNeedsAttention)
        XCTAssertTrue(approved.approvalHelpText?.hasPrefix("Esta PR tiene trabajo por hacer") == true)
        XCTAssertTrue(approved.hasMyActiveApproval)
    }

    func testALostApprovalCanBeRenewedEvenWithPendingWork() {
        let inOrder = item(myApprovalStatus: .lost, findings: PullRequestFindings(total: 2, resolved: 2))
        XCTAssertTrue(inOrder.approvalNeedsAttention)
        XCTAssertEqual(inOrder.approvalHelpText, "Perdió tu aprobación")
        XCTAssertFalse(inOrder.hasMyActiveApproval)

        let pending = item(myApprovalStatus: .lost, findings: PullRequestFindings(total: 2, resolved: 1))
        XCTAssertTrue(pending.approvalHelpText?.hasPrefix("Perdió tu aprobación y tiene trabajo por hacer") == true)
        XCTAssertFalse(pending.hasMyActiveApproval)
        XCTAssertFalse(item(hasMyComments: true).hasMyActiveApproval)
    }

    private func review(_ login: String, _ state: String, at time: TimeInterval, commit: String?) -> GitHubReview {
        GitHubReview(
            user: GitHubUser(login: login, type: "User"), state: state,
            submittedAt: Date(timeIntervalSince1970: time), commitId: commit
        )
    }

    /// PR abierta con sus indicadores calculados a partir de la actividad.
    private func opened(
        number: Int = 42,
        author: String = "contributor",
        head: String? = "head",
        draft: Bool = false,
        ciStatus: CIStatus? = .success,
        mergeableState: String? = "clean",
        requested: [String] = [],
        reviews: [GitHubReview] = [],
        issueComments: [GitHubComment] = []
    ) -> PullRequestItem {
        let pull = PullRequest(
            number: number, title: "PR \(number)", state: "open",
            createdAt: Date(timeIntervalSince1970: Double(number)), updatedAt: nil,
            user: GitHubUser(login: author, type: "User"),
            htmlUrl: URL(string: "https://github.com/acme/project/pull/\(number)")!,
            draft: draft, additions: 20, deletions: 10, changedFiles: 2, mergeableState: mergeableState,
            head: head.map(PullHead.init), labels: [], milestone: nil,
            requestedReviewers: requested.map { GitHubUser(login: $0, type: "User") }, ciStatus: ciStatus
        )
        return .open(
            pull: pull, repository: "acme/project", login: "myuser",
            reviews: reviews, issueComments: issueComments, inlineComments: [], threads: []
        )
    }

    private func item(
        number: Int = 42,
        state: String = "open",
        draft: Bool = false,
        createdAt: Date = .now,
        updatedAt: Date? = .now,
        mergeableState: String? = "clean",
        ciStatus: CIStatus? = .success,
        hasMyActivity: Bool = false,
        hasMyComments: Bool = false,
        myApprovalStatus: MyApprovalStatus = .none,
        findings: PullRequestFindings? = nil,
        approvalDate: Date? = nil,
        humanReviewCount: Int = 0,
        title: String = "Improve behavior",
        authorLogin: String = "contributor",
        labels: [GitHubLabel] = [],
        milestone: String? = nil,
        hasCurrentHeadReviewByMe: Bool = false,
        changesRequestedOnCurrentHead: Bool = false,
        hasFixesAfterReview: Bool = false
    ) -> PullRequestItem {
        let pull = PullRequest(
            number: number,
            title: title,
            state: state,
            createdAt: createdAt,
            updatedAt: updatedAt,
            user: GitHubUser(login: authorLogin, type: authorLogin.hasSuffix("[bot]") ? "Bot" : "User"),
            htmlUrl: URL(string: "https://github.com/acme/project/pull/\(number)")!,
            draft: draft,
            additions: 20,
            deletions: 10,
            changedFiles: 2,
            mergeableState: mergeableState,
            head: PullHead(sha: "abc"),
            labels: labels,
            milestone: milestone.map(GitHubMilestone.init),
            requestedReviewers: [],
            ciStatus: ciStatus
        )
        return PullRequestItem(
            pullRequest: pull,
            repository: "acme/project",
            currentUserLogin: "myuser",
            hasMyActivity: hasMyActivity,
            hasMyComments: hasMyComments,
            latestMyCommentUrl: nil,
            myApprovalStatus: myApprovalStatus,
            findings: findings,
            approvalDate: approvalDate,
            humanReviewCount: humanReviewCount,
            hasCurrentHeadReviewByMe: hasCurrentHeadReviewByMe,
            changesRequestedOnCurrentHead: changesRequestedOnCurrentHead,
            hasFixesAfterReview: hasFixesAfterReview,
            hasOtherCurrentHeadApproval: false,
            isReviewRequested: false
        )
    }
}
