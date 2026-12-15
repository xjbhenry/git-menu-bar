import Foundation

/// Tokens live in a file only this user can read (directory 0700, file 0600), the same
/// approach as `gh auth login --insecure-storage`.
///
/// The Keychain would be the stricter choice, but macOS ties Keychain access to the app's
/// code signature, and a locally built app has no stable one: every read raised a
/// login-password prompt. Trade-off: any process running as this user can read the file.
enum TokenFile {
    private static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/GitMenuBar/tokens.json")
    }

    static func load() -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let tokens = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return tokens
    }

    static func save(_ tokens: [String: String]) -> Bool {
        let files = FileManager.default
        do {
            let directory = url.deletingLastPathComponent()
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try JSONEncoder().encode(tokens).write(to: url, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            NSLog("GitMenuBar: could not save tokens: %@", error.localizedDescription)
            return false
        }
    }
}

/// Fallback when no token is saved: borrow the GitHub CLI's login for that host.
enum GHCLI {
    private static let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]

    static func token(for host: String) -> String? {
        guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["auth", "token", "--hostname", host]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return token.isEmpty ? nil : token
    }
}

enum Credentials {
    private static let lock = NSLock()
    private static var loaded: [String: String]?

    static func token(for host: String) -> String? {
        if let saved = tokens()[host], !saved.isEmpty { return saved }
        // Not stored by us: the GitHub CLI login can change underneath us, so ask each time.
        return GHCLI.token(for: host)
    }

    @discardableResult
    static func save(_ token: String, for host: String) -> Bool {
        update { $0[host] = token }
    }

    static func forget(host: String) {
        _ = update { $0[host] = nil }
    }

    private static func tokens() -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        if let loaded { return loaded }
        let fresh = TokenFile.load()
        loaded = fresh
        return fresh
    }

    private static func update(_ change: (inout [String: String]) -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var tokens = loaded ?? TokenFile.load()
        change(&tokens)
        loaded = tokens
        return TokenFile.save(tokens)
    }
}

/// Launch at login via a per-user LaunchAgent.
///
/// `SMAppService` is the modern API, but it refuses ad-hoc signed apps ("Operation not
/// permitted"), which is what a local build without a Developer ID is. A LaunchAgent has
/// no signing requirement: launchd runs it at every login and it simply opens the app.
enum LoginItem {
    private static let label = "com.jiabeixu.GitMenuBar.launcher"

    private static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    /// Only a real .app bundle can be reopened at login, not `swift run`.
    static var isAvailable: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static var isEnabled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    static func setEnabled(_ enabled: Bool) throws {
        let files = FileManager.default
        guard enabled else {
            if files.fileExists(atPath: plistURL.path) { try files.removeItem(at: plistURL) }
            return
        }
        let job: [String: Any] = [
            "Label": label,
            // Go through `open` so the app starts as a normal app rather than a launchd child.
            "ProgramArguments": ["/usr/bin/open", "-g", Bundle.main.bundlePath],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
        try files.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: plistURL, options: .atomic)
    }

    /// Turn on once, the first time the app runs; afterwards the Settings toggle is the source of truth.
    /// If the app has been moved since, repoint the existing agent at the new location.
    static func enableOnFirstLaunch() {
        guard isAvailable else { return }
        let key = "launchAgentConfigured"
        let firstRun = !UserDefaults.standard.bool(forKey: key)
        guard firstRun || isEnabled else { return }
        do {
            try setEnabled(true)
            UserDefaults.standard.set(true, forKey: key)
        } catch {
            NSLog("GitMenuBar: could not set up launch at login: %@", error.localizedDescription)
        }
    }
}
