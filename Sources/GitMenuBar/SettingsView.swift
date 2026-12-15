import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: PRStore

    @ViewState private var host = ""
    @ViewState private var token = ""
    @ViewState private var clientID = ""
    @ViewState private var showOtherOptions = false
    @ViewState private var launchAtLogin = LoginItem.isEnabled
    @ViewState private var loginItemError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            title
            if let signIn = store.signIn {
                signInCard(signIn)
            } else {
                if !store.accounts.isEmpty { accountsCard }
                addCard
                lookbackCard
                preferencesCard
            }
        }
        .padding(12)
    }

    @ViewBuilder
    private var title: some View {
        if store.accounts.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Welcome to GitMenuBar")
                    .font(.system(size: 15, weight: .semibold))
                Text("Connect github.com or your GitHub Enterprise host to see your pull requests.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 2)
        } else {
            Text("Settings")
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 2)
        }
    }

    // MARK: - Device sign-in

    private func signInCard(_ signIn: DeviceSignIn) -> some View {
        Card {
            VStack(spacing: 12) {
                Text("Enter this code on **\(signIn.host)**")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text(signIn.userCode)
                    .font(.system(size: 28, weight: .bold, design: .monospaced))
                    .tracking(2)
                    .textSelection(.enabled)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(signIn.userCode, forType: .string)
                    NSWorkspace.shared.open(signIn.verificationURL)
                } label: {
                    Text("Copy code and open GitHub")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for you to approve…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { store.cancelSignIn() }
                        .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Accounts

    private var accountsCard: some View {
        Card(title: "Accounts") {
            VStack(spacing: 10) {
                ForEach(store.accounts) { account in
                    let error = store.errors[account.host]
                    HStack(spacing: 10) {
                        Image(systemName: error == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(error == nil ? Theme.open : Theme.pending)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(account.host)
                                .font(.system(size: 13, weight: .medium))
                            Text(error ?? store.login(for: account.host).map { "Signed in as \($0)" } ?? "Connecting…")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if error != nil {
                            Button("Sign in again") { store.startSignIn(host: account.host) }
                                .controlSize(.small)
                        }
                        IconButton(symbol: "trash", help: "Remove account and delete its saved token") {
                            store.removeAccount(account)
                        }
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var addCard: some View {
        Card(title: store.accounts.isEmpty ? nil : "Add an account") {
            VStack(alignment: .leading, spacing: 10) {
                TextField("github.com or github.mycompany.com", text: $host)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .onSubmit(signIn)

                Button(action: signIn) {
                    HStack(spacing: 6) {
                        if store.isStartingSignIn { ProgressView().controlSize(.small) }
                        Text("Sign in with GitHub")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(hostIsEmpty || store.isStartingSignIn)

                if let problem = store.signInError {
                    Text(problem)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }

                DisclosureGroup("Other options", isExpanded: $showOtherOptions) {
                    otherOptions.padding(.top, 8)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
        }
    }

    private var otherOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Use a personal access token instead (**repo** and **read:org** scopes). Leave it blank to reuse your GitHub CLI login.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                SecureField("Personal access token", text: $token)
                    .textFieldStyle(.roundedBorder)
                Button("Paste") {
                    token = NSPasteboard.general.string(forType: .string)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                }
                Button("Save") {
                    store.signInError = store.addAccount(host: host, token: token)
                    if store.signInError == nil {
                        host = ""
                        token = ""
                        store.showingSettings = false
                    }
                }
                .disabled(hostIsEmpty)
            }
            Divider().padding(.vertical, 2)
            Text("Sign-in uses the GitHub CLI's OAuth app, so GitHub will show the request as \"GitHub CLI\". To use your own OAuth app (with device flow enabled), enter its client ID.")
                .fixedSize(horizontal: false, vertical: true)
            TextField("OAuth client ID (optional)", text: $clientID)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
        }
        .controlSize(.small)
    }

    private var hostIsEmpty: Bool {
        host.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func signIn() {
        guard !hostIsEmpty else { return }
        let normalized = Account.normalizeHost(host)
        if !clientID.trimmingCharacters(in: .whitespaces).isEmpty {
            OAuth.setClientID(clientID, for: normalized)
        }
        store.startSignIn(host: normalized)
    }

    // MARK: - Look back

    /// One row per visible tab: how far back that tab's list reaches.
    private var lookbackCard: some View {
        Card(title: "Look back") {
            VStack(spacing: 10) {
                ForEach(Array(store.visibleTabs.enumerated()), id: \.element) { index, tab in
                    if index > 0 { Divider() }
                    HStack {
                        Text(tab.settingsTitle)
                        Spacer()
                        Picker("", selection: Binding(
                            get: { store.lookback[tab] },
                            set: { store.lookback[tab] = $0 }
                        )) {
                            ForEach(TimeRange.allCases) { range in
                                Text(range.title).tag(range)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .fixedSize()
                    }
                }
            }
            .font(.system(size: 13))
        }
    }

    // MARK: - Preferences

    private var preferencesCard: some View {
        Card(title: "Preferences") {
            VStack(spacing: 10) {
                HStack {
                    Text("Launch at login")
                    Spacer()
                    Toggle("", isOn: $launchAtLogin)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(!LoginItem.isAvailable)
                        .onChange(of: launchAtLogin) { enabled in
                            guard enabled != LoginItem.isEnabled else { return }
                            do {
                                try LoginItem.setEnabled(enabled)
                                loginItemError = nil
                            } catch {
                                loginItemError = error.localizedDescription
                                launchAtLogin = LoginItem.isEnabled
                            }
                        }
                }
                if let loginItemError {
                    Text(loginItemError)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Show GitHub Actions tab")
                        Text("Workflow runs you triggered")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $store.showActions)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                Divider()
                HStack {
                    Text("Refresh every")
                    Spacer()
                    Picker("", selection: $store.refreshMinutes) {
                        ForEach([1, 2, 5, 10, 15, 30], id: \.self) { minutes in
                            Text(minutes == 1 ? "1 minute" : "\(minutes) minutes").tag(minutes)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                }
            }
            .font(.system(size: 13))
        }
        .onAppear { launchAtLogin = LoginItem.isEnabled }
    }
}

/// A rounded, lightly tinted container with an optional small-caps title.
struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            content
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}
