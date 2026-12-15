import Foundation
import Testing
@testable import GitMenuBar

private let utc = TimeZone(identifier: "UTC")!

private func date(_ iso: String) -> Date {
    ISO8601DateFormatter().date(from: iso)!
}

private func makePR(
    _ id: String,
    draft: Bool = false,
    decision: String? = nil,
    updated: String = "2026-12-10T00:00:00Z",
    merged: String? = nil
) -> PullRequest {
    PullRequest(
        id: id, host: "github.com", number: 1, title: id,
        url: URL(string: "https://github.com/o/r/pull/1")!, repo: "o/r", author: "someone",
        avatarURL: nil, additions: 1, deletions: 1, isDraft: draft,
        reviewDecision: decision, checkState: nil,
        updatedAt: date(updated), mergedAt: merged.map(date)
    )
}

struct AccountTests {
    @Test func testNormalizeHostStripsSchemePathAndCase() {
        #expect(Account.normalizeHost("github.com") == "github.com")
        #expect(Account.normalizeHost("  HTTPS://GitHub.Acme.com/ ") == "github.acme.com")
        #expect(Account.normalizeHost("https://github.acme.com/api/v3") == "github.acme.com")
        #expect(Account.normalizeHost("http://ghe.local:8443/foo") == "ghe.local:8443")
    }

    @Test func testNormalizeHostMapsDotComAliases() {
        #expect(Account.normalizeHost("api.github.com") == "github.com")
        #expect(Account.normalizeHost("https://www.github.com") == "github.com")
    }

    @Test func testGraphQLEndpointDiffersBetweenDotComAndEnterprise() {
        #expect(Account(host: "github.com").graphQLURL?.absoluteString == "https://api.github.com/graphql")
        #expect(Account(host: "github.acme.com").graphQLURL?.absoluteString == "https://github.acme.com/api/graphql")
    }
}

struct SearchQueryTests {
    private let now = date("2026-12-15T12:00:00Z")

    @Test func testOpenWorkLooksBackAMonthAndHistoryAWeekByDefault() {
        let defaults = Lookback()
        #expect(defaults[.review] == .month)
        #expect(defaults[.created] == .month)
        #expect(defaults[.landed] == .week)
        #expect(defaults[.actions] == .week)
    }

    @Test func testLookbackIsSavedPerTabAndUnsetTabsKeepTheirDefault() throws {
        let suite = "GitMenuBarTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(Lookback.load(from: defaults) == Lookback(), "nothing saved yet")

        var changed = Lookback()
        changed[.landed] = .year
        changed[.review] = .unlimited
        changed.save(to: defaults)
        let loaded = Lookback.load(from: defaults)
        #expect(loaded == changed)
        #expect(loaded[.created] == .month)

        defaults.set(12345, forKey: "lookbackDays.actions")
        #expect(Lookback.load(from: defaults)[.actions] == .week, "an unknown value falls back to the default")
    }

    @Test func testAllRangesAreOffered() {
        #expect(TimeRange.allCases == [.week, .month, .threeMonths, .sixMonths, .year, .unlimited])
    }

    @Test func testCutoffIsThatManyDaysBack() {
        #expect(TimeRange.week.cutoff(now: now) == "2026-12-08")
        #expect(TimeRange.month.cutoff(now: now) == "2026-11-15")
        #expect(TimeRange.threeMonths.cutoff(now: now) == "2026-09-16")
        #expect(TimeRange.year.cutoff(now: now) == "2025-12-15")
        #expect(TimeRange.unlimited.cutoff(now: now) == nil)
    }

    @Test func testOpenPRsFilterByActivityAndLandedByMergeDate() {
        #expect(PRSection.review.searchQuery(range: .week, now: now) == "is:pr is:open archived:false review-requested:@me updated:>=2026-12-08 sort:updated-desc")
        #expect(PRSection.created.searchQuery(range: .week, now: now) == "is:pr is:open archived:false author:@me updated:>=2026-12-08 sort:updated-desc")
        #expect(PRSection.landed.searchQuery(range: .week, now: now) == "is:pr is:merged author:@me merged:>=2026-12-08 sort:updated-desc")
    }

    @Test func testUnlimitedAddsNoDateFilter() {
        for section in PRSection.allCases {
            let query = section.searchQuery(range: .unlimited, now: now)
            #expect(!query.contains(">="))
        }
    }
}

