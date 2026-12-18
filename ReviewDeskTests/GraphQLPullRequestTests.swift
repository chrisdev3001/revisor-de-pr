import XCTest
@testable import ReviewDesk

final class GraphQLPullRequestTests: XCTestCase {
    func testDecodesAPageOfOpenPullRequestsIntoTheRestShapes() throws {
        let response = try GraphQLPullRequestsResponse.decode(Data(Self.page.utf8))
        let connection = try XCTUnwrap(response.data?.repository?.pullRequests)
        XCTAssertEqual(connection.totalCount, 2)
        XCTAssertTrue(connection.hasMore)
        XCTAssertEqual(connection.pageInfo?.endCursor, "Y3Vyc29yOjI=")

        let node = try XCTUnwrap(connection.items.first)
        let pull = node.pullRequest
        XCTAssertEqual(pull.number, 7)
        XCTAssertEqual(pull.state, "open")
        XCTAssertEqual(pull.user.login, "ana")
        XCTAssertEqual(pull.head?.sha, "head2")
        XCTAssertEqual(pull.mergeableState, "clean")
        XCTAssertEqual(pull.ciStatus, .success)
        XCTAssertEqual(pull.labels.map(\.name), ["backend"])
        XCTAssertEqual(pull.milestone?.title, "v2")
        XCTAssertEqual(pull.requestedReviewers?.map(\.login), ["yo"])
        XCTAssertTrue(node.hasCompleteActivity)

        XCTAssertEqual(node.reviewList.map(\.commitId), ["head1", "head2"])
        XCTAssertEqual(node.reviewList.first?.user?.login, "yo")
        XCTAssertEqual(node.issueComments.first?.user?.login, "ci-helper[bot]")
        XCTAssertEqual(node.issueComments.first?.user?.type, "Bot")
        XCTAssertEqual(node.inlineComments.map(\.inReplyToId), [nil, 101])
        XCTAssertEqual(
            node.threads,
            [ReviewThreadInfo(rootAuthorLogin: "yo", rootAuthorIsBot: false, isResolved: true, commentCount: 2)]
        )
    }

    func testBuildsTheOpenItemFlagsFromTheGraphQLActivity() throws {
        let response = try GraphQLPullRequestsResponse.decode(Data(Self.page.utf8))
        let node = try XCTUnwrap(response.data?.repository?.pullRequests.items.first)

        let item = PullRequestItem.open(
            pull: node.pullRequest, repository: "acme/project", login: "yo",
            reviews: node.reviewList, issueComments: node.issueComments,
            inlineComments: node.inlineComments, threads: node.threads
        )

        XCTAssertTrue(item.hasMyActivity)
        XCTAssertTrue(item.hasMyComments)
        XCTAssertTrue(item.belongsInCommented)
        XCTAssertTrue(item.isReviewRequested)
        XCTAssertTrue(item.hasOtherCurrentHeadApproval)
        XCTAssertFalse(item.hasCurrentHeadReviewByMe)
        XCTAssertEqual(item.humanReviewCount, 2)
        XCTAssertEqual(item.myComments, PullRequestFindings(total: 1, resolved: 1))
        XCTAssertEqual(item.latestMyCommentUrl?.absoluteString, "https://github.com/acme/project/pull/7#discussion_r101")
    }

    func testAPullRequestWithTruncatedActivityIsCompletedSeparately() throws {
        let response = try GraphQLPullRequestsResponse.decode(Data(Self.page.utf8))
        let node = try XCTUnwrap(response.data?.repository?.pullRequests.items.last)

        XCTAssertFalse(node.hasCompleteActivity)
        // Un bot sin «[bot]» en GraphQL se ignora con las reglas por defecto.
        XCTAssertEqual(node.pullRequest.user.login, "dependabot[bot]")
        XCTAssertTrue(node.pullRequest.draft)
        XCTAssertEqual(node.pullRequest.mergeableState, "dirty")
        XCTAssertNil(node.pullRequest.ciStatus)
    }

