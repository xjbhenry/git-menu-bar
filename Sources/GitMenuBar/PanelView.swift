import SwiftUI

enum Theme {
    static let open = Color(red: 0.18, green: 0.64, blue: 0.31)
    static let merged = Color(red: 0.54, green: 0.34, blue: 0.90)
    static let danger = Color(red: 0.86, green: 0.24, blue: 0.24)
    static let pending = Color(red: 0.85, green: 0.60, blue: 0.10)
    static let draft = Color.secondary

    static let rowHeight: CGFloat = 54
    static let groupHeaderHeight: CGFloat = 28
    static let maxListHeight: CGFloat = 470
}

struct PanelView: View {
    @EnvironmentObject private var store: PRStore
    private var tab: PanelTab { store.selectedTab }

    private var inSettings: Bool {
        store.showingSettings || store.accounts.isEmpty || store.signIn != nil
    }

    var body: some View {
        // The window animates its own height. So that this looks smooth, the footer is pinned
        // to the window's bottom edge and rides along, while the area above keeps its natural
        // height, stays top-aligned, and is clipped or revealed as the window moves.
        // Both parts report their height; the window sizes itself to the sum.
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                if inSettings {
                    SettingsView()
                } else {
                    tabBar
                    errorBanner
                    list
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .reportPanelHeight()
            // minHeight 0 is what lets this area be shorter than its content mid-animation;
            // without it the whole panel overflows the window and the footer is pushed out.
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .clipped()

            VStack(spacing: 0) {
                Divider()
                footer
            }
            .reportPanelHeight()
            .layoutPriority(1)
        }
        .frame(width: StatusItemController.width)
        .frame(maxHeight: .infinity)
        .overlay(
            RoundedRectangle(cornerRadius: StatusItemController.cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }

    // MARK: - Tabs

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(store.visibleTabs) { item in
                TabPill(
                    // Four tabs leave less room, so the longest label is shortened.
                    title: item == .review && store.showActions ? "Review" : item.title,
                    count: badgeCount(item),
                    highlight: item == .review,
                    selected: item == tab
                ) {
                    store.selectedTab = item
                }
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    /// Review and My PRs count what is open; Actions counts unfinished runs.
    /// Landed is history, so a running total there is noise.
    private func badgeCount(_ tab: PanelTab) -> Int {
        switch tab {
        case .review: return store.total(.review)
        case .created: return store.total(.created)
        case .landed: return 0
        case .actions: return store.activeRunCount
        }
    }

    @ViewBuilder
    private var errorBanner: some View {
        let failing = store.accounts.filter { store.errors[$0.host] != nil }
        if !failing.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.pending)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(failing) { account in
                        HStack(spacing: 8) {
                            Text("**\(account.host)** — \(store.errors[account.host] ?? "")")
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            // Straight into the device sign-in for that host; no detour via Settings.
                            Button("Sign in") { store.startSignIn(host: account.host) }
                                .controlSize(.small)
                        }
                    }
                }
            }
            .font(.system(size: 11))
            .padding(10)
            .background(Theme.pending.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }

    // MARK: - List

    @ViewBuilder
    private var list: some View {
        if let section = tab.section {
            pullRequestList(section)
        } else {
            runList
        }
    }

    @ViewBuilder
    private func pullRequestList(_ section: PRSection) -> some View {
        let groups = store.groups(section)
        let shown = groups.reduce(0) { $0 + $1.items.count }
        let hidden = max(store.total(section) - shown, 0)

        if groups.isEmpty {
            emptyState
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(groups) { group in
                        if !group.title.isEmpty {
                            GroupHeader(title: group.title, count: group.items.count)
                        }
                        ForEach(group.items) { pr in
                            PRRow(pr: pr, section: section)
                        }
                    }
                    if hidden > 0 {
                        Text("\(hidden) more not shown")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .frame(height: Theme.groupHeaderHeight)
                    }
                }
                .padding(.bottom, 6)
            }
            // Rows and headers have fixed heights, so the panel can hug its content exactly.
            .frame(height: listHeight(groups.map { (!$0.title.isEmpty, $0.items.count) }, hasFooter: hidden > 0))
        }
    }

    @ViewBuilder
    private var runList: some View {
        let groups = store.runGroups()
        if groups.isEmpty {
            emptyState
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(groups) { group in
                        GroupHeader(title: group.title, count: group.items.count)
                        ForEach(group.items) { run in
                            RunRow(run: run)
                        }
                    }
                }
                .padding(.bottom, 6)
            }
            .frame(height: listHeight(groups.map { (true, $0.items.count) }, hasFooter: false))
        }
    }

    /// Each entry is (has a header, number of rows).
    private func listHeight(_ groups: [(Bool, Int)], hasFooter: Bool) -> CGFloat {
        var height: CGFloat = 6
        for (hasHeader, rows) in groups {
            if hasHeader { height += Theme.groupHeaderHeight }
            height += CGFloat(rows) * Theme.rowHeight
        }
        if hasFooter { height += Theme.groupHeaderHeight }
        return min(height, Theme.maxListHeight)
    }

    private var emptyState: some View {
        let tint = tab == .review ? Theme.open : Color.secondary
        return VStack(spacing: 10) {
            if store.isLoading && store.lastUpdated == nil {
                ProgressView().controlSize(.small)
                Text("Loading…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: tab == .review ? "checkmark" : "tray")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 44, height: 44)
                    .background(tint.opacity(0.12), in: Circle())
                Text(tab.emptyTitle)
                    .font(.system(size: 13, weight: .medium))
                if let detail = tab.emptyDetail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 190)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 4) {
            if store.isLoading {
                ProgressView().controlSize(.mini)
                Text("Refreshing…").padding(.leading, 4)
            } else if let updated = store.lastUpdated {
                Circle()
                    .fill(store.errors.isEmpty ? Theme.open : Theme.pending)
                    .frame(width: 6, height: 6)
                Text("Updated \(updated.formatted(date: .omitted, time: .shortened))")
                    .padding(.leading, 2)
            }
            Spacer()
            IconButton(symbol: "arrow.clockwise", help: "Refresh (⌘R)") { store.refresh() }
                .keyboardShortcut("r")
                .disabled(store.isLoading || store.accounts.isEmpty)
            IconButton(symbol: inSettings ? "list.bullet" : "gearshape",
                       help: inSettings ? "Back to pull requests" : "Settings (⌘,)") {
                store.showingSettings.toggle()
            }
            .keyboardShortcut(",")
            .disabled(store.accounts.isEmpty || store.signIn != nil)
            IconButton(symbol: "power", help: "Quit GitMenuBar (⌘Q)") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
    }
}

// MARK: - Pieces

private struct TabPill: View {
    let title: String
    let count: Int
    let highlight: Bool
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(highlight ? Color.white : Color.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(highlight ? Color.accentColor : Color.primary.opacity(0.10), in: Capsule())
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct GroupHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(title.uppercased())
                .tracking(0.6)
            Text("\(count)")
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .frame(height: Theme.groupHeaderHeight)
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 24)
                .background(hovering ? Color.primary.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

struct PRRow: View {
    let pr: PullRequest
    let section: PRSection
    @ViewState private var hovering = false

    var body: some View {
        Button {
            NSWorkspace.shared.open(pr.url)
        } label: {
            HStack(spacing: 10) {
                leading
                VStack(alignment: .leading, spacing: 3) {
                    Text(pr.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    HStack(spacing: 4) {
                        Text(verbatim: "\(pr.repo) #\(pr.number)")  // verbatim: no "2,754"
                            .lineLimit(1)
                            .truncationMode(.head)
                            .layoutPriority(1)
                        Text("· \(detail)")
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                trailing
            }
            .padding(.horizontal, 10)
            .frame(height: Theme.rowHeight - 4)
            .background(hovering ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .frame(height: Theme.rowHeight)
        .onHover { hovering = $0 }
        .help("\(pr.title)\n\(pr.url.absoluteString)")
    }

    /// Reviews show who is asking; your own PRs show their state instead of your own face.
    @ViewBuilder
    private var leading: some View {
        if section == .review {
            Avatar(url: pr.avatarURL, name: pr.author)
        } else {
            let (symbol, color): (String, Color) =
                section == .landed ? ("arrow.triangle.merge", Theme.merged)
                : pr.isDraft ? ("pencil", Theme.draft)
                : ("arrow.triangle.pull", Theme.open)
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 28, height: 28)
                .background(color.opacity(0.14), in: Circle())
        }
    }

    private var detail: String {
        let age = Self.age(section == .landed ? (pr.mergedAt ?? pr.updatedAt) : pr.updatedAt)
        return section == .review ? "\(pr.author) · \(age)" : age
    }

    private var trailing: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if section != .landed {
                HStack(spacing: 5) {
                    checkIcon
                    reviewBadge
                }
            }
            if let additions = pr.additions, let deletions = pr.deletions {
                HStack(spacing: 4) {
                    Text("+\(additions)").foregroundStyle(Theme.open)
                    Text("−\(deletions)").foregroundStyle(Theme.danger)
                }
                .font(.system(size: 10, weight: .medium).monospacedDigit())
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private var checkIcon: some View {
        switch pr.checkState {
        case "SUCCESS":
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.open).help("Checks passed")
        case "FAILURE", "ERROR":
            Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.danger).help("Checks failed")
        case "PENDING", "EXPECTED":
            Image(systemName: "circle.dotted").foregroundStyle(Theme.pending).help("Checks running")
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var reviewBadge: some View {
        if pr.isDraft {
            Badge(text: "Draft", color: Theme.draft)
        } else {
            switch pr.reviewDecision {
            case "APPROVED": Badge(text: "Approved", color: Theme.open)
            case "CHANGES_REQUESTED": Badge(text: "Changes requested", color: Theme.danger)
            case "REVIEW_REQUIRED": Badge(text: "Needs review", color: Theme.pending)
            default: EmptyView()
            }
        }
    }

    static func age(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(now.timeIntervalSince(date), 0)
        switch seconds {
        case ..<60: return "now"
        case ..<3_600: return "\(Int(seconds / 60))m ago"
        case ..<86_400: return "\(Int(seconds / 3_600))h ago"
        case ..<(30 * 86_400): return "\(Int(seconds / 86_400))d ago"
        case ..<(365 * 86_400): return "\(Int(seconds / (30 * 86_400)))mo ago"
        default: return "\(Int(seconds / (365 * 86_400)))y ago"
        }
    }
}

struct RunRow: View {
    let run: WorkflowRun
    @ViewState private var hovering = false

    private var look: (symbol: String, color: Color) {
        switch run.state {
        case .running: return ("arrow.triangle.2.circlepath", Theme.pending)
        case .queued: return ("clock", Theme.draft)
        case .success: return ("checkmark", Theme.open)
        case .failure: return ("xmark", Theme.danger)
        case .cancelled: return ("slash.circle", Theme.draft)
        case .neutral: return ("minus", Theme.draft)
        }
    }

    var body: some View {
        Button {
            NSWorkspace.shared.open(run.url)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: look.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(look.color)
                    .frame(width: 28, height: 28)
                    .background(look.color.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(run.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    HStack(spacing: 4) {
                        Text(verbatim: "\(run.repo) · \(run.workflow) #\(run.number)")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .layoutPriority(1)
                        Text("· \(PRRow.age(run.createdAt))")
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 4) {
                    Badge(text: run.state.label, color: look.color)
                    if !run.branch.isEmpty {
                        Text(verbatim: run.branch)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 110, alignment: .trailing)
                    }
                }
                .fixedSize()
            }
            .padding(.horizontal, 10)
            .frame(height: Theme.rowHeight - 4)
            .background(hovering ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .frame(height: Theme.rowHeight)
        .onHover { hovering = $0 }
        .help("\(run.title)\n\(run.url.absoluteString)")
    }
}

struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}

struct Avatar: View {
    let url: URL?
    let name: String

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                // Enterprise hosts in private mode may not serve avatars to us; fall back to an initial.
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.primary.opacity(0.10))
            }
        }
        .frame(width: 28, height: 28)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.08)))
    }
}
