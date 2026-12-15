import Foundation
import SwiftUI

/// One GitHub instance: github.com or a GitHub Enterprise Server host.
struct Account: Codable, Identifiable, Hashable {
    var host: String
    var id: String { host }

    var isDotCom: Bool { host == "github.com" }

    var graphQLURL: URL? {
        URL(string: isDotCom ? "https://api.github.com/graphql" : "https://\(host)/api/graphql")
    }

    /// REST API root: api.github.com for github.com, /api/v3 on GitHub Enterprise Server.
    func restURL(path: String, query: [URLQueryItem] = []) -> URL? {
        var components = URLComponents(string: isDotCom ? "https://api.github.com" : "https://\(host)/api/v3")
        components?.path += path
        if !query.isEmpty { components?.queryItems = query }
        return components?.url
    }

    var newTokenURL: URL? {
        URL(string: "https://\(host)/settings/tokens/new?scopes=repo,read:org&description=GitMenuBar")
    }

    /// Accepts "github.acme.com", "https://github.acme.com/", "https://github.acme.com/api/v3" etc.
    static func normalizeHost(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let range = value.range(of: "://") { value = String(value[range.upperBound...]) }
        if let slash = value.firstIndex(of: "/") { value = String(value[..<slash]) }
        if value == "api.github.com" || value == "www.github.com" { value = "github.com" }
        return value
    }
}

enum PRSection: String, CaseIterable, Identifiable {
    case review, created, landed
    var id: String { rawValue }

    var title: String {
        switch self {
        case .review: return "Needs review"
        case .created: return "My PRs"
        case .landed: return "Landed"
        }
    }

    var emptyMessage: String {
        switch self {
        case .review: return "No reviews waiting on you"
        case .created: return "You have no open pull requests"
        case .landed: return "No merged pull requests yet"
        }
    }

    /// Open PRs are filtered by last activity, landed ones by when they merged.
    func searchQuery(range: TimeRange, now: Date = Date()) -> String {
        let base: String
        switch self {
        case .review: base = "is:pr is:open archived:false review-requested:@me"
        case .created: base = "is:pr is:open archived:false author:@me"
        case .landed: base = "is:pr is:merged author:@me"
        }
        let window = range.cutoff(now: now).map { " \(self == .landed ? "merged" : "updated"):>=\($0)" } ?? ""
        return base + window + " sort:updated-desc"
    }
}

extension PRSection {
    /// Splits one tab's PRs into titled groups. Each PR lands in the first group it matches;
    /// empty groups are dropped. "Needs review" is a single untitled group.
    func groups(of all: [PullRequest], now: Date = Date(), calendar: Calendar = .current) -> [PRGroup] {
        let buckets: [(String, (PullRequest) -> Bool)]
        switch self {
        case .review:
            return all.isEmpty ? [] : [PRGroup(title: "", items: all)]
        case .created:
            buckets = [
                ("Changes requested", { !$0.isDraft && $0.reviewDecision == "CHANGES_REQUESTED" }),
                ("Approved", { !$0.isDraft && $0.reviewDecision == "APPROVED" }),
                ("Waiting for review", { !$0.isDraft }),
                ("Drafts", { _ in true }),
            ]
        case .landed:
            let weekAgo = now.addingTimeInterval(-7 * 86_400)
            buckets = [
                ("Today", { calendar.isDate($0.mergedAt ?? $0.updatedAt, inSameDayAs: now) }),
                ("This week", { ($0.mergedAt ?? $0.updatedAt) > weekAgo }),
                ("Earlier", { _ in true }),
            ]
        }
        var remaining = all
        var groups: [PRGroup] = []
        for (title, matches) in buckets {
            let hits = remaining.filter(matches)
            remaining.removeAll(where: matches)
            if !hits.isEmpty { groups.append(PRGroup(title: title, items: hits)) }
        }
        return groups
    }
}

/// How far back each tab looks. Open work defaults to a month; history (landed PRs and
/// finished workflow runs) grows quickly, so it defaults to a week.
struct Lookback: Equatable {
    var review = TimeRange.month
    var created = TimeRange.month
    var landed = TimeRange.week
    var actions = TimeRange.week

    subscript(tab: PanelTab) -> TimeRange {
        get {
            switch tab {
            case .review: return review
            case .created: return created
            case .landed: return landed
            case .actions: return actions
            }
        }
        set {
            switch tab {
            case .review: review = newValue
            case .created: created = newValue
            case .landed: landed = newValue
            case .actions: actions = newValue
            }
        }
    }

    private static func key(_ tab: PanelTab) -> String { "lookbackDays.\(tab.rawValue)" }

    /// Saved values, falling back to the default for any tab that has none (or an unknown one).
    static func load(from defaults: UserDefaults) -> Lookback {
        var lookback = Lookback()
        for tab in PanelTab.allCases {
            if let days = defaults.object(forKey: key(tab)) as? Int, let range = TimeRange(rawValue: days) {
                lookback[tab] = range
            }
        }
        return lookback
    }

    func save(to defaults: UserDefaults) {
        for tab in PanelTab.allCases {
            defaults.set(self[tab].rawValue, forKey: Self.key(tab))
        }
    }
}

