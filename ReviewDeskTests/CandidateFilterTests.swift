import XCTest
@testable import ReviewDesk

final class CandidateFilterTests: XCTestCase {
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
        XCTAssertTrue(item(hasMyActivity: true).isCandidate)
        XCTAssertTrue(item(humanReviewCount: 1).isCandidate)
        XCTAssertFalse(item(hasCurrentHeadReviewByMe: true).isCandidate)
        XCTAssertFalse(item(changesRequestedOnCurrentHead: true).isCandidate)
        XCTAssertFalse(item(authorLogin: "myuser").isCandidate)
        XCTAssertFalse(item(authorLogin: "dependabot[bot]").isCandidate)
        XCTAssertFalse(item(title: "WIP: changes").isCandidate)
        XCTAssertFalse(item(labels: [GitHubLabel(name: "do-not-review")]).isCandidate)
    }

    func testAReviewOnAnOlderCommitRemainsEligibleForRereview() {
        let rereview = item(hasMyActivity: true, humanReviewCount: 1, hasFixesAfterReview: true)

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

    private func item(
        state: String = "open",
        draft: Bool = false,
        mergeableState: String? = "clean",
        ciStatus: CIStatus? = .success,
        hasMyActivity: Bool = false,
        humanReviewCount: Int = 0,
        title: String = "Improve behavior",
        authorLogin: String = "contributor",
        labels: [GitHubLabel] = [],
        hasCurrentHeadReviewByMe: Bool = false,
        changesRequestedOnCurrentHead: Bool = false,
        hasFixesAfterReview: Bool = false
    ) -> PullRequestItem {
        let pull = PullRequest(
            number: 42,
            title: title,
            state: state,
            createdAt: .now,
            updatedAt: .now,
            user: GitHubUser(login: authorLogin, type: authorLogin.hasSuffix("[bot]") ? "Bot" : "User"),
            htmlUrl: URL(string: "https://github.com/acme/project/pull/42")!,
            draft: draft,
            additions: 20,
            deletions: 10,
            changedFiles: 2,
            mergeableState: mergeableState,
            head: PullHead(sha: "abc"),
            labels: labels,
            requestedReviewers: [],
            ciStatus: ciStatus
        )
        return PullRequestItem(
            pullRequest: pull,
            repository: "acme/project",
            currentUserLogin: "myuser",
            hasMyActivity: hasMyActivity,
            approvalDate: nil,
            humanReviewCount: humanReviewCount,
            hasCurrentHeadReviewByMe: hasCurrentHeadReviewByMe,
            changesRequestedOnCurrentHead: changesRequestedOnCurrentHead,
            hasFixesAfterReview: hasFixesAfterReview,
            hasOtherCurrentHeadApproval: false,
            isReviewRequested: false
        )
    }
}