struct GroupingTests {
    @Test func testReviewIsOneUntitledGroup() {
        let groups = PRSection.review.groups(of: [makePR("a"), makePR("b")])
        #expect(groups.map(\.title) == [""])
        #expect(groups.first?.items.count == 2)
        #expect(PRSection.review.groups(of: []).isEmpty)
    }

    @Test func testMyPRsAreBucketedByStateInPriorityOrder() {
        let groups = PRSection.created.groups(of: [
            makePR("waiting", decision: "REVIEW_REQUIRED"),
            makePR("draft", draft: true, decision: "REVIEW_REQUIRED"),
            makePR("approved", decision: "APPROVED"),
            makePR("returned", decision: "CHANGES_REQUESTED"),
            makePR("no-rules"),
        ])
        #expect(groups.map(\.title) == ["Changes requested", "Approved", "Waiting for review", "Drafts"])
        #expect(groups.map { $0.items.map(\.id) } == [["returned"], ["approved"], ["waiting", "no-rules"], ["draft"]])
    }

    @Test func testApprovedDraftStaysADraft() {
        let groups = PRSection.created.groups(of: [makePR("d", draft: true, decision: "APPROVED")])
        #expect(groups.map(\.title) == ["Drafts"])
    }

    @Test func testLandedIsBucketedByMergeDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let now = date("2026-12-15T12:00:00Z")
        let groups = PRSection.landed.groups(of: [
            makePR("today", merged: "2026-12-15T01:00:00Z"),
            makePR("this-week", merged: "2026-12-10T12:00:00Z"),
            makePR("old", merged: "2026-10-01T12:00:00Z"),
        ], now: now, calendar: calendar)
        #expect(groups.map(\.title) == ["Today", "This week", "Earlier"])
        #expect(groups.map { $0.items.map(\.id) } == [["today"], ["this-week"], ["old"]])
    }

    @Test func testEmptyGroupsAreDropped() {
        let groups = PRSection.created.groups(of: [makePR("only", decision: "APPROVED")])
        #expect(groups.map(\.title) == ["Approved"])
    }
}

struct ResponseParsingTests {
    private func node(_ id: String, number: Int, merged: String? = nil, rollup: String? = "SUCCESS") -> String {
        let mergedJSON = merged.map { "\"\($0)\"" } ?? "null"
        let rollupJSON = rollup.map { "{\"state\": \"\($0)\"}" } ?? "null"
        return """
        {"id": "\(id)", "number": \(number), "title": "Title \(id)",
         "url": "https://github.acme.com/o/r/pull/\(number)", "isDraft": false,
         "updatedAt": "2026-12-10T08:00:00Z", "mergedAt": \(mergedJSON),
         "reviewDecision": "APPROVED", "additions": 12, "deletions": 3,
         "author": {"login": "octocat", "avatarUrl": "https://avatars.acme.com/u/1"},
         "repository": {"nameWithOwner": "o/r"},
         "commits": {"nodes": [{"commit": {"statusCheckRollup": \(rollupJSON)}}]}}
        """
    }

    private func body(review: [String] = [], created: [String] = [], landed: [String] = [], extra: String = "") -> Data {
        func search(_ nodes: [String], total: Int? = nil) -> String {
            "{\"issueCount\": \(total ?? nodes.count), \"nodes\": [\(nodes.joined(separator: ","))]}"
        }
        return Data("""
        {"data": {"viewer": {"login": "me"},
                  "review": \(search(review, total: 40)),
                  "created": \(search(created)),
                  "landed": \(search(landed))}\(extra)}
        """.utf8)
    }

    @Test func testParsesFieldsAndTotals() throws {
        let result = try GitHubClient.parse(body(review: [node("A", number: 7)]), host: "github.acme.com")
        #expect(result.login == "me")

        let review = try #require(result.sections[.review])
        #expect(review.total == 40, "total comes from issueCount, not the page size")
        let pr = try #require(review.items.first)
        #expect(pr.id == "github.acme.com/A", "ids are namespaced by host so two hosts cannot collide")
        #expect(pr.number == 7)
        #expect(pr.repo == "o/r")
        #expect(pr.author == "octocat")
        #expect(pr.reviewDecision == "APPROVED")
        #expect(pr.checkState == "SUCCESS")
        #expect(pr.additions == 12)
        #expect(pr.deletions == 3)
        #expect(pr.url.absoluteString == "https://github.acme.com/o/r/pull/7")
        #expect(pr.avatarURL?.host == "avatars.acme.com")
        #expect(pr.mergedAt == nil)
    }

