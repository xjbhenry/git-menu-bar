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
      viewer { login }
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

    static func fetch(account: Account, token: String, range: TimeRange) async throws -> AccountResult {
        guard let url = account.graphQLURL else { throw GitHubError.badHost }

        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("GitMenuBar", forHTTPHeaderField: "User-Agent")
        let variables: [String: Any] = [
            "review": PRSection.review.searchQuery(range: range),
            "created": PRSection.created.searchQuery(range: range),
            "landed": PRSection.landed.searchQuery(range: range),
            "n": pageSize,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw GitHubError.http(http.statusCode)
        }

        return try parse(data, host: account.host)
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
        let viewer: Actor?
        let review: Search?
        let created: Search?
        let landed: Search?
    }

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
