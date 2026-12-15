import Foundation

enum GitHubError: LocalizedError {
    case badHost
    case noToken
    case http(Int)
    case graphQL(String)

    var errorDescription: String? {
        switch self {
        case .badHost: return "Invalid host"
        case .noToken: return "Not signed in"
        case .http(401): return "Sign-in expired or was revoked"
        case .http(403): return "Forbidden (403) — token is missing scopes or SSO authorization"
        case .http(let code): return "HTTP \(code)"
        case .graphQL(let message): return message
        }
    }
}

enum GitHubClient {
    static let pageSize = 30

    private static let query = """
    query($review: String!, $created: String!, $landed: String!, $n: Int!) {
      viewer {
        login
        repositories(first: 5, orderBy: {field: PUSHED_AT, direction: DESC}, ownerAffiliations: [OWNER]) {
          nodes { nameWithOwner }
        }
      }
      review: search(query: $review, type: ISSUE, first: $n) { issueCount nodes { ...pr } }
      created: search(query: $created, type: ISSUE, first: $n) { issueCount nodes { ...pr } }
      landed: search(query: $landed, type: ISSUE, first: $n) { issueCount nodes { ...pr } }
    }
    fragment pr on PullRequest {
      id number title url isDraft updatedAt mergedAt reviewDecision additions deletions
      author { login avatarUrl(size: 64) }
      repository { nameWithOwner }
      commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
    }
    """

    static func fetch(account: Account, token: String, lookback: Lookback, includeRuns: Bool) async throws -> AccountResult {
        guard let url = account.graphQLURL else { throw GitHubError.badHost }

        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("GitMenuBar", forHTTPHeaderField: "User-Agent")
        let variables: [String: Any] = [
            "review": PRSection.review.searchQuery(range: lookback.review),
            "created": PRSection.created.searchQuery(range: lookback.created),
            "landed": PRSection.landed.searchQuery(range: lookback.landed),
            "n": pageSize,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw GitHubError.http(http.statusCode)
        }

        var result = try parse(data, host: account.host)
        if includeRuns {
            result.runs = await fetchRuns(account: account, token: token, login: result.login,
                                          repos: result.actionRepos(), range: lookback.actions)
        }
        return result
    }

    // MARK: - Workflow runs

    static let runsPerRepo = 10
    static let maxRuns = 30

