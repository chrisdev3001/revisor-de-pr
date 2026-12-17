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

    func testMonthWindowIsInclusiveAndUsesExactUTCInstants() {
        let query = ApprovalSearch.query(
            owner: "acme", repository: "project", login: "myuser",
            from: date(2026, 11, 1), before: date(2026, 12, 1)
        )
        XCTAssertEqual(
            query,
            "is:pr is:merged repo:acme/project reviewed-by:myuser updated:2026-10-31T23:00:00+00:00..2026-11-30T22:59:59+00:00"
        )
    }

    func testOpenEndedWindowsForCurrentMonthAndOlderCheck() {
        XCTAssertTrue(ApprovalSearch.query(owner: "a", repository: "b", login: "c", from: date(2026, 12, 1), before: nil)
            .hasSuffix("updated:>=2026-11-30T23:00:00+00:00"))
        XCTAssertTrue(ApprovalSearch.query(owner: "a", repository: "b", login: "c", from: nil, before: date(2026, 12, 1))
            .hasSuffix("updated:<2026-11-30T23:00:00+00:00"))
    }

    func testPathEncodesThePlusSignOfTheOffset() {
        let path = ApprovalSearch.path(query: "updated:>=2026-11-30T23:00:00+00:00", perPage: 100)
        XCTAssertFalse(path.contains("+"))
        XCTAssertTrue(path.contains("%2B00:00"))
        XCTAssertTrue(path.hasSuffix("&sort=updated&order=desc&per_page=100"))
    }

    func testMonthsGoFromTheCurrentMonthBackToTheOldestLoaded() {
        let months = ApprovalSearch.months(from: date(2026, 12, 14, 10), through: date(2026, 10, 1), calendar: calendar)
        XCTAssertEqual(months, [date(2026, 12, 1), date(2026, 11, 1), date(2026, 10, 1)])
        XCTAssertEqual(
            ApprovalSearch.months(from: date(2026, 12, 14), through: date(2026, 12, 1), calendar: calendar),
            [date(2026, 12, 1)]
        )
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