    func testAnotherPageIsRequestedOnlyWhileThePagesArriveFull() throws {
        func page(_ count: Int) throws -> GraphQLConnection<GraphQLPullRequest.Name> {
            let nodes = Array(repeating: #"{"name":"x"}"#, count: count).joined(separator: ",")
            let json = #"{"pageInfo":{"hasNextPage":true,"endCursor":"c1"},"nodes":["# + nodes + "]}"
            return try JSONDecoder().decode(GraphQLConnection<GraphQLPullRequest.Name>.self, from: Data(json.utf8))
        }

        XCTAssertEqual(try page(50).nextCursor(pageSize: 50), "c1")
        XCTAssertNil(try page(49).nextCursor(pageSize: 50))
        XCTAssertNil(try page(0).nextCursor(pageSize: 50))
    }

    func testDecodesTheMergedSearchIntoRowsWithWhoMergedThem() throws {
        let response = try GraphQLSearchResponse.decode(Data(Self.search.utf8))
        let connection = try XCTUnwrap(response.data?.search?.connection)
        XCTAssertEqual(connection.totalCount, 2)
        XCTAssertNil(connection.nextCursor(pageSize: 50))

        let rows = connection.items.map { node in
            PullRequestItem.merged(
                pull: node.pullRequest, repository: "acme/project", login: "yo",
                reviews: node.reviewList, issueComments: node.issueComments,
                inlineComments: node.inlineComments, threads: node.threads
            )
        }
        let approved = try XCTUnwrap(rows.first)
        XCTAssertEqual(approved.pullRequest.state, "closed")
        XCTAssertEqual(approved.pullRequest.mergedBy?.login, "lead")
        XCTAssertEqual(approved.pullRequest.baseRefName, "develop")
        // Se agrupa y ordena por la fecha de merge, no por la de aprobación.
        XCTAssertEqual(approved.date, ISO8601DateFormatter().date(from: "2026-11-21T09:30:00Z"))
        XCTAssertNil(approved.pullRequest.ciStatus)
        XCTAssertNil(approved.pullRequest.additions)
        XCTAssertEqual(approved.myApprovalStatus, .approved)
        XCTAssertEqual(approved.approvalDate, ISO8601DateFormatter().date(from: "2026-11-20T09:00:00Z"))
        XCTAssertFalse(approved.belongsInCommented)
        // Mergeada sin mi approve: también se lista, sin mi aprobación ni quién la mergeó.
        let notApproved = try XCTUnwrap(rows.last)
        XCTAssertEqual(notApproved.myApprovalStatus, .none)
        XCTAssertNil(notApproved.pullRequest.mergedBy)
    }

    func testTheSearchCountDecodesWithoutNodes() throws {
        let response = try GraphQLSearchResponse.decode(Data(#"{"data":{"search":{"issueCount":3}}}"#.utf8))
        XCTAssertEqual(response.data?.search?.connection.totalCount, 3)
    }

    func testStatusCheckRollupMapsToCIStatusAndNeverInventsSuccess() {
        XCTAssertEqual(GraphQLPullRequest.ciStatus(rollupState: "SUCCESS"), .success)
        XCTAssertEqual(GraphQLPullRequest.ciStatus(rollupState: "FAILURE"), .failure)
        XCTAssertEqual(GraphQLPullRequest.ciStatus(rollupState: "ERROR"), .error)
        XCTAssertEqual(GraphQLPullRequest.ciStatus(rollupState: "PENDING"), .pending)
        XCTAssertEqual(GraphQLPullRequest.ciStatus(rollupState: "EXPECTED"), .pending)
        XCTAssertNil(GraphQLPullRequest.ciStatus(rollupState: nil))
    }

    func testMergeStateMatchesTheRestValues() {
        XCTAssertEqual(GraphQLPullRequest.mergeableState(mergeStateStatus: "BEHIND", mergeable: "MERGEABLE"), "behind")
        XCTAssertEqual(GraphQLPullRequest.mergeableState(mergeStateStatus: "DRAFT", mergeable: "CONFLICTING"), "dirty")
        XCTAssertEqual(GraphQLPullRequest.mergeableState(mergeStateStatus: "UNKNOWN", mergeable: "UNKNOWN"), "unknown")
        XCTAssertNil(GraphQLPullRequest.mergeableState(mergeStateStatus: nil, mergeable: nil))
        XCTAssertEqual(ConflictStatus(mergeableState: "unknown"), .unconfirmed)
    }

    func testGraphQLErrorsAreRateLimitedOnlyWhenTheHeadersSaySo() {
        let limited = graphQLError(headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1800000000"])
        let other = graphQLError(headers: ["X-RateLimit-Remaining": "4000"])

        XCTAssertTrue(limited.isRateLimit)
        XCTAssertFalse(other.isRateLimit)
        XCTAssertTrue(other.localizedDescription.contains("«Something went wrong»"))
    }

    private func graphQLError(headers: [String: String]) -> GitHubError {
        let response = HTTPURLResponse(
            url: URL(string: "https://api.github.com/graphql")!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        return GitHubError.fromGraphQL(response, message: "Something went wrong")
    }

    private static let search = #"""
    {
      "data": {
        "search": {
          "issueCount": 2,
          "pageInfo": { "hasNextPage": false, "endCursor": "Y3Vyc29yOjI=" },
          "nodes": [
            {
              "number": 3,
              "title": "Arregla login",
              "state": "MERGED",
              "createdAt": "2026-11-10T10:00:00Z",
              "updatedAt": "2026-11-21T10:00:00Z",
              "url": "https://github.com/acme/project/pull/3",
              "isDraft": false,
              "baseRefName": "develop",
              "mergedAt": "2026-11-21T09:30:00Z",
              "mergedBy": { "login": "lead", "__typename": "User" },
              "author": { "login": "ana", "__typename": "User" },
              "labels": { "nodes": [] },
              "milestone": null,
              "reviews": {
                "pageInfo": { "hasNextPage": false, "endCursor": null },
                "nodes": [
                  {
                    "author": { "login": "yo", "__typename": "User" },
                    "state": "APPROVED",
                    "submittedAt": "2026-11-20T09:00:00Z",
                    "body": "",
                    "url": "https://github.com/acme/project/pull/3#pullrequestreview-5",
                    "commit": { "oid": "h1" }
                  }
                ]
              },
              "comments": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
              "reviewThreads": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] }
            },
            {
              "number": 4,
              "title": "Refactor",
              "state": "MERGED",
              "createdAt": "2026-11-12T10:00:00Z",
              "updatedAt": "2026-11-22T10:00:00Z",
              "url": "https://github.com/acme/project/pull/4",
              "isDraft": false,
              "author": { "login": "luis", "__typename": "User" },
              "labels": { "nodes": [] },
              "milestone": null,
              "reviews": {
                "pageInfo": { "hasNextPage": false, "endCursor": null },
                "nodes": [
                  {
                    "author": { "login": "yo", "__typename": "User" },
                    "state": "COMMENTED",
                    "submittedAt": "2026-11-15T09:00:00Z",
                    "body": "Una duda",
                    "url": "https://github.com/acme/project/pull/4#pullrequestreview-6",
                    "commit": { "oid": "h2" }
                  }
                ]
              },
              "comments": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
              "reviewThreads": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] }
            }
          ]
        }
      }
    }
    """#

    private static let page = #"""
    {
      "data": {
        "repository": {
          "pullRequests": {
            "totalCount": 2,
            "pageInfo": { "hasNextPage": true, "endCursor": "Y3Vyc29yOjI=" },
            "nodes": [
              {
                "number": 7,
                "title": "Añade caché",
                "state": "OPEN",
                "createdAt": "2026-11-01T10:00:00Z",
                "updatedAt": "2026-11-03T10:00:00Z",
                "url": "https://github.com/acme/project/pull/7",
                "isDraft": false,
                "additions": 40,
                "deletions": 5,
                "changedFiles": 3,
                "mergeable": "MERGEABLE",
                "mergeStateStatus": "CLEAN",
                "headRefOid": "head2",
                "author": { "login": "ana", "__typename": "User" },
                "labels": { "nodes": [{ "name": "backend" }] },
                "milestone": { "title": "v2" },
                "reviewRequests": { "nodes": [{ "requestedReviewer": { "login": "yo" } }, { "requestedReviewer": {} }] },
                "reviews": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": [
                    {
                      "author": { "login": "yo", "__typename": "User" },
                      "state": "COMMENTED",
                      "submittedAt": "2026-11-02T10:00:00Z",
                      "body": "",
                      "url": "https://github.com/acme/project/pull/7#pullrequestreview-1",
                      "commit": { "oid": "head1" }
                    },
                    {
                      "author": { "login": "luis", "__typename": "User" },
                      "state": "APPROVED",
                      "submittedAt": "2026-11-03T10:00:00Z",
                      "body": "",
                      "url": "https://github.com/acme/project/pull/7#pullrequestreview-2",
                      "commit": { "oid": "head2" }
                    }
                  ]
                },
                "comments": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": [
                    {
                      "author": { "login": "ci-helper", "__typename": "Bot" },
                      "url": "https://github.com/acme/project/pull/7#issuecomment-9",
                      "createdAt": "2026-11-01T11:00:00Z"
                    }
                  ]
                },
                "reviewThreads": {
                  "pageInfo": { "hasNextPage": false, "endCursor": null },
                  "nodes": [
                    {
                      "isResolved": true,
                      "comments": {
                        "totalCount": 2,
                        "nodes": [
                          {
                            "databaseId": 101,
                            "url": "https://github.com/acme/project/pull/7#discussion_r101",
                            "createdAt": "2026-11-02T10:30:00Z",
                            "author": { "login": "yo", "__typename": "User" },
                            "replyTo": null
                          },
                          {
                            "databaseId": 102,
                            "url": "https://github.com/acme/project/pull/7#discussion_r102",
                            "createdAt": "2026-11-02T12:00:00Z",
                            "author": { "login": "ana", "__typename": "User" },
                            "replyTo": { "databaseId": 101 }
                          }
                        ]
                      }
                    }
                  ]
                },
                "commits": { "nodes": [{ "commit": { "statusCheckRollup": { "state": "SUCCESS" } } }] }
              },
              {
                "number": 8,
                "title": "Bump lodash",
                "state": "OPEN",
                "createdAt": "2026-11-05T10:00:00Z",
                "updatedAt": null,
                "url": "https://github.com/acme/project/pull/8",
                "isDraft": true,
                "additions": 1,
                "deletions": 1,
                "changedFiles": 1,
                "mergeable": "CONFLICTING",
                "mergeStateStatus": "DRAFT",
                "headRefOid": "abc",
                "author": { "login": "dependabot", "__typename": "Bot" },
                "labels": { "nodes": [] },
                "milestone": null,
                "reviewRequests": { "nodes": [] },
                "reviews": { "pageInfo": { "hasNextPage": true, "endCursor": "x" }, "nodes": [] },
                "comments": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "reviewThreads": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [] },
                "commits": { "nodes": [{ "commit": { "statusCheckRollup": null } }] }
              }
            ]
          }
        }
      }
    }
    """#
}

final class GraphQLPageSizeTests: XCTestCase {
    private func failing(with status: Int, above limit: Int, sizes: inout [Int], size: Int) throws -> Int {
        sizes.append(size)
        if size > limit { throw GitHubError.server(GitHubErrorDetails(statusCode: status)) }
        return size
    }

    func testRetriesWithSmallerPagesOnGatewayTimeout() async throws {
        var sizes: [Int] = []
        let (_, used) = try await GraphQLPageSize.retryingOnTimeout(startingAt: 10) {
            try failing(with: 504, above: 5, sizes: &sizes, size: $0)
        }
        XCTAssertEqual(sizes, [10, 5])
        XCTAssertEqual(used, 5)
    }

    func testGivesUpWhenTheSmallestPageAlsoTimesOut() async {
        var sizes: [Int] = []
        do {
            _ = try await GraphQLPageSize.retryingOnTimeout(startingAt: 10) {
                try failing(with: 502, above: 0, sizes: &sizes, size: $0)
            }
            XCTFail("Debía fallar")
        } catch {
            XCTAssertEqual(sizes, [10, 5])
        }
    }

    func testOtherErrorsAreNotRetried() async {
        var sizes: [Int] = []
        do {
            _ = try await GraphQLPageSize.retryingOnTimeout(startingAt: 10) {
                try failing(with: 500, above: 0, sizes: &sizes, size: $0)
            }
            XCTFail("Debía fallar")
        } catch {
            XCTAssertEqual(sizes, [10])
        }
    }
}