    @Test func testLandedIsSortedNewestMergeFirst() throws {
        let result = try GitHubClient.parse(body(landed: [
            node("old", number: 1, merged: "2026-11-01T00:00:00Z"),
            node("new", number: 2, merged: "2026-12-14T00:00:00Z"),
            node("mid", number: 3, merged: "2026-12-01T00:00:00Z"),
        ]), host: "github.com")
        #expect(result.sections[.landed]?.items.map(\.number) == [2, 3, 1])
    }

    @Test func testSkipsNullAndIncompleteNodesAndMissingChecks() throws {
        let result = try GitHubClient.parse(
            body(created: ["null", "{}", node("ok", number: 9, rollup: nil)]), host: "github.com")
        let items = try #require(result.sections[.created]?.items)
        #expect(items.map(\.number) == [9])
        #expect(items.first?.checkState == nil)
    }

    @Test func testPartialDataWithErrorsIsStillUsed() throws {
        let data = body(created: [node("ok", number: 1)], extra: ", \"errors\": [{\"message\": \"SSO required for org X\"}]")
        let result = try GitHubClient.parse(data, host: "github.com")
        #expect(result.sections[.created]?.items.count == 1)
    }

    @Test func testErrorsWithoutDataThrowTheServerMessage() {
        let data = Data("{\"errors\": [{\"message\": \"Bad query\"}]}".utf8)
        do {
            _ = try GitHubClient.parse(data, host: "github.com")
            Issue.record("expected parse to throw")
        } catch {
            #expect(error.localizedDescription == "Bad query")
        }
    }
}

struct AgeTests {
    @Test func testAgeUsesTheLargestSensibleUnit() {
        let now = date("2026-12-15T12:00:00Z")
        func age(_ seconds: TimeInterval) -> String { PRRow.age(now.addingTimeInterval(-seconds), now: now) }
        #expect(age(10) == "now")
        #expect(age(5 * 60) == "5m ago")
        #expect(age(3 * 3_600) == "3h ago")
        #expect(age(2 * 86_400) == "2d ago")
        #expect(age(65 * 86_400) == "2mo ago")
        #expect(age(800 * 86_400) == "2y ago")
        #expect(age(-30) == "now", "clock skew must not produce negative ages")
    }
}

private func makeRun(_ id: String, status: String = "completed", conclusion: String? = "success",
                     created: String = "2026-12-15T10:00:00Z") -> WorkflowRun {
    WorkflowRun(id: id, host: "github.com", repo: "o/r", workflow: "CI", title: id, branch: "main",
                number: 1, status: status, conclusion: conclusion,
                url: URL(string: "https://github.com/o/r/actions/runs/1")!, createdAt: date(created))
}

