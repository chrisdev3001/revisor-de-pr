import XCTest
@testable import ReviewDesk

final class ReviewNewsTests: XCTestCase {
    private func pull(
        _ number: Int, author: String = "ana", head: String = "head",
        ci: CIStatus? = .success, ciError: String? = nil, mergeable: String? = "clean",
        reviews: [(login: String, state: String, commit: String)] = []
    ) -> PullRequestItem {
        var pull = PullRequest(
            number: number, title: "Cambio \(number)", state: "open",
            createdAt: .now, updatedAt: nil, user: GitHubUser(login: author, type: "User"),
            htmlUrl: URL(string: "https://github.com/acme/project/pull/\(number)")!,
            draft: false, additions: 1, deletions: 1, changedFiles: 1, mergeableState: mergeable,
            head: PullHead(sha: head), labels: [], milestone: nil, requestedReviewers: [], ciStatus: ci
        )
        pull.ciError = ciError
        return .open(
            pull: pull, repository: "acme/project", login: "myuser",
            reviews: reviews.map {
                GitHubReview(user: GitHubUser(login: $0.login, type: "User"), state: $0.state, submittedAt: .now, commitId: $0.commit)
            },
            issueComments: [], inlineComments: [], threads: []
        )
    }

    private func reviewed(_ number: Int, head: String) -> PullRequestItem {
        pull(number, head: head, reviews: [("myuser", "COMMENTED", "viejo")])
    }

    private func mine(_ number: Int, head: String = "head", ci: CIStatus? = .success) -> PullRequestItem {
        pull(number, author: "myuser", head: head, ci: ci, reviews: [("ana", "APPROVED", head)])
    }

    func testEachKindOfNewsHasItsNotice() {
        var news = ReviewNews()
        XCTAssertEqual(news.take(from: [pull(1), reviewed(2, head: "nuevo"), mine(3)]), [
            ReviewNotice(kind: .candidate, title: "Nueva PR para revisar", body: "#1 Cambio 1"),
            ReviewNotice(kind: .myTurn, title: "Te toca: hay commits nuevos", body: "#2 Cambio 2"),
            ReviewNotice(kind: .readyToMerge, title: "Tu PR está lista para mergear", body: "#3 Cambio 3")
        ])
        XCTAssertEqual(ReviewNews.Kind.allCases.map(\.section), [.candidates, .commented, .mine])
    }

    func testSeveralNewsOfAKindShareOneNotice() {
        var news = ReviewNews()
        let notices = news.take(from: (1...5).map { pull($0) })
        XCTAssertEqual(notices.map(\.title), ["5 PR nuevas para revisar"])
        XCTAssertEqual(notices.first?.body, "#1 Cambio 1\n#2 Cambio 2\n#3 Cambio 3\ny 2 más")
    }

    func testWhatIsAlreadyInViewIsNotNews() {
        var news = ReviewNews()
        news.markSeen([pull(1), mine(2)])
        XCTAssertEqual(news.take(from: [pull(1), mine(2)]), [])
        XCTAssertEqual(news.take(from: [pull(1), mine(2), pull(3)]).map(\.body), ["#3 Cambio 3"])
        XCTAssertEqual(news.take(from: [pull(1), mine(2), pull(3)]), [])
    }

    func testAPullRequestThatComesAndGoesIsNotifiedOnce() {
        var news = ReviewNews()
        news.markSeen([pull(1, ci: .failure), mine(2, ci: .pending)])
        XCTAssertEqual(news.take(from: [pull(1), mine(2)]).map(\.kind), [.candidate, .readyToMerge])
        XCTAssertEqual(news.take(from: [pull(1, ci: .failure), mine(2, ci: .pending)]), [])
        XCTAssertEqual(news.take(from: [pull(1), mine(2)]), [])
    }

    func testNewCommitsAreNewsAgainOnlyInTheOnesIReviewedOrMine() {
        var news = ReviewNews()
        news.markSeen([pull(1, head: "a"), reviewed(2, head: "a"), mine(3, head: "a")])
        let notices = news.take(from: [pull(1, head: "b"), reviewed(2, head: "b"), mine(3, head: "b")])
        XCTAssertEqual(notices.map(\.kind), [.myTurn, .readyToMerge])
    }

    func testAMissingSignalDelaysTheNoticeUntilItIsKnown() {
        for item in [pull(1, mergeable: "unknown"), pull(1, mergeable: nil), pull(1, ci: nil, ciError: "Sin permiso")] {
            var news = ReviewNews()
            XCTAssertTrue(item.isCandidate)
            XCTAssertEqual(news.take(from: [item]), [])
            XCTAssertEqual(news.take(from: [pull(1)]).count, 1)
        }
        // Ni un repositorio sin CI ni una rama protegida son señales que falten.
        var news = ReviewNews()
        XCTAssertEqual(news.take(from: [pull(1, ci: nil), pull(2, mergeable: "blocked")]).map(\.title), ["2 PR nuevas para revisar"])
    }
}
