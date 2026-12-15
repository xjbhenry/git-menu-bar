import Foundation

/// Made-up pull requests for screenshots and for trying the UI without signing in.
///
///   GITMENUBAR_DEMO=1 build/GitMenuBar.app/Contents/MacOS/GitMenuBar
///
/// Add GITMENUBAR_SCREENSHOTS=<folder> to render every tab to a PNG there and exit.
/// Demo mode never talks to the network and never touches saved accounts or tokens.
enum Demo {
    static let host = "github.com"
    static let login = "octocat"

    static func result(now: Date = Date()) -> AccountResult {
        var number = 0
        func pr(_ title: String, _ repo: String, _ prNumber: Int, by author: String = login,
                hoursAgo: Double, draft: Bool = false, decision: String? = "REVIEW_REQUIRED",
                checks: String? = "SUCCESS", plus: Int, minus: Int, merged: Bool = false) -> PullRequest {
            number += 1
            let when = now.addingTimeInterval(-hoursAgo * 3_600)
            return PullRequest(
                id: "demo-\(number)", host: host, number: prNumber, title: title,
                url: URL(string: "https://github.com/\(repo)/pull/\(prNumber)")!, repo: repo,
                author: author, avatarURL: nil, additions: plus, deletions: minus, isDraft: draft,
                reviewDecision: decision, checkState: checks, updatedAt: when, mergedAt: merged ? when : nil)
        }

        let review = [
            pr("Add rate limiting to the public API gateway", "acme/gateway", 1482, by: "priya-n",
               hoursAgo: 0.4, plus: 214, minus: 38),
            pr("Fix flaky checkout integration test", "acme/storefront", 977, by: "marcus-lee",
               hoursAgo: 2, checks: "PENDING", plus: 18, minus: 6),
            pr("Migrate image uploads to presigned URLs", "acme/media-service", 312, by: "sofia-r",
               hoursAgo: 5, plus: 402, minus: 157),
            pr("Bump Postgres driver to 5.2", "acme/platform", 2064, by: "tomasz-k",
               hoursAgo: 26, checks: "FAILURE", plus: 9, minus: 9),
        ]
        let created = [
            pr("Cache search results per tenant", "acme/search", 641,
               hoursAgo: 1, decision: "CHANGES_REQUESTED", checks: "FAILURE", plus: 163, minus: 41),
            pr("Dark mode for the settings page", "acme/web-app", 2291,
               hoursAgo: 3, decision: "APPROVED", plus: 287, minus: 94),
            pr("Add retry with backoff to webhook sender", "acme/notifications", 188,
               hoursAgo: 6, plus: 76, minus: 12),
            pr("Document the on-call handoff checklist", "acme/handbook", 73,
               hoursAgo: 30, checks: nil, plus: 48, minus: 2),
            pr("Prototype: streaming CSV export", "acme/reports", 410,
               hoursAgo: 50, draft: true, checks: "PENDING", plus: 531, minus: 20),
        ]
        let landed = [
            pr("Fix timezone bug in weekly digest", "acme/notifications", 185,
               hoursAgo: 0.1, plus: 24, minus: 9, merged: true),
            pr("Speed up cold start by lazy-loading plugins", "acme/web-app", 2279,
               hoursAgo: 49, plus: 132, minus: 208, merged: true),
            pr("Add audit log for role changes", "acme/platform", 2051,
               hoursAgo: 96, plus: 340, minus: 27, merged: true),
            pr("Remove the legacy v1 search endpoint", "acme/search", 633,
               hoursAgo: 24 * 12, plus: 6, minus: 912, merged: true),
            pr("Upgrade CI runners to the new image", "acme/infra", 904,
               hoursAgo: 24 * 20, plus: 37, minus: 35, merged: true),
        ]

        func run(_ title: String, _ repo: String, _ workflow: String, _ runNumber: Int, branch: String,
                 minutesAgo: Double, status: String = "completed", conclusion: String? = "success") -> WorkflowRun {
            number += 1
            return WorkflowRun(
                id: "demo-run-\(number)", host: host, repo: repo, workflow: workflow, title: title,
                branch: branch, number: runNumber, status: status, conclusion: conclusion,
                url: URL(string: "https://github.com/\(repo)/actions/runs/\(number)")!,
                createdAt: now.addingTimeInterval(-minutesAgo * 60))
        }
        let runs = [
            run("Cache search results per tenant", "acme/search", "CI", 1893, branch: "tenant-cache",
                minutesAgo: 2, status: "in_progress", conclusion: nil),
            run("Release v2.4.0", "acme/web-app", "Release", 57, branch: "v2.4.0",
                minutesAgo: 4, status: "queued", conclusion: nil),
            run("Dark mode for the settings page", "acme/web-app", "CI", 4410, branch: "dark-settings",
                minutesAgo: 35),
            run("Add retry with backoff to webhook sender", "acme/notifications", "Integration tests", 612,
                branch: "webhook-retry", minutesAgo: 90, conclusion: "failure"),
            run("Fix timezone bug in weekly digest", "acme/notifications", "Deploy to staging", 208,
                branch: "main", minutesAgo: 150),
            run("Prototype: streaming CSV export", "acme/reports", "CI", 977, branch: "csv-stream",
                minutesAgo: 60 * 26, conclusion: "cancelled"),
        ]

        var result = AccountResult(login: login)
        result.runs = runs
        result.sections[.review] = SectionResult(total: review.count, items: review)
        result.sections[.created] = SectionResult(total: created.count, items: created)
        result.sections[.landed] = SectionResult(total: landed.count, items: landed)
        return result
    }
}
