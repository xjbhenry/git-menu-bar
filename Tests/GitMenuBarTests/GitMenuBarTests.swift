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

    @Test func testDefaultRangeIsThreeMonths() {
        #expect(TimeRange.fallback == .threeMonths)
        #expect(TimeRange.fallback.rawValue == 90)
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
