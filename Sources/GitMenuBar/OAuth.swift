import Foundation

/// GitHub OAuth device flow: show the user a short code, they approve it in the browser,
/// and we poll until GitHub hands back a token. Works on github.com and GitHub Enterprise Server.
enum OAuth {
    /// The GitHub CLI's public OAuth app. It is pre-registered on github.com and on every
    /// GitHub Enterprise Server, so sign-in works with no setup; the authorization shows up
    /// as "GitHub CLI". Override per host with your own OAuth app's client ID if you prefer.
    static let defaultClientID = "178c6fc778ccc68e1d6a"
    static let scopes = "repo read:org"

    struct DeviceCode {
        let deviceCode: String
        let userCode: String
        let verificationURL: URL
        let interval: TimeInterval
        let expiresAt: Date
    }

    enum Failure: LocalizedError {
        case unreachable(String)
        case rejected(String)
        case expired
        case denied

        var errorDescription: String? {
            switch self {
            case .unreachable(let host): return "Could not start sign-in with \(host)"
            case .rejected(let message): return message
            case .expired: return "The sign-in code expired — try again"
            case .denied: return "Sign-in was cancelled on GitHub"
            }
        }
    }

    static func clientID(for host: String) -> String {
        let custom = UserDefaults.standard.string(forKey: "oauthClientID.\(host)") ?? ""
        return custom.isEmpty ? defaultClientID : custom
    }

    static func setClientID(_ clientID: String, for host: String) {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            UserDefaults.standard.removeObject(forKey: "oauthClientID.\(host)")
        } else {
            UserDefaults.standard.set(trimmed, forKey: "oauthClientID.\(host)")
        }
    }

    static func requestCode(host: String) async throws -> DeviceCode {
        let json = try await post(host: host, path: "/login/device/code",
                                  form: ["client_id": clientID(for: host), "scope": scopes])
        guard let deviceCode = json["device_code"] as? String,
              let userCode = json["user_code"] as? String,
              let uri = json["verification_uri"] as? String,
              let url = URL(string: uri) else {
            if let message = (json["error_description"] ?? json["error"]) as? String {
                throw Failure.rejected(message)
            }
            throw Failure.unreachable(host)
        }
        let interval = (json["interval"] as? Double) ?? 5
        let expiresIn = (json["expires_in"] as? Double) ?? 900
        return DeviceCode(deviceCode: deviceCode, userCode: userCode, verificationURL: url,
                          interval: interval, expiresAt: Date().addingTimeInterval(expiresIn))
    }

    /// Polls until the user approves (returns the token), declines, or the code expires.
    static func waitForToken(host: String, code: DeviceCode) async throws -> String {
        var interval = code.interval
        while Date() < code.expiresAt {
            try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            // A dropped connection mid-wait should not abort the sign-in; just poll again.
            guard let json = try? await post(host: host, path: "/login/oauth/access_token", form: [
                "client_id": clientID(for: host),
                "device_code": code.deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            ]) else {
                try Task.checkCancellation()
                continue
            }
            if let token = json["access_token"] as? String, !token.isEmpty { return token }
            switch json["error"] as? String {
            case "authorization_pending": continue
            case "slow_down": interval = (json["interval"] as? Double) ?? interval + 5
            case "expired_token": throw Failure.expired
            case "access_denied": throw Failure.denied
            default:
                throw Failure.rejected((json["error_description"] as? String) ?? "Sign-in failed")
            }
        }
        throw Failure.expired
    }

    private static func post(host: String, path: String, form: [String: String]) async throws -> [String: Any] {
        guard let url = URL(string: "https://\(host)\(path)") else { throw Failure.unreachable(host) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = form
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
            .data(using: .utf8)
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.unreachable(host)
        }
        return json
    }
}