struct WorkflowRunTests {
    @Test func testRestEndpointDiffersBetweenDotComAndEnterprise() {
        let query = [URLQueryItem(name: "actor", value: "me"), URLQueryItem(name: "created", value: ">=2026-12-08")]
        #expect(Account(host: "github.com").restURL(path: "/repos/o/r/actions/runs", query: query)?.absoluteString
            == "https://api.github.com/repos/o/r/actions/runs?actor=me&created=%3E%3D2026-12-08")
        #expect(Account(host: "github.acme.com").restURL(path: "/repos/o/r/actions/runs")?.absoluteString
            == "https://github.acme.com/api/v3/repos/o/r/actions/runs")
    }

    @Test func testStateMapsStatusAndConclusion() {
        #expect(makeRun("a", status: "in_progress", conclusion: nil).state == .running)
        #expect(makeRun("a", status: "queued", conclusion: nil).state == .queued)
        #expect(makeRun("a", status: "waiting", conclusion: nil).state == .queued)
        #expect(makeRun("a", conclusion: "success").state == .success)
        #expect(makeRun("a", conclusion: "failure").state == .failure)
        #expect(makeRun("a", conclusion: "timed_out").state == .failure)
        #expect(makeRun("a", conclusion: "cancelled").state == .cancelled)
        #expect(makeRun("a", conclusion: "skipped").state == .neutral)
        #expect(makeRun("a", status: "queued", conclusion: nil).isActive)
        #expect(!makeRun("a").isActive)
    }

    @Test func testUnfinishedRunsAreGroupedFirstAndEachGroupIsNewestFirst() {
        let groups = WorkflowRun.groups(of: [
            makeRun("done-old", created: "2026-12-14T10:00:00Z"),
            makeRun("queued", status: "queued", conclusion: nil, created: "2026-12-15T09:00:00Z"),
            makeRun("done-new", conclusion: "failure", created: "2026-12-15T11:00:00Z"),
            makeRun("running", status: "in_progress", conclusion: nil, created: "2026-12-15T09:30:00Z"),
        ])
        #expect(groups.map(\.title) == ["In progress", "Finished"])
        #expect(groups.map { $0.items.map(\.id) } == [["running", "queued"], ["done-new", "done-old"]])
        #expect(WorkflowRun.groups(of: []).isEmpty)
        #expect(WorkflowRun.groups(of: [makeRun("only")]).map(\.title) == ["Finished"])
    }

    @Test func testParsesRunsAndSkipsIncompleteOnes() {
        let data = Data("""
        {"total_count": 3, "workflow_runs": [
          {"id": 42, "name": "CI", "display_title": "Fix the thing", "head_branch": "fix", "run_number": 7,
           "status": "completed", "conclusion": "failure", "html_url": "https://github.acme.com/o/r/actions/runs/42",
           "created_at": "2026-12-15T10:00:00Z", "repository": {"full_name": "o/r"}},
          {"id": 43, "name": "Release", "status": "queued", "conclusion": null,
           "html_url": "https://github.acme.com/o/r/actions/runs/43", "created_at": "2026-12-15T11:00:00Z",
           "repository": {"full_name": "o/r"}},
          {"id": 44, "name": "No URL"}
        ]}
        """.utf8)
        let runs = GitHubClient.parseRuns(data, host: "github.acme.com")
        #expect(runs.count == 2)
        #expect(runs[0].id == "github.acme.com/run/42")
        #expect(runs[0].title == "Fix the thing")
        #expect(runs[0].workflow == "CI")
        #expect(runs[0].repo == "o/r")
        #expect(runs[0].branch == "fix")
        #expect(runs[0].number == 7)
        #expect(runs[0].state == .failure)
        #expect(runs[1].title == "Release", "falls back to the workflow name when there is no display title")
        #expect(runs[1].state == .queued)
    }

    @Test func testUnparseableRunsResponseYieldsNothing() {
        #expect(GitHubClient.parseRuns(Data("{\"message\": \"Not Found\"}".utf8), host: "github.com").isEmpty)
        #expect(GitHubClient.parseRuns(Data("not json".utf8), host: "github.com").isEmpty)
    }

    @Test func testActionReposComeFromOwnPRsThenOwnedReposWithoutDuplicates() {
        func pr(_ repo: String) -> PullRequest {
            PullRequest(id: repo, host: "github.com", number: 1, title: repo,
                        url: URL(string: "https://github.com/o/r/pull/1")!, repo: repo, author: "me",
                        avatarURL: nil, additions: nil, deletions: nil, isDraft: false,
                        reviewDecision: nil, checkState: nil, updatedAt: Date(), mergedAt: nil)
        }
        var result = AccountResult(login: "me")
        result.sections[.review] = SectionResult(total: 1, items: [pr("other/reviewed")])
        result.sections[.created] = SectionResult(total: 2, items: [pr("acme/a"), pr("acme/b")])
        result.sections[.landed] = SectionResult(total: 2, items: [pr("acme/b"), pr("acme/c")])
        result.ownedRepos = ["me/tool", "acme/a"]
        #expect(result.actionRepos() == ["acme/a", "acme/b", "acme/c", "me/tool"],
                "repositories I only review in are not places I trigger runs")
        #expect(result.actionRepos(limit: 2) == ["acme/a", "acme/b"])
    }

    @Test func testOwnedReposAreParsedFromTheViewer() throws {
        let data = Data("""
        {"data": {"viewer": {"login": "me", "repositories": {"nodes": [{"nameWithOwner": "me/tool"}, null]}},
                  "review": {"issueCount": 0, "nodes": []}, "created": {"issueCount": 0, "nodes": []},
                  "landed": {"issueCount": 0, "nodes": []}}}
        """.utf8)
        #expect(try GitHubClient.parse(data, host: "github.com").ownedRepos == ["me/tool"])
    }
}
