import XCTest
@testable import ReviewDesk

final class GitHubErrorTests: XCTestCase {
    func testUnauthorizedQuotesGitHubAndLeadsBackToTheTokenScreen() {
        let error = map(401, body: #"{"message":"Bad credentials"}"#)

        XCTAssertTrue(error.isUnauthorized)
        let text = error.localizedDescription
        XCTAssertTrue(text.contains("HTTP 401"))
        XCTAssertTrue(text.contains("«Bad credentials»"))
        XCTAssertEqual(AppPhase.afterFailure(error, hasLoadedData: true), .setup)
    }

    func testForbiddenWithSSOHeaderMentionsSSOOnlyWhenGitHubSaysSo() {
        let sso = map(403, headers: ["X-GitHub-SSO": "required; url=https://github.com/orgs/acme/sso?x=1"])
        let plain = map(403, body: #"{"message":"Resource not accessible by personal access token"}"#)

        XCTAssertTrue(sso.localizedDescription.contains("SSO"))
        XCTAssertFalse(plain.localizedDescription.contains("SSO"))
        XCTAssertTrue(plain.localizedDescription.contains("«Resource not accessible by personal access token»"))
        XCTAssertFalse(plain.isRateLimit)
    }

    func testRateLimitIsDetectedFromGitHubHeadersOnly() {
        let primary = map(403, headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1800000000"])
        let secondary = map(403, headers: ["Retry-After": "60"])
        let tooMany = map(429)
        let forbidden = map(403, headers: ["X-RateLimit-Remaining": "4999"])

        XCTAssertTrue(primary.isRateLimit)
        XCTAssertTrue(secondary.isRateLimit)
        XCTAssertTrue(secondary.localizedDescription.contains("60 s"))
        XCTAssertTrue(tooMany.isRateLimit)
        XCTAssertFalse(forbidden.isRateLimit)
        XCTAssertEqual(AppPhase.afterFailure(primary, hasLoadedData: true), .ready)
        XCTAssertEqual(AppPhase.afterFailure(primary, hasLoadedData: false), .setup)
    }

    func testRepositoryNotFoundReportsClassicScopesWithoutClaimingTheCause() {
        guard case .notFound(let noScopes) = map(404, headers: ["X-OAuth-Scopes": ""]),
              case .notFound(let withRepo) = map(404, headers: ["X-OAuth-Scopes": "repo, read:org"]),
              case .notFound(let fineGrained) = map(404) else {
            return XCTFail("404 debe mapearse a notFound")
        }

        let classicWithout = GitHubError.repositoryNotFound("acme/project", noScopes).localizedDescription
        let classicWith = GitHubError.repositoryNotFound("acme/project", withRepo).localizedDescription
        let fine = GitHubError.repositoryNotFound("acme/project", fineGrained).localizedDescription

        XCTAssertTrue(classicWithout.contains("acme/project"))
        XCTAssertTrue(classicWithout.contains("tanto si el repositorio no existe como si el token no tiene acceso"))
        XCTAssertTrue(classicWithout.contains("Scopes del token clásico según GitHub: ninguno"))
        XCTAssertTrue(classicWith.contains("según GitHub: repo, read:org"))
        XCTAssertFalse(fine.contains("Scopes"))
    }

    func testDecodingFailureDetailsNameTheEndpointTheFieldAndTheBody() {
        let details = decodingDetails(#"[{"login":"ana"},{"login":42}]"#)

        XCTAssertTrue(details.contains("GET https://api.github.com/repos/acme/project/pulls"))
        XCTAssertTrue(details.contains("HTTP 200"))
        XCTAssertTrue(details.contains("El tipo no coincide"))
        XCTAssertTrue(details.contains("Campo: [1].login"))
        XCTAssertTrue(details.contains(#"{"login":42}"#))
    }

    func testInvalidJSONDetailsShowWhatCameBack() {
        let details = decodingDetails("<html>Gateway timeout</html>")

        XCTAssertTrue(details.contains("JSON inválido"))
        XCTAssertTrue(details.contains("<html>Gateway timeout</html>"))
    }

    private func decodingDetails(_ body: String) -> String {
        let response = HTTPURLResponse(
            url: URL(string: "https://api.github.com/repos/acme/project/pulls")!,
            statusCode: 200, httpVersion: nil, headerFields: nil
        )!
        do {
            _ = try GitHubResponse.decode([GitHubUser].self, from: Data(body.utf8), http: response)
            XCTFail("La decodificación debía fallar")
            return ""
        } catch {
            return ErrorReport.details(for: error)
        }
    }

    private func map(_ status: Int, headers: [String: String] = [:], body: String = "{}") -> GitHubError {
        let response = HTTPURLResponse(
            url: URL(string: "https://api.github.com/repos/acme/project/pulls")!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        return GitHubError.from(response, body: Data(body.utf8))
    }
}
