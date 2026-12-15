import AppKit
import Foundation

@MainActor
final class PRStore: ObservableObject {
    @Published private(set) var accounts: [Account] = []
    @Published private(set) var results: [String: AccountResult] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var isLoading = false
    @Published private(set) var lastUpdated: Date?
    @Published var showingSettings = false
    @Published var selectedTab: PanelTab = .review
    @Published private(set) var signIn: DeviceSignIn?
    @Published private(set) var isStartingSignIn = false
    @Published var signInError: String?
    @Published var refreshMinutes: Int {
        didSet {
            UserDefaults.standard.set(refreshMinutes, forKey: Keys.refreshMinutes)
            scheduleTimer()
        }
    }

    @Published var timeRange: TimeRange {
        didSet {
            guard timeRange != oldValue else { return }
            UserDefaults.standard.set(timeRange.rawValue, forKey: Keys.timeRange)
            refresh()
        }
    }

    /// The Actions tab is opt-in: it costs one extra request per repository on every refresh.
    @Published var showActions: Bool {
        didSet {
            guard showActions != oldValue else { return }
            if !isDemo { UserDefaults.standard.set(showActions, forKey: Keys.showActions) }
            if !showActions, selectedTab == .actions { selectedTab = .review }
            scheduleFastRefreshIfNeeded()
            refresh()
        }
    }

    var visibleTabs: [PanelTab] {
        PanelTab.allCases.filter { $0 != .actions || showActions }
    }

    private enum Keys {
        static let showActions = "showActionsTab"
        static let accounts = "accounts"
        static let refreshMinutes = "refreshMinutes"
        static let timeRange = "timeRangeDays"
    }

    /// Set when a refresh is asked for while one is running, so the newest settings still get fetched.
    private var refreshQueued = false

    /// Demo mode shows made-up data and must never fetch, or overwrite real saved accounts.
    private let isDemo: Bool
    private var timer: Timer?
    private var fastRefresh: DispatchWorkItem?
    /// While a workflow run is unfinished, check back this often instead of waiting for the timer.
    static let activeRunRefreshInterval: TimeInterval = 60
    private var signInTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?