    /// Runs the user triggered, gathered repository by repository. Best effort: a repository
    /// with Actions disabled or no access just contributes nothing, and never fails the refresh.
    static func fetchRuns(account: Account, token: String, login: String,
                          repos: [String], range: TimeRange) async -> [WorkflowRun] {
        guard !login.isEmpty else { return [] }
        var query = [
            URLQueryItem(name: "actor", value: login),
            URLQueryItem(name: "per_page", value: String(runsPerRepo)),
        ]
        if let cutoff = range.cutoff() {
            query.append(URLQueryItem(name: "created", value: ">=\(cutoff)"))
        }
        let runs = await withTaskGroup(of: [WorkflowRun].self) { group in
            for repo in repos {
                guard let url = account.restURL(path: "/repos/\(repo)/actions/runs", query: query) else { continue }
                group.addTask {
                    var request = URLRequest(url: url, timeoutInterval: 20)
                    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                    request.setValue("GitMenuBar", forHTTPHeaderField: "User-Agent")
                    guard let (data, response) = try? await URLSession.shared.data(for: request),
                          (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
                    return parseRuns(data, host: account.host)
                }
            }
            var all: [WorkflowRun] = []
            for await batch in group { all += batch }
            return all
        }
        return Array(runs.sorted { $0.createdAt > $1.createdAt }.prefix(maxRuns))
    }

    /// Decodes a "list workflow runs" response body. Separate so it can be tested offline.
    static func parseRuns(_ data: Data, host: String) -> [WorkflowRun] {
        guard let decoded = try? JSONDecoder().decode(RunsResponse.self, from: data) else { return [] }
        let formatter = ISO8601DateFormatter()
        return (decoded.workflow_runs ?? []).compactMap { run in
            guard let id = run.id, let link = run.html_url.flatMap(URL.init(string:)),
                  let created = run.created_at.flatMap(formatter.date(from:)) else { return nil }
            let workflow = run.name ?? "Workflow"
            return WorkflowRun(
                id: "\(host)/run/\(id)", host: host, repo: run.repository?.full_name ?? "",
                workflow: workflow, title: run.display_title ?? workflow, branch: run.head_branch ?? "",
                number: run.run_number ?? 0, status: run.status ?? "completed",
                conclusion: run.conclusion, url: link, createdAt: created)
        }
    }

    private struct RunsResponse: Decodable { let workflow_runs: [RunNode]? }
    private struct RunRepo: Decodable { let full_name: String }
    private struct RunNode: Decodable {
        let id: Int?
        let name: String?
        let display_title: String?
        let head_branch: String?
        let run_number: Int?
        let status: String?
        let conclusion: String?
        let html_url: String?
        let created_at: String?
        let repository: RunRepo?
    }

    /// Turns a GraphQL response body into sections. Separate from `fetch` so it can be tested offline.
    static func parse(_ data: Data, host: String) throws -> AccountResult {
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        // GitHub can return partial data alongside errors (e.g. one SSO-protected org);
        // only fail when there is nothing usable.
        guard let payload = decoded.data else {
            throw GitHubError.graphQL(decoded.errors?.first?.message ?? "Empty response")
        }

        var result = AccountResult(login: payload.viewer?.login ?? "")
        result.ownedRepos = (payload.viewer?.repositories?.nodes ?? []).compactMap { $0?.nameWithOwner }
        let raw: [(PRSection, Search?)] = [(.review, payload.review), (.created, payload.created), (.landed, payload.landed)]
        for (section, search) in raw {
            var items = (search?.nodes ?? []).compactMap { $0?.pullRequest(host: host) }
            if section == .landed {
                items.sort { ($0.mergedAt ?? $0.updatedAt) > ($1.mergedAt ?? $1.updatedAt) }
            }
            result.sections[section] = SectionResult(total: search?.issueCount ?? items.count, items: items)
        }
        return result
    }

    // MARK: - Wire format

    private struct Response: Decodable {
        let data: Payload?
        let errors: [GQLError]?
    }

    private struct GQLError: Decodable { let message: String }

    private struct Payload: Decodable {
        let viewer: Viewer?
        let review: Search?
        let created: Search?
        let landed: Search?
    }

    private struct Viewer: Decodable {
        let login: String
        let repositories: RepoList?
    }
    private struct RepoList: Decodable { let nodes: [Repo?]? }

    private struct Search: Decodable {
        let issueCount: Int?
        let nodes: [Node?]?
    }

    private struct Actor: Decodable {
        let login: String
        let avatarUrl: String?
    }
    private struct Repo: Decodable { let nameWithOwner: String }
    private struct Commits: Decodable { let nodes: [CommitNode?]? }
    private struct CommitNode: Decodable { let commit: Commit? }
    private struct Commit: Decodable { let statusCheckRollup: Rollup? }
    private struct Rollup: Decodable { let state: String? }

    private struct Node: Decodable {
        let id: String?
        let number: Int?
        let title: String?
        let url: String?
        let isDraft: Bool?
        let updatedAt: String?
        let mergedAt: String?
        let reviewDecision: String?
        let additions: Int?
        let deletions: Int?
        let author: Actor?
        let repository: Repo?
        let commits: Commits?

        func pullRequest(host: String) -> PullRequest? {
            guard let id, let number, let title, let url, let link = URL(string: url) else { return nil }
            let formatter = ISO8601DateFormatter()
            return PullRequest(
                id: "\(host)/\(id)",
                host: host,
                number: number,
                title: title,
                url: link,
                repo: repository?.nameWithOwner ?? "",
                author: author?.login ?? "ghost",
                avatarURL: author?.avatarUrl.flatMap(URL.init(string:)),
                additions: additions,
                deletions: deletions,
                isDraft: isDraft ?? false,
                reviewDecision: reviewDecision,
                checkState: commits?.nodes?.first??.commit?.statusCheckRollup?.state,
                updatedAt: updatedAt.flatMap(formatter.date(from:)) ?? Date(),
                mergedAt: mergedAt.flatMap(formatter.date(from:))
            )
        }
    }
}
