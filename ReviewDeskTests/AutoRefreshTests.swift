import XCTest
@testable import ReviewDesk

final class AutoRefreshTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func after(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    private func recorded(_ error: Error? = nil) -> AutoRefresh {
        var refresh = AutoRefresh()
        refresh.record(error, at: start)
        return refresh
    }

    func testItIsDueOnlyAfterTheInterval() {
        XCTAssertFalse(recorded().isDue(everyMinutes: 10, at: after(9.9)))
        XCTAssertTrue(recorded().isDue(everyMinutes: 10, at: after(10)))
        XCTAssertFalse(recorded().isDue(everyMinutes: 30, at: after(10)))
    }

    func testItIsNeverDueWhenDisabledOrBeforeTheFirstLoad() {
        XCTAssertFalse(recorded().isDue(everyMinutes: 0, at: after(10_000)))
        XCTAssertFalse(AutoRefresh().isDue(everyMinutes: 5, at: after(10_000)))
    }

    func testAFailureWaitsForAnotherInterval() {
        let refresh = recorded(URLError(.notConnectedToInternet))
        XCTAssertFalse(refresh.isDue(everyMinutes: 10, at: after(5)))
        XCTAssertTrue(refresh.isDue(everyMinutes: 10, at: after(10)))
    }

    func testTheRateLimitIsRespectedEvenIfTheIntervalHasPassed() {
        var details = GitHubErrorDetails(statusCode: 403)
        details.rateLimitReset = after(40)
        let primary = recorded(GitHubError.rateLimited(details))
        XCTAssertFalse(primary.isDue(everyMinutes: 10, at: after(39)))
        XCTAssertTrue(primary.isDue(everyMinutes: 10, at: after(40)))

        // `Retry-After` manda sobre la hora de restablecimiento.
        details.retryAfter = 20 * 60
        let secondary = recorded(GitHubError.rateLimited(details))
        XCTAssertFalse(secondary.isDue(everyMinutes: 10, at: after(19)))
        XCTAssertTrue(secondary.isDue(everyMinutes: 10, at: after(20)))

        // Sin fecha, basta con esperar el intervalo.
        let unknown = recorded(GitHubError.rateLimited(GitHubErrorDetails(statusCode: 429)))
        XCTAssertFalse(unknown.isDue(everyMinutes: 10, at: after(9)))
        XCTAssertTrue(unknown.isDue(everyMinutes: 10, at: after(10)))
    }

    func testARejectedTokenPausesItUntilALoadWorks() {
        var refresh = recorded(GitHubError.unauthorized(GitHubErrorDetails(statusCode: 401)))
        XCTAssertFalse(refresh.isDue(everyMinutes: 5, at: after(1_000)))
        refresh.record(URLError(.timedOut), at: after(1_000))
        XCTAssertFalse(refresh.isDue(everyMinutes: 5, at: after(2_000)))
        refresh.record(nil, at: after(2_000))
        XCTAssertTrue(refresh.isDue(everyMinutes: 5, at: after(2_005)))
    }

    func testAClockSetBackDoesNotStopIt() {
        XCTAssertTrue(recorded().isDue(everyMinutes: 10, at: after(-60)))
    }

    func testAnUnknownIntervalFallsBackToTheDefault() {
        let suite = "AutoRefreshTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(AutoRefresh.minutes(from: defaults), 10)
        defaults.set(0, forKey: SettingsKey.autoRefreshMinutes)
        XCTAssertEqual(AutoRefresh.minutes(from: defaults), 0)
        for invalid in [-5, 1, 7] {
            defaults.set(invalid, forKey: SettingsKey.autoRefreshMinutes)
            XCTAssertEqual(AutoRefresh.minutes(from: defaults), 10)
        }
        defaults.set("cinco", forKey: SettingsKey.autoRefreshMinutes)
        XCTAssertEqual(AutoRefresh.minutes(from: defaults), 10)
    }
}

final class ScrollAnchorTests: XCTestCase {
    func testTheRowInViewIsFoundAfterTheChange() {
        let destination = ScrollAnchor.AnchorView.destination
        XCTAssertEqual(destination(1, ["a", "b", "c"], ["x", "y", "a", "b", "c"]), 3)
        XCTAssertEqual(destination(1, ["a", "b", "c"], ["b", "c"]), 0)
        // Si la fila desaparece, la siguiente que quede ocupa su lugar.
        XCTAssertEqual(destination(1, ["a", "b", "c"], ["x", "a", "c"]), 2)
        XCTAssertNil(destination(2, ["a", "b", "c"], ["a", "b"]))
        XCTAssertNil(destination(5, ["a"], ["a"]))
    }
}
