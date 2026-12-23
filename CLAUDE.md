# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Review Desk: a native macOS (14+) SwiftUI app that lists a GitHub repo's pull requests in four sections: **Comentadas** (PRs I've commented on), **Mis PR** (my own open PRs, which appear in no other open section), **Para revisar** (review candidates) and **Mergeadas** (all PRs merged into a chosen base branch, by a chosen author, loaded month by month). It only reads from GitHub: `GET` requests to the REST API and read-only GraphQL queries (a GraphQL query is sent as a `POST`). Opening a PR is handed off to the default browser. The UI text, code comments and README are in Spanish; keep new user-facing strings in Spanish.

No package manager and no third-party dependencies, only Apple's frameworks (AppKit, SwiftUI, Security, UserNotifications). Its git remote is `origin` on GitHub; other sessions may push to it, so fetch before committing on `main`.

## Commands

```sh
# Release build → build/Build/Products/Release/ReviewDesk.app
xcodebuild -project ReviewDesk.xcodeproj -scheme ReviewDesk \
  -configuration Release -destination 'platform=macOS' \
  -derivedDataPath build build

# All tests (XCTest)
xcodebuild -project ReviewDesk.xcodeproj -scheme ReviewDesk \
  -destination 'platform=macOS,arch=arm64' test

# Single test class or method
xcodebuild -project ReviewDesk.xcodeproj -scheme ReviewDesk \
  -destination 'platform=macOS,arch=arm64' test \
  -only-testing:ReviewDeskTests/CandidateFilterTests/testAReviewOnAnOlderCommitRemainsEligibleForRereview
```

There is no linter configured. `build/` is gitignored output. The top-level `Contents/` folder is a stray copy of a built app bundle, not source, and is gitignored.

The Xcode project does not use synchronized folders: a new source or test file must also be registered in `ReviewDesk.xcodeproj/project.pbxproj` (file reference, group and Sources build phase), or it will not compile.

## Architecture

The app code is in `ReviewDesk/`, in flat files grouped by role:

- Views: `ReviewDeskApp` (entry point and `RootView`), `ReviewDeskView` (window, sections and loading overlay), `MergedListView` (Mergeadas), `PullRequestFilterBar`, `PullRequestRow` (table header and rows), `SettingsView` (Ajustes and the connection form) and `ReviewRequestMessage` (the message that asks for reviews, and its button).
- State: `ReviewDeskModel` (with `AppPhase`), `Settings` (`SettingsKey`, `GitHubAPI`, `ConnectionSettings`, `ReviewRules`) and `KeychainTokenStore`.
- Logic without UI or network: `PullRequestItem` (flags, findings, ranking), `CandidateFilter` (filters and sorting) and `MergedSearch`.
- GitHub: `GitHubClient` (requests), `GitHubModels` (REST shapes), `GraphQLModels` (GraphQL responses and their conversion) and `GitHubError` (errors and REST decoding).

The tests use `@testable import ReviewDesk` and run hosted inside the app (`TEST_HOST`). They cover the pure logic (`CandidateFilterTests`, `GitHubErrorTests`, `ApprovalSearchTests`, which also holds `ConfigurationTests`), the decoding of a sample GraphQL page of open PRs (`GraphQLPullRequestTests`) and the whole `GitHubClient` against simulated HTTP responses (`GitHubClientTests`: pagination, retries, errors and PRs completed by REST). For the latter, `GitHubClient.session` is replaced by one that uses `StubURLProtocol`; tests never touch the network.