    init(demo: Bool = false) {
        isDemo = demo
        let saved = UserDefaults.standard.integer(forKey: Keys.refreshMinutes)
        refreshMinutes = saved > 0 ? saved : 5
        timeRange = (UserDefaults.standard.object(forKey: Keys.timeRange) as? Int)
            .flatMap(TimeRange.init(rawValue:)) ?? .fallback
        showActions = demo || UserDefaults.standard.bool(forKey: Keys.showActions)
        if demo {
            accounts = [Account(host: Demo.host)]
            results = [Demo.host: Demo.result()]
            lastUpdated = Calendar.current.date(bySettingHour: 9, minute: 41, second: 0, of: Date())
            return
        }
        if let data = UserDefaults.standard.data(forKey: Keys.accounts),
           let decoded = try? JSONDecoder().decode([Account].self, from: data) {
            accounts = decoded
        }

        LoginItem.enableOnFirstLaunch()
        scheduleTimer()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Give the network a moment to come back after sleep.
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                Task { @MainActor in self?.refresh() }
            }
        }
        refresh()
    }

    // MARK: - Derived state

    func items(_ section: PRSection) -> [PullRequest] {
        let merged = accounts.flatMap { results[$0.host]?.sections[section]?.items ?? [] }
        return merged.sorted {
            if section == .landed { return ($0.mergedAt ?? $0.updatedAt) > ($1.mergedAt ?? $1.updatedAt) }
            return $0.updatedAt > $1.updatedAt
        }
    }

    func total(_ section: PRSection) -> Int {
        accounts.reduce(0) { $0 + (results[$1.host]?.sections[section]?.total ?? 0) }
    }

    var reviewCount: Int { total(.review) }

    func groups(_ section: PRSection) -> [PRGroup] {
        section.groups(of: items(section))
    }

    func runGroups() -> [RunGroup] {
        guard showActions else { return [] }
        return WorkflowRun.groups(of: accounts.flatMap { results[$0.host]?.runs ?? [] })
    }

    var activeRunCount: Int {
        guard showActions else { return 0 }
        return accounts.reduce(0) { $0 + (results[$1.host]?.runs.filter(\.isActive).count ?? 0) }
    }

    func login(for host: String) -> String? {
        guard let login = results[host]?.login, !login.isEmpty else { return nil }
        return login
    }

    // MARK: - Accounts

    /// Returns an error message, or nil on success.
    func addAccount(host rawHost: String, token: String) -> String? {
        let host = Account.normalizeHost(rawHost)
        guard !host.isEmpty, host.contains("."), Account(host: host).graphQLURL != nil else {
            return "Enter a host like github.com or github.mycompany.com"
        }
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            // Blank means "borrow the GitHub CLI login"; refuse if there is none, rather than
            // adding an account that can never authenticate.
            guard Credentials.token(for: host) != nil else {
                return "No GitHub CLI login found for \(host). Use Sign in with GitHub, or paste a token."
            }
        } else if !Credentials.save(token, for: host) {
            return "Could not save the token"
        }
        if !accounts.contains(where: { $0.host == host }) {
            accounts.append(Account(host: host))
            saveAccounts()
        }
        errors[host] = nil
        refresh()
        return nil
    }

    // MARK: - OAuth sign-in

    /// Runs in the store, not the view: the panel closes as soon as the browser opens,
    /// and polling has to keep going until the user approves.
    func startSignIn(host rawHost: String) {
        let host = Account.normalizeHost(rawHost)
        guard !host.isEmpty, host.contains(".") else {
            signInError = "Enter a host like github.com or github.mycompany.com"
            return
        }
        cancelSignIn()
        signInError = nil
        isStartingSignIn = true
        signInTask = Task {
            do {
                let code = try await OAuth.requestCode(host: host)
                isStartingSignIn = false
                signIn = DeviceSignIn(host: host, userCode: code.userCode, verificationURL: code.verificationURL)
                let token = try await OAuth.waitForToken(host: host, code: code)
                signIn = nil
                if let problem = addAccount(host: host, token: token) {
                    signInError = problem
                } else {
                    showingSettings = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                isStartingSignIn = false
                signIn = nil
                signInError = error.localizedDescription
                showingSettings = true  // that is where the error is shown
            }
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        signIn = nil
        isStartingSignIn = false
    }

    func removeAccount(_ account: Account) {
        accounts.removeAll { $0.host == account.host }
        results[account.host] = nil
        errors[account.host] = nil
        Credentials.forget(host: account.host)
        saveAccounts()
    }

    private func saveAccounts() {
        guard !isDemo else { return }
        if let data = try? JSONEncoder().encode(accounts) {
            UserDefaults.standard.set(data, forKey: Keys.accounts)
        }
    }

    // MARK: - Refresh

    func refreshIfStale() {
        guard let lastUpdated else { return refresh() }
        if Date().timeIntervalSince(lastUpdated) > 60 { refresh() }
    }

    func refresh() {
        guard !isDemo, !accounts.isEmpty else { return }
        guard !isLoading else {
            refreshQueued = true
            return
        }
        isLoading = true
        let snapshot = accounts
        let range = timeRange
        let includeRuns = showActions
        Task {
            await withTaskGroup(of: (String, Result<AccountResult, Error>).self) { group in
                for account in snapshot {
                    group.addTask {
                        do {
                            // File / `gh` lookups block, so keep them off the main actor.
                            let token = await Task.detached { Credentials.token(for: account.host) }.value
                            guard let token else { throw GitHubError.noToken }
                            return (account.host, .success(try await GitHubClient.fetch(account: account, token: token, range: range, includeRuns: includeRuns)))
                        } catch {
                            return (account.host, .failure(error))
                        }
                    }
                }
                for await (host, outcome) in group {
                    guard accounts.contains(where: { $0.host == host }) else { continue }
                    switch outcome {
                    case .success(let result):
                        results[host] = result
                        errors[host] = nil
                    case .failure(let error):
                        // Keep showing the last good data; just surface the error.
                        errors[host] = error.localizedDescription
                    }
                }
            }
            lastUpdated = Date()
            isLoading = false
            scheduleFastRefreshIfNeeded()
            if refreshQueued {
                refreshQueued = false
                refresh()
            }
        }
    }

    private func scheduleFastRefreshIfNeeded() {
        fastRefresh?.cancel()
        fastRefresh = nil
        guard activeRunCount > 0 else { return }
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        fastRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.activeRunRefreshInterval, execute: work)
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: TimeInterval(refreshMinutes * 60), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}
