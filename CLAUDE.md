# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Review Desk: a native macOS (14+) SwiftUI app that lists a GitHub repo's pull requests in four sections: **Comentadas** (PRs I've commented on), **Mis PR** (my own open PRs, which appear in no other open section), **Para revisar** (review candidates) and **Aprobadas** (PRs I approved, loaded month by month). It only reads from GitHub: `GET` requests to the REST API and read-only GraphQL queries (a GraphQL query is sent as a `POST`). Opening a PR is handed off to the default browser. The UI text, code comments and README are in Spanish; keep new user-facing strings in Spanish.

No package manager and no third-party dependencies, only AppKit, SwiftUI and Security. It is a local git repository with no remote.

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

All app code is in one file, `ReviewDesk/ReviewDeskApp.swift`. The tests use `@testable import ReviewDesk` and run hosted inside the app (`TEST_HOST`). They cover the pure logic only (`CandidateFilterTests`, `GitHubErrorTests`, `ApprovalSearchTests`, which also holds `ConfigurationTests`); nothing exercises JSON decoding of real GitHub responses.

- **Views**: `ReviewDeskApp` → `RootView` switches on `AppPhase` (`starting`/`setup`/`loading`/`ready`). `ReviewDeskView` shows the sections, which come from `ReviewSection`. Settings live in `UserDefaults` under the keys in `SettingsKey`: API base URL (default `https://api.github.com`; GitHub Enterprise Server uses `https://<host>/api/v3`), owner and repo (no defaults: never hardcode a real organization or repo), and the `ReviewRules` lists. `ConnectionSettings.load()` validates them (https only) and its `key` identifies what is loaded. `GitHubAPI` builds every URL; absolute pagination links are accepted only on the API host, so the token never goes elsewhere.
- **`ReviewDeskModel`** (`@MainActor` ObservableObject): it owns the phase, the loaded items, progress and errors. It reads the token from the Keychain **once per run** and caches it, because ad hoc–signed builds trigger a Keychain prompt each time. `start()` skips the Keychain when `XCTestConfigurationFilePath` is set, so tests never open a dialog. A 401 sets `tokenRejected` and sends the app back to `.setup` (see `AppPhase.afterFailure`). `connect(token:)` validates a new token with `GET /user` before saving it, so a rejected token never overwrites the stored one.
- **`KeychainTokenStore`**: a generic-password item (service `com.reviewdesk.github-token`). The token must never be logged or displayed.
- **JSON decoding** uses `.convertFromSnakeCase`, so acronyms in property names must be spelled as GitHub's key converts them: `htmlUrl`, not `htmlURL`. A mismatch fails the whole load with "The data couldn't be read because it is missing."
- **`GitHubClient.load`**: for each **open** PR it fetches the full PR, its reviews, its issue comments, its inline comments and the combined commit status for the head SHA. It works through the PRs one at a time and reports progress. It only reads commit statuses, never check runs, so CI can be incomplete. A status fetch error becomes `ciError` ("unconfirmed") unless it is a rate limit or a 401, which are rethrown. All per-PR review logic is computed here into `PullRequestItem` flags: `hasCurrentHeadReviewByMe`, `changesRequestedOnCurrentHead`, `hasFixesAfterReview` and the others. These flags compare each review's `commitId` with the current head SHA.
- **Aprobadas** is loaded separately, month by month (`GitHubClient.approvals`, `ApprovalSearch`). It uses `GET /search/issues` with `reviewed-by:<login>` and an `updated:` window per month, then fetches the reviews of each result to find my latest `APPROVED` date. Search results are issue-shaped (`SearchIssue`), so approved rows have no CI, size or mergeability data. This relies on a review bumping the PR's `updated_at`: a PR approved in month M is always found in the window of M or a later month, so loading windows from the current month backwards makes each month complete. `refresh()` reloads only the current month and resets older ones. `ApprovedList` loads the previous month when its last row appears (`.task(id: approvalsLoadedSince)`; `approvalsLoadedSince` is the cursor), and stops when no older reviewed PRs exist. Approvals older than the cursor may already be stored but stay hidden until their month is loaded. `approvalsGeneration` discards a month load that finishes after a reset. The search API has its own, lower rate limit (about 30 requests per minute).
- **`PullRequestItem`**: holds the pure filtering and ranking logic, which is what the tests mainly cover:
  - `isCandidate` excludes: drafts, `mergeableState == "dirty"`, failed or errored CI, my own PRs, `ReviewRules.ignoredAuthors` (default dependabot and renovate), PRs I already reviewed on the current head, `CHANGES_REQUESTED` on the current head, PRs I approved in the last 30 days (`approvalDate`, computed in `load`), and blocking labels or titles (`isBlocked`, from `ReviewRules`). Each item carries its `rules`; `applyRules()` re-applies edited rules without reloading.
  - `recommendationScore` breaks ties, after sorting by oldest first.
  - `reason` builds the explanation line shown in the UI.
  - Missing signals (CI, mergeability) must show as "sin confirmar" (unconfirmed). They must never count as passing, and they must not exclude the PR.
- **`GitHubError` / `GitHubErrorDetails`**: they map HTTP responses to messages. Rate limits are detected **only** from GitHub's headers, and SSO is mentioned only when the `X-GitHub-SSO` header is present. `repositoryNotFound` lists the likely scopes without claiming the cause. `GitHubErrorTests` covers this behavior.

## Constraints

- Keep the app read-only: REST calls must be `GET`, and GraphQL is allowed only for queries, never mutations.
- The only entitlement is `com.apple.security.network.client`. Builds are signed ad hoc, so every rebuild makes macOS ask again for Keychain access. Distributing the app requires Developer ID signing and notarization.

## Workflow

- After finishing each feature or fix, make a small commit for it without waiting to be asked: one feature per commit, message in Spanish, only after the tests pass. Stage only the changes that belong to that feature and leave any other uncommitted work untouched.