/// How far back to look. The raw value is the number of days; 0 means no limit.
enum TimeRange: Int, CaseIterable, Identifiable {
    case week = 7
    case month = 30
    case threeMonths = 90
    case sixMonths = 180
    case year = 365
    case unlimited = 0

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .week: return "Last week"
        case .month: return "Last month"
        case .threeMonths: return "Last 3 months"
        case .sixMonths: return "Last 6 months"
        case .year: return "Last year"
        case .unlimited: return "All time"
        }
    }

    /// Earliest date to include, as GitHub search wants it (YYYY-MM-DD), or nil for no limit.
    func cutoff(now: Date = Date()) -> String? {
        guard self != .unlimited,
              let date = Calendar.current.date(byAdding: .day, value: -rawValue, to: now) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

struct PullRequest: Identifiable, Hashable {
    let id: String
    let host: String
    let number: Int
    let title: String
    let url: URL
    let repo: String
    let author: String
    let avatarURL: URL?
    let additions: Int?
    let deletions: Int?
    let isDraft: Bool
    let reviewDecision: String?   // APPROVED | CHANGES_REQUESTED | REVIEW_REQUIRED
    let checkState: String?       // SUCCESS | FAILURE | ERROR | PENDING | EXPECTED
    let updatedAt: Date
    let mergedAt: Date?
}

struct SectionResult {
    var total = 0
    var items: [PullRequest] = []
}

/// A titled run of rows inside one tab; an empty title means "no header".
struct PRGroup: Identifiable {
    let title: String
    let items: [PullRequest]
    var id: String { title }
}

struct DeviceSignIn: Equatable {
    let host: String
    let userCode: String
    let verificationURL: URL
}

struct AccountResult {
    var login = ""
    var sections: [PRSection: SectionResult] = [:]
    /// The viewer's own most recently pushed repositories.
    var ownedRepos: [String] = []
    var runs: [WorkflowRun] = []

    /// Where to look for workflow runs the viewer triggered. GitHub has no cross-repository
    /// "my runs" query, so this is the set of repositories they have recently worked in:
    /// those of their open and landed PRs first, then their own recently pushed ones.
    func actionRepos(limit: Int = 10) -> [String] {
        let fromPRs = (sections[.created]?.items ?? []) + (sections[.landed]?.items ?? [])
        var seen = Set<String>()
        return (fromPRs.map(\.repo) + ownedRepos)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(limit)
            .map { $0 }
    }
}

/// The tabs across the top of the panel: the three PR lists plus workflow runs.
enum PanelTab: String, CaseIterable, Identifiable {
    case review, created, landed, actions
    var id: String { rawValue }

    var section: PRSection? {
        switch self {
        case .review: return .review
        case .created: return .created
        case .landed: return .landed
        case .actions: return nil
        }
    }

    var title: String {
        switch self {
        case .review: return "Needs review"
        case .created: return "My PRs"
        case .landed: return "Landed"
        case .actions: return "Actions"
        }
    }

    /// Label for this tab's row in Settings.
    var settingsTitle: String {
        switch self {
        case .review: return "Needs review"
        case .created: return "My PRs"
        case .landed: return "Landed"
        case .actions: return "Actions"
        }
    }

    var emptyTitle: String {
        switch self {
        case .review: return "You're all caught up"
        case .actions: return "No workflow runs"
        default: return section?.emptyMessage ?? ""
        }
    }

    var emptyDetail: String? {
        switch self {
        case .review: return PRSection.review.emptyMessage
        case .actions: return "Runs you trigger in repositories you've recently worked in appear here"
        default: return nil
        }
    }
}

/// One GitHub Actions workflow run triggered by the signed-in user.
struct WorkflowRun: Identifiable, Hashable {
    let id: String
    let host: String
    let repo: String
    let workflow: String
    let title: String
    let branch: String
    let number: Int
    let status: String        // queued | in_progress | completed | waiting | requested | pending
    let conclusion: String?   // success | failure | cancelled | skipped | timed_out | ...
    let url: URL
    let createdAt: Date

    enum State: String {
        case running, queued, success, failure, cancelled, neutral

        var label: String {
            switch self {
            case .running: return "Running"
            case .queued: return "Queued"
            case .success: return "Success"
            case .failure: return "Failed"
            case .cancelled: return "Cancelled"
            case .neutral: return "Skipped"
            }
        }
    }

    var state: State {
        guard status == "completed" else {
            return status == "in_progress" ? .running : .queued
        }
        switch conclusion {
        case "success": return .success
        case "failure", "timed_out", "startup_failure": return .failure
        case "cancelled": return .cancelled
        default: return .neutral
        }
    }

    var isActive: Bool { status != "completed" }

    /// Unfinished runs first, then everything else, each newest first.
    static func groups(of runs: [WorkflowRun]) -> [RunGroup] {
        let sorted = runs.sorted { $0.createdAt > $1.createdAt }
        let active = sorted.filter(\.isActive)
        let finished = sorted.filter { !$0.isActive }
        var groups: [RunGroup] = []
        if !active.isEmpty { groups.append(RunGroup(title: "In progress", items: active)) }
        if !finished.isEmpty { groups.append(RunGroup(title: "Finished", items: finished)) }
        return groups
    }
}

struct RunGroup: Identifiable {
    let title: String
    let items: [WorkflowRun]
    var id: String { title }
}

/// On recent SDKs `@State` resolves to a macro whose compiler plugin ships only with full Xcode.
/// Going through a typealias selects the plain property wrapper, so the app still builds with
/// just the Command Line Tools.
typealias ViewState = SwiftUI.State
