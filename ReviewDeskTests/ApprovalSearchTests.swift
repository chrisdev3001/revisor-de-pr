import XCTest
@testable import ReviewDesk

final class ApprovalSearchTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
        return calendar
    }()

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testFirstPageHasNoDateLimitAndLaterPagesUseExactUTCInstants() {
        XCTAssertEqual(
            MergedSearch.query(owner: "acme", repository: "project", base: "develop", author: "myuser", before: nil),
            "is:pr is:merged repo:acme/project base:develop author:myuser sort:updated-desc"
        )
        XCTAssertEqual(
            MergedSearch.query(
                owner: "acme", repository: "project", base: "release-2.0", author: nil, before: date(2026, 12, 1)
            ),
            "is:pr is:merged repo:acme/project base:release-2.0 sort:updated-desc updated:<2026-11-30T23:00:00+00:00"
        )
    }

    func testTheAuthorDefaultsToTheConnectedUserAndAllSearchesEveryAuthor() {
        XCTAssertEqual(MergedAuthor.currentUser.login(currentUser: "me"), "me")
        XCTAssertNil(MergedAuthor.all.login(currentUser: "me"))
        XCTAssertEqual(MergedAuthor.login("ana").login(currentUser: "me"), "ana")
        XCTAssertEqual(MergedSearch.defaultBaseBranch, "develop")
    }

    func testOnlyDevelopAndReleaseBranchesAreOffered() {
        XCTAssertTrue(MergedSearch.isOfferedBranch("develop"))
        XCTAssertTrue(MergedSearch.isOfferedBranch("release/1.2"))
        XCTAssertFalse(MergedSearch.isOfferedBranch("release/"))
        XCTAssertFalse(MergedSearch.isOfferedBranch("release"))
        XCTAssertFalse(MergedSearch.isOfferedBranch("main"))
        XCTAssertFalse(MergedSearch.isOfferedBranch("feature/release/x"))
    }

    func testABranchWithSpacesOrColonsIsQuoted() {
        XCTAssertEqual(MergedSearch.quoted("release/2.0"), "release/2.0")
        XCTAssertEqual(MergedSearch.quoted("hot fix"), "\"hot fix\"")
    }

    func testProgressAdvancesToTheOldestUpdateAndStopsOnTheLastPage() {
        var progress = MergedSearch.Progress()
        XCTAssertNil(progress.searchBefore)
        progress.record([(1, date(2026, 12, 10)), (2, date(2026, 12, 5))], totalCount: 3)
        XCTAssertFalse(progress.isExhausted)
        XCTAssertEqual(progress.searchBefore, date(2026, 12, 5).addingTimeInterval(1))
        progress.record([(2, date(2026, 12, 5)), (3, date(2026, 11, 1))], totalCount: 2)
        XCTAssertTrue(progress.isExhausted)
        XCTAssertEqual(progress.seen, [1, 2, 3])
    }

    func testProgressStopsWhenAPageBringsNothingNew() {
        var progress = MergedSearch.Progress()
        progress.record([(1, date(2026, 12, 10))], totalCount: 5)
        progress.record([(1, date(2026, 12, 10))], totalCount: 5)
        XCTAssertTrue(progress.isExhausted)
    }

    func testOnlyApprovalsThatCannotBePrecededByUnsearchedOnesAreVisible() {
        func item(_ number: Int, approved: Date) -> PullRequestItem {
            PullRequestItem(
                pullRequest: PullRequest(
                    number: number, title: "PR", state: "closed", createdAt: approved, updatedAt: approved,
                    user: GitHubUser(login: "alice", type: "User"),
                    htmlUrl: URL(string: "https://github.com/acme/project/pull/\(number)")!,
                    draft: false, additions: nil, deletions: nil, changedFiles: nil, mergeableState: nil,
                    head: nil, labels: [], milestone: nil, requestedReviewers: nil
                ),
                repository: "acme/project", currentUserLogin: "myuser",
                hasMyActivity: false, hasMyComments: false, latestMyCommentUrl: nil,
                myApprovalStatus: .approved, findings: nil, myComments: nil, approvalDate: approved,
                humanReviewCount: 0, hasCurrentHeadReviewByMe: false, changesRequestedOnCurrentHead: false,
                hasFixesAfterReview: false, hasOtherCurrentHeadApproval: false, isReviewRequested: false
            )
        }
        let items = [item(1, approved: date(2026, 10, 1)), item(2, approved: date(2026, 12, 8)), item(3, approved: date(2026, 12, 9))]
        var progress = MergedSearch.Progress()
        XCTAssertTrue(progress.visible(items, limit: 20).isEmpty)
        progress.record([(3, date(2026, 12, 10)), (2, date(2026, 12, 8)), (1, date(2026, 12, 5))], totalCount: 9)
        XCTAssertEqual(progress.visible(items, limit: 20).map(\.id), [3, 2])
        XCTAssertEqual(progress.visible(items, limit: 1).map(\.id), [3])
        progress.record([(4, date(2026, 9, 1))], totalCount: 1)
        XCTAssertEqual(progress.visible(items, limit: 20).map(\.id), [3, 2, 1])
    }
}