- **Views**: `ReviewDeskApp` → `RootView` switches on `AppPhase` (`starting`/`setup`/`loading`/`ready`). `ReviewDeskView` shows the sections, which come from `ReviewSection`. The active section and whether Ajustes is open live in the model, because the menu shortcuts (`ReviewDeskCommands`) change them too. Settings live in `UserDefaults` under the keys in `SettingsKey`: API base URL (default `https://api.github.com`; GitHub Enterprise Server uses `https://<host>/api/v3`), owner and repo (no defaults: never hardcode a real organization or repo), and the `ReviewRules` lists. `ConnectionSettings.load()` validates them (https only) and its `key` identifies what is loaded. `SavedFilters` keeps each tab's filters and order (as JSON, with the `key` of their repository; anything unreadable falls back to the defaults). `GitHubAPI` builds every URL; absolute pagination links are accepted only on the API host, so the token never goes elsewhere.
- **`ReviewDeskModel`** (`@MainActor` ObservableObject): it owns the phase, the loaded items, progress and errors. It reads the token from the Keychain **once per run** and caches it, because ad hoc–signed builds trigger a Keychain prompt each time. `init(defaults:session:token:)` lets the tests run the whole model without Keychain or network (`ReviewDeskModelTests`). `start()` skips the Keychain when `XCTestConfigurationFilePath` is set, so tests never open a dialog. A 401 sets `tokenRejected` and sends the app back to `.setup` (see `AppPhase.afterFailure`). `connect(token:)` validates a new token with `GET /user` before saving it, so a rejected token never overwrites the stored one.
- **Background refresh**: `AutoRefresh` decides when it is due (interval, rate limits, rejected token); the model checks it every 30 s and `refreshInBackgroundIfDue` loads without `isLoading`, so nothing is blocked. It keeps the filters and Mergeadas, applies the result in one step and, if it fails, only sets `backgroundError` (a 401 does not send the app to `.setup`). A manual `refresh()` cancels it and waits for it to end before starting. `ScrollAnchor` keeps the first visible row in place, because `List` preserves pixels and not content; `backgroundWillChange` tells it to look just before the change.
- **Menu bar and notices**: `MenuBarView` holds the `MenuBarExtra` icon (candidate count) and menu; `MainWindow.show()` brings back the window even if it is minimized or closed. `ReviewNews` decides what is news after a background refresh (pure logic, `ReviewNewsTests`): each item once, nothing that a manual load already showed, and it waits while mergeability or the CI cannot be read. The model only calls `notify`, which the app connects to `Notifier` (`UNUserNotificationCenter`, no entitlement needed); tests never touch it. Notices are off by default.
- **`KeychainTokenStore`**: a generic-password item (service `com.reviewdesk.github-token`). The token must never be logged or displayed.
- **JSON decoding** uses `.convertFromSnakeCase`, so acronyms in property names must be spelled as GitHub's key converts them: `htmlUrl`, not `htmlURL`. A mismatch fails the whole load with "The data couldn't be read because it is missing."
- **`GitHubClient.load`**: it loads the **open** PRs with one read-only GraphQL query per page of `pullRequestsPageSize` (10) PRs (`openPullRequestsQuery`), and each page is shown as soon as it arrives (`onPage`); a page that gets a 502 or 504 is retried with 5 PRs (`GraphQLPageSize`, also used by Mergeadas). It asks for the next page only while a page comes back full (`GraphQLConnection.nextCursor`); a shorter or empty page ends the load: details, labels, review requests, reviews, issue comments, review threads with `isResolved`, and the head commit's `statusCheckRollup` (commit statuses **and** check runs). `GraphQLPullRequest` converts each node to the REST-shaped `PullRequest`, `GitHubReview` and `GitHubComment`: `mergeStateStatus` is lowercased to match REST's `mergeable_state` (`CONFLICTING` → `dirty`), and bot logins get the `[bot]` suffix REST uses. GraphQL decoding uses camelCase keys (no snake-case conversion). A PR whose reviews, comments or threads did not fit the page (`hasCompleteActivity`) is completed by REST (`loadActivity`). Partial GraphQL errors leave the CI unconfirmed with a `ciError`, except those about review requests. Team names need an organization permission: if GitHub rejects the query for them, it is repeated without `combinedSlug`. My teams (`GET /user/teams`) are read once per load and only if some PR requests a team. Whatever cannot be read shows as unconfirmed (`hasUnconfirmedTeamRequest`) and never fails the load. A missing repository is re-checked with `GET /repos/<owner>/<repo>` so the error keeps REST's 404 headers. Findings (thread summaries) are computed for the PRs that go in Comentadas and for my own open PRs (`PullRequestItem.needsFindings`). All per-PR review logic is computed in `PullRequestItem.open` into flags: `hasCurrentHeadReviewByMe`, `changesRequestedOnCurrentHead`, `hasFixesAfterReview`, `hasCommitsSinceMyReview` («Te toca», `isMyTurn`) and the others. These flags compare each review's `commitId` with the current head SHA.
- REST requests use `.reloadRevalidatingCacheData`: `URLSession` sends `If-None-Match` by itself, and without that policy it would reuse answers for the 60 s GitHub allows.
- **Mergeadas** is loaded lazily and separately (`GitHubClient.mergedPullRequests`, `MergedSearch`): nothing is requested until its tab is opened, then 10 merged PRs per batch as the last row of `ApprovedList` appears. `MergedScopeBar` picks the base branch (`ReviewDeskModel.mergedBase`, default `MergedSearch.defaultBaseBranch` = `develop`; options are only `develop` and `release/*` (`MergedSearch.isOfferedBranch`), taken from `GET /repos/<owner>/<repo>/branches` (fetched once per repo, ignored on failure) and the `baseRefName` of the known PRs) and the author (`mergedAuthor`: `MergedAuthor.currentUser` by default, `.all` or a login); changing either calls `resetMerged()` and the list reloads. Both go in the search text, not in the client-side filter (the filter bar hides its author menu there). Each batch runs the read-only GraphQL `search` (`mergedPullRequestsQuery`, `first: MergedSearch.pageSize`) with `is:merged base:<branch> [author:<login>] sort:updated-desc`, paginated by an `updated:<` cursor in the search text (`MergedSearch.Progress`), not by GraphQL cursors. Each result brings its reviews, comments and threads through the same `Activity` fragment as the open PRs, plus `mergedAt` and `mergedBy` (shown in the «Merge» column, together with my approval); `PullRequestItem.merged` keeps every result, and `myApprovalStatus` tells whether I approved it. Rows are dated by `mergedAt` (`PullRequestItem.date`). Results that did not fit the page are completed by REST (`restActivity`). The fragment asks for no CI, size or mergeability, so merged rows have none; a `MERGED` state becomes REST's `closed`. This relies on a merge bumping the PR's `updated_at`: a merge newer than the cursor cannot be hiding in an unsearched page, so only those are shown (`Progress.visible`). `refresh()` resets the list without reloading it. `mergedGeneration` discards a load that finishes after a reset. Searches count against the GraphQL rate limit (points), and GitHub may also apply secondary limits to searches.
- **`PullRequestItem`**: holds the pure filtering and ranking logic, which is what the tests mainly cover:
  - `exclusion(draftFilter:)` gives the single reason why a PR is not in Para revisar (`CandidateExclusion`). `isCandidate` is just «no exclusion», and `CandidateFilter.hiddenSummary` counts them for the filter bar. It excludes: drafts, `mergeableState == "dirty"`, failed or errored CI, my own PRs, `ReviewRules.ignoredAuthors` (default dependabot and renovate), PRs I already reviewed on the current head, `CHANGES_REQUESTED` on the current head, PRs I approved in the last 30 days (`approvalDate`, computed in `load`), and blocking labels or titles (`isBlocked`, from `ReviewRules`). Each item carries its `rules`; `applyRules()` re-applies edited rules without reloading.
  - `recommendationScore` ranks the «Recomendadas» order of Para revisar (ties: oldest first). In the date orders it only breaks ties.
  - `mergeBlockers` lists what keeps one of my PRs from being «Lista para mergear» (`isReadyToMerge` when empty). Only `mergeableState == "clean"` and a green CI count as fine.
  - `reason` builds the explanation line shown in the UI.
  - Missing signals (CI, mergeability) must show as "sin confirmar" (unconfirmed). They must never count as passing, and they must not exclude the PR.
- **`GitHubError` / `GitHubErrorDetails`**: they map HTTP responses to messages. Rate limits are detected **only** from GitHub's headers (also for GraphQL errors, in `fromGraphQL`), and SSO is mentioned only when the `X-GitHub-SSO` header is present. `repositoryNotFound` lists the likely scopes without claiming the cause. `GitHubErrorTests` covers this behavior.

## Constraints

- Keep the app read-only: REST calls must be `GET`, and GraphQL is allowed only for queries, never mutations.
- The only entitlement is `com.apple.security.network.client`. Builds are signed ad hoc, so every rebuild makes macOS ask again for Keychain access. Distributing the app requires Developer ID signing and notarization.

## Workflow

- After finishing each feature or fix, make a small commit for it without waiting to be asked: one feature per commit, message in Spanish, only after the tests pass. Stage only the changes that belong to that feature and leave any other uncommitted work untouched.