final class PullRequestReviewURLTests: XCTestCase {
    func testAppendsFilesAndSubmitReviewAnchor() {
        let url = URL(string: "https://github.com/acme/project/pull/2145")!
        XCTAssertEqual(
            PullRequestReviewURL.submitReviewURL(for: url).absoluteString,
            "https://github.com/acme/project/pull/2145/files#submit-review"
        )
    }

    func testHandlesTrailingSlashAndExistingFilesSuffix() {
        let withSlash = URL(string: "https://github.com/acme/project/pull/2145/")!
        let withFiles = URL(string: "https://github.com/acme/project/pull/2145/files")!
        XCTAssertEqual(
            PullRequestReviewURL.submitReviewURL(for: withSlash).absoluteString,
            "https://github.com/acme/project/pull/2145/files#submit-review"
        )
        XCTAssertEqual(
            PullRequestReviewURL.submitReviewURL(for: withFiles).absoluteString,
            "https://github.com/acme/project/pull/2145/files#submit-review"
        )
    }
}

final class ReviewRequestMessageTests: XCTestCase {
    private let urls = [
        URL(string: "https://github.com/acme/project/pull/1")!,
        URL(string: "https://github.com/acme/project/pull/2")!
    ]
    private let links = "https://github.com/acme/project/pull/1\nhttps://github.com/acme/project/pull/2"

    func testPlaceholderIsReplacedByOneLinkPerLine() {
        XCTAssertEqual(
            ReviewRequestMessage.text(template: "Hola\n{{prs}}\nGracias", urls: urls),
            "Hola\n\(links)\nGracias"
        )
    }

    func testLinksAreAppendedWhenTheTemplateHasNoPlaceholder() {
        XCTAssertEqual(ReviewRequestMessage.text(template: "Hola", urls: urls), "Hola\n\n\(links)")
    }
}

final class ConfigurationTests: XCTestCase {
    func testAPIBaseURLRequiresHTTPSAndDropsTrailingSlash() {
        XCTAssertEqual(GitHubAPI.baseURL(from: " https://api.github.com/ ")?.absoluteString, "https://api.github.com")
        XCTAssertEqual(
            GitHubAPI.baseURL(from: "https://git.example.com/api/v3")?.absoluteString,
            "https://git.example.com/api/v3"
        )
        XCTAssertNil(GitHubAPI.baseURL(from: "http://api.github.com"))
        XCTAssertNil(GitHubAPI.baseURL(from: "api.github.com"))
        XCTAssertNil(GitHubAPI.baseURL(from: ""))
    }

    func testPathsKeepTheEnterpriseAPIPrefix() {
        let base = URL(string: "https://git.example.com/api/v3")!
        XCTAssertEqual(
            GitHubAPI.url(for: "/repos/acme/project/pulls?per_page=100", base: base)?.absoluteString,
            "https://git.example.com/api/v3/repos/acme/project/pulls?per_page=100"
        )
        XCTAssertEqual(GitHubAPI.graphQLURL(base: base)?.absoluteString, "https://git.example.com/api/graphql")
        let dotCom = URL(string: "https://api.github.com")!
        XCTAssertEqual(GitHubAPI.graphQLURL(base: dotCom)?.absoluteString, "https://api.github.com/graphql")
    }

    func testAbsolutePaginationLinksMustStayOnTheSameHost() {
        let base = URL(string: "https://api.github.com")!
        XCTAssertNotNil(GitHubAPI.url(for: "https://api.github.com/repositories/1/pulls?page=2", base: base))
        XCTAssertNil(GitHubAPI.url(for: "https://evil.example.com/pulls?page=2", base: base))
        XCTAssertNil(GitHubAPI.url(for: "http://api.github.com/pulls?page=2", base: base))
    }

    func testConnectionSettingsRequireOwnerAndRepository() throws {
        let defaults = UserDefaults(suiteName: "ConfigurationTests")!
        defaults.removePersistentDomain(forName: "ConfigurationTests")
        XCTAssertThrowsError(try ConnectionSettings.load(from: defaults)) {
            XCTAssertEqual($0 as? ConfigurationError, .missingRepository)
        }
        defaults.set(" acme ", forKey: SettingsKey.owner)
        defaults.set("project", forKey: SettingsKey.repository)
        let settings = try ConnectionSettings.load(from: defaults)
        XCTAssertEqual(settings.owner, "acme")
        XCTAssertEqual(settings.baseURL.absoluteString, GitHubAPI.defaultBaseURL)
        defaults.set("http://insecure.example.com", forKey: SettingsKey.apiBaseURL)
        XCTAssertThrowsError(try ConnectionSettings.load(from: defaults)) {
            XCTAssertEqual($0 as? ConfigurationError, .invalidAPIURL)
        }
        defaults.removePersistentDomain(forName: "ConfigurationTests")
    }

    func testRulesListsAreTrimmedAndLowercased() {
        XCTAssertEqual(ReviewRules.list(" Blocked ,, WIP,"), ["blocked", "wip"])
    }
}
