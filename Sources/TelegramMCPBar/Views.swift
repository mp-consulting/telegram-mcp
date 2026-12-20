import TelegramMCPKit
import TelegramLink
import TelegramStore
import MPMenuBarKit
import SwiftUI

// One surface, sections and rows (no stacked cards). The send approval is the only emphasized block.

// MARK: Building blocks

struct SectionHeader: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title.uppercased())
            .font(.caption2.weight(.semibold))
            .tracking(0.5)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 2)
    }
}

/// A list row: icon, title, detail, trailing control.
struct Row<Trailing: View>: View {
    let systemImage: String
    var iconColor: Color = .secondary
    let title: String
    let detail: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage).font(.system(size: 15)).foregroundStyle(iconColor).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .help(detail)
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
    }
}

struct SectionDivider: View {
    var body: some View { Divider().padding(.horizontal, 16).padding(.top, 6) }
}

struct Checkmark: View {
    var body: some View {
        Image(systemName: "checkmark").font(.callout.weight(.bold)).foregroundStyle(.green).accessibilityLabel("Done")
    }
}

// MARK: Menu bar panel: one place, three tabs

enum PanelTab: String, CaseIterable, Identifiable {
    case telegram = "Chats"
    case claude = "Claude"
    case settings = "Settings"

    var id: String { rawValue }
}

struct MenuContent: View {
    @Bindable var model: AgentModel
    /// Fixes the tab (preview windows); nil follows the model.
    var fixedTab: PanelTab?

    var tab: PanelTab { fixedTab ?? model.panelTab }
    /// The tab's own height: the panel fits it, up to `maxHeight`, and scrolls beyond.
    @State private var contentHeight: CGFloat = 0
    static let maxHeight: CGFloat = 470

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            TabBar(model: model, selected: tab) { model.panelTab = $0 }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch tab {
                    case .telegram: TelegramTab(model: model)
                    case .claude: ClaudeTab(model: model)
                    case .settings: SettingsTab(model: model)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 8)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            // A short tab leaves no empty half-panel; a long one scrolls.
            .frame(height: contentHeight == 0 ? Self.maxHeight : min(contentHeight, Self.maxHeight))
            Divider()
            footer
        }
        .frame(width: 380)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text("Telegram MCP").font(.headline)
                HStack(spacing: 6) {
                    Circle().fill(model.headlineColor).frame(width: 7, height: 7)
                    Text(model.headline).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    @ViewBuilder private var footer: some View {
        HStack(spacing: 8) {
            switch tab {
            case .claude:
                SkillActions(model: model)
            case .settings:
                Button("More settings…") { model.openSettings?() }.buttonStyle(.link)
                    .keyboardShortcut(",", modifiers: .command).help("Files, accounts, remote access (⌘,)")
                Link("Help", destination: URL(string: "https://github.com/mp-consulting/telegram-mcp#readme")!)
                    .help("Opens the guide on GitHub")
                Spacer()
                Button("Check for Updates") { Task { await model.updater.check() } }
                    .disabled(!model.updater.isEnabled)
            case .telegram:
                Text(model.footerLine).font(.caption).foregroundStyle(.tertiary)
                Spacer()
            }
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                .buttonStyle(.borderless)
                .help("Quit Telegram MCP")
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// A segmented bar with one selection pill that slides from item to item; ⌘1, ⌘2… pick an item.
struct SegmentBar<Item: Hashable & Identifiable, Label: View>: View {
    let items: [Item]
    let selected: Item
    let select: (Item) -> Void
    @ViewBuilder var label: (Item) -> Label
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                Button { select(item) } label: {
                    label(item)
                        .font(.callout.weight(selected == item ? .semibold : .regular))
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .contentShape(Rectangle())
                        .background {
                            if selected == item {
                                RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.14))
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                }
                .buttonStyle(PressableButtonStyle())
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                .accessibilityAddTraits(selected == item ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.07)))
        .animatesChanges(of: selected)
    }
}

/// The panel's tabs, with a count badge on Telegram and a dot on Claude when something needs doing.
struct TabBar: View {
    @Bindable var model: AgentModel
    let selected: PanelTab
    let select: (PanelTab) -> Void

    var body: some View {
        SegmentBar(items: PanelTab.allCases, selected: selected, select: select) { tab in
            HStack(spacing: 5) {
                Text(tab.rawValue)
                if tab == .telegram, !model.pending.isEmpty {
                    Text("\(model.pending.count)")
                        .contentTransition(.numericText(value: Double(model.pending.count)))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(Capsule().fill(Color.orange))
                }
                if tab == .claude, model.claudeNeedsAction {
                    Circle().fill(Color.orange).frame(width: 6, height: 6)
                }
            }
        }
        .animatesChanges(of: model.pending.count)
    }
}

struct TelegramTab: View {
    @Bindable var model: AgentModel

    /// Rows that come and go while the panel is open slide into place. The approval queue sits outside
    /// both animated groups: it appears and leaves at once, so a Send button never lingers on screen.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { update }
            .animatesChanges(of: [model.updater.availableRelease?.version.description, model.updater.installing != nil,
                                model.updater.installedElsewhere?.description] as [AnyHashable])
        if !model.pending.isEmpty {
            ApprovalQueue(model: model).padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 4).neverAnimated()
        }
        VStack(alignment: .leading, spacing: 0) { status }
            .animatesChanges(of: [
                model.attention.map(\.id), model.accounts.map { model.link(of: $0.id).state }, model.accounts.map { model.link(of: $0.id).qr != nil }, model.unreadChats, model.activity.first?.id,
            ] as [AnyHashable])
    }

    @ViewBuilder private var update: some View {
        if let (release, progress) = model.updater.installing {
            Row(
                systemImage: "arrow.down.circle.fill", iconColor: .accentColor,
                title: "Updating to version \(release.version.description)", detail: progress.step)
            {
                ProgressView(value: progress.fraction).frame(width: 110)
                    .accessibilityLabel("Update progress")
            }
        } else if let version = model.updater.installedElsewhere {
            Row(
                systemImage: "arrow.clockwise.circle.fill", iconColor: .accentColor,
                title: "Version \(version.description) is installed",
                detail: "Another account on this Mac updated Telegram MCP. Relaunch to use it.")
            {
                Button("Relaunch") { model.updater.relaunchIntoInstalledVersion() }.glassButton(prominent: true).controlSize(.small)
            }
        } else if let release = model.updater.availableRelease {
            Row(
                systemImage: "arrow.down.circle.fill", iconColor: .accentColor,
                title: "Version \(release.version.description) is available",
                detail: model.updater.installBlocker
                    ?? (model.updater.needsAdministrator
                        ? "Asks for an administrator's password, then relaunches."
                        : "Installs and relaunches in a few seconds."))
            {
                if model.updater.installBlocker == nil {
                    Button("Update") { Task { await model.updater.install(release) } }.glassButton(prominent: true).controlSize(.small)
                } else {
                    Link("Download", destination: release.pageURL).controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        if !model.attention.isEmpty {
            SectionHeader("Needs attention")
            ForEach(model.attention) { item in
                Row(systemImage: item.icon, iconColor: .orange, title: item.title, detail: item.detail) {
                    Button(item.action) { model.perform(item) }.glassButton().controlSize(.small)
                }
            }
        }
        ForEach(model.accounts) { account in LinkRows(model: model, account: account) }
        // Once the first number works, a quiet way to add the next.
        if model.accounts.allSatisfy({ model.link(of: $0.id).isLinked }) {
            HStack {
                Button { model.addAccount() } label: {
                    Label("Add another account…", systemImage: "plus").font(.caption).foregroundStyle(.secondary)
                        .padding(.vertical, 4).contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                Spacer()
                if model.accounts.count > 1 {
                    Button("Open Telegram") { model.openTelegram() }.glassButton().controlSize(.small)
                        .help("Opens Telegram on the account it last showed")
                }
            }
            .padding(.horizontal, 16)
        }
        SectionHeader("Activity")
        if model.activity.isEmpty {
            Text("No requests yet. Ask Claude about your chats.").font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.vertical, 6)
        } else {
            ForEach(model.activity.prefix(20)) { entry in ActivityRow(entry: entry).padding(.horizontal, 16) }
        }
    }
}

struct ClaudeTab: View {
    @Bindable var model: AgentModel

    var body: some View {
        SectionHeader("Connections")
        ClaudeRows(model: model)
        if let message = model.clientMessage {
            Text(message).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.bottom, 4)
        }
        SectionDivider()
        HStack {
            SectionHeader("Skills")
            Spacer()
            Picker("Skills for", selection: $model.skillTarget) {
                Text("Claude Code").tag(SkillTarget.claudeCode)
                Text("Claude app").tag(SkillTarget.claudeApp)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .padding(.trailing, 16)
            .padding(.top, 8)
        }
        Text(model.skillTarget.explanation).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.bottom, 4)
        ForEach(SkillCatalog.all) { skill in SkillRow(model: model, skill: skill) }
        if let message = model.skillsMessage {
            Text(message).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.vertical, 6)
        }
    }
}

/// The Claude tab's footer: act on the selected skills.
struct SkillActions: View {
    @Bindable var model: AgentModel

    var body: some View {
        Text(model.selectedSkills.isEmpty
            ? "\(model.installedSkillCount) of \(SkillCatalog.all.count) in Claude Code · tick skills to add or remove"
            : "\(model.selectedSkills.count) selected")
            .font(.caption).foregroundStyle(.secondary)
        Spacer()
        // No selection, nothing to act on: no disabled "Add 0".
        if model.selectedSkills.isEmpty {
            EmptyView()
        } else if model.skillTarget == .claudeCode {
            if model.selectedSkills.contains(where: { [.installed, .updateAvailable].contains(model.skillStates[$0]) }) {
                Button("Remove") { model.uninstallSelectedSkills() }
            }
            Button("Add \(model.selectedSkills.count)") { model.installSelectedSkills() }
                .glassButton(prominent: true)
                .disabled(model.selectedSkills.isEmpty)
        } else {
            Button("Export \(model.selectedSkills.count)…") { model.exportSkillsForClaudeApp() }
                .glassButton(prominent: true)
                .disabled(model.selectedSkills.isEmpty)
        }
    }
}

struct SettingsTab: View {
    @Bindable var model: AgentModel

    var body: some View {
        SectionHeader("Sending")
        SettingRow("When Claude sends") {
            Picker("When Claude sends", selection: $model.settings.sendPolicy) {
                Text("Ask me first").tag(SendPolicy.confirm)
                Text("Send right away").tag(SendPolicy.allow)
                Text("Never").tag(SendPolicy.never)
            }
            .labelsHidden()
            .fixedSize()
        }
        SettingRow("Let Claude change chats", detail: "Reactions, edits, deletions, read marks, chat and group changes, and lookups on Telegram.") {
            Toggle("", isOn: $model.settings.allowChanges).labelsHidden()
        }
        SectionDivider()
        // The switches worth reaching from the menu bar; login, icon and updates live in More settings… only.
        SectionHeader("Remote")
        RemoteRow(model: model)
        Text("Version \(model.updater.currentVersion?.description ?? TelegramMCPVersion.current)\(model.updaterLine)")
            .font(.caption).foregroundStyle(.tertiary)
            .padding(.horizontal, 16).padding(.top, 8)
        .onChange(of: model.settings) { model.save() }
    }
}

struct SettingRow<Control: View>: View {
    let title: String
    /// What the setting covers, when the title cannot say it all.
    var detail: String?
    @ViewBuilder var control: Control

    init(_ title: String, detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            control.toggleStyle(.switch).controlSize(.small)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 34)
    }
}

struct ClaudeRows: View {
    @Bindable var model: AgentModel

    var body: some View {
        if model.settings.remoteAccess || !model.remote.apps.isEmpty {
            RemoteClaudeRow(model: model)
        }
        // With claude.ai connected, the Claude apps signed in to the same account have Telegram already: a local setup
        // is an option, not a step left to do.
        let remote = model.usesClaudeAI
        let code = model.clientStatus[.claudeCode] ?? .notInstalled
        Row(systemImage: "terminal", title: "Claude Code", detail: model.claudeCodeDetail) {
            switch code {
            case .installed:
                // Skills are added in the Skills list below, for either app: the row only says the server is there.
                Checkmark().contextMenu { Button("Remove from Claude Code") { model.uninstall(from: .claudeCode) } }
            case .clientMissing:
                Text("Not installed").font(.caption).foregroundStyle(.tertiary)
            case .notInstalled, .otherCommand:
                if remote {
                    Button("Add locally") { model.connectClaudeCode() }.buttonStyle(.borderless).controlSize(.small).foregroundStyle(.secondary)
                } else {
                    Button("Connect") { model.connectClaudeCode() }.glassButton(prominent: true).controlSize(.small)
                }
            }
        }
        let app = model.clientStatus[.claudeDesktop] ?? .notInstalled
        Row(systemImage: "macwindow", title: "Claude app", detail: model.claudeAppDetail) {
            switch app {
            case .installed:
                if model.claudeAppNeedsRestart {
                    Button("Restart Claude") { model.restartClaudeApp() }.glassButton(prominent: true).controlSize(.small)
                } else {
                    Checkmark().contextMenu { Button("Remove from the Claude app") { model.uninstall(from: .claudeDesktop) } }
                }
            case .clientMissing:
                Text("Not installed").font(.caption).foregroundStyle(.tertiary)
            case .notInstalled where model.claudeAppNeedsRestart, .otherCommand where model.claudeAppNeedsRestart:
                // Removed while the app runs: it keeps the server until it restarts.
                Button("Restart Claude") { model.restartClaudeApp() }.glassButton(prominent: true).controlSize(.small)
            case .notInstalled, .otherCommand:
                if remote {
                    Button("Add locally") { model.install(in: .claudeDesktop) }.buttonStyle(.borderless).controlSize(.small).foregroundStyle(.secondary)
                } else {
                    Button("Connect") { model.install(in: .claudeDesktop) }.glassButton(prominent: true).controlSize(.small)
                }
            }
        }
    }
}

/// claude.ai and the Claude apps, through the remote server: connected (with how many apps and when one last came),
/// ready for its first connection, or what stops it.
struct RemoteClaudeRow: View {
    @Bindable var model: AgentModel
    @State private var copied = false

    var body: some View {
        let remote = model.remote
        let address = RemoteServer.Address(model.settings.remoteAddress)
        Row(systemImage: "globe", iconColor: model.usesClaudeAI ? .accentColor : .secondary, title: "claude.ai", detail: detail) {
            if case .failed = remote.status {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Problem")
            } else if model.usesClaudeAI {
                Checkmark()
            } else if case .running = remote.status, let address {
                Button(copied ? "Copied" : "Copy URL") {
                    model.copy(address.resource)
                    copied = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        copied = false
                    }
                }
                .glassButton(prominent: true).controlSize(.small)
                .help("The connector URL, for claude.ai › Settings › Connectors › Add custom connector")
            } else {
                Button("Set up…") { model.openSettings?() }.buttonStyle(.link).controlSize(.small)
            }
        }
    }

    private var detail: String {
        let remote = model.remote
        switch remote.status {
        case .off: return "Remote access is off"
        case .needsAddress: return "Enter the public address in More settings…"
        case .starting: return "Starting…"
        case .failed(let message): return message
        case .running:
            guard !remote.apps.isEmpty else { return "Ready · add the connector URL in claude.ai" }
            let count = remote.apps.count == 1 ? "1 app" : "\(remote.apps.count) apps"
            guard let last = remote.apps.compactMap(\.lastUsed).max() else { return "Connected · \(count)" }
            return "Connected · \(count) · used \(last.formatted(.relative(presentation: .named)))"
        }
    }
}

struct ActivityRow: View {
    let entry: ActivityEntry
    @State private var expanded = false

    private struct Unused: Error {}
    /// "Send a message" for send_message: the tools' own titles, read once.
    private static let titles: [String: String] = Dictionary(
        TelegramToolbox(storeProvider: { _ in throw Unused() }, activity: nil).definitions.map { ($0.tool.name, $0.tool.title ?? $0.tool.name) },
        uniquingKeysWith: { first, _ in first })

    /// Names for the tools whose title does not fit the column; the full title stays in the tooltip.
    private static let shortTitles: [String: String] = [
        "extract_text": "Read a voice note or file", "get_profile": "Read a profile", "update_group": "Change a group",
        "update_group_members": "Change members", "join_group": "Join a group", "awaiting_reply": "Awaiting reply",
        "group_invite_link": "Group link", "update_chat": "Change a chat", "needs_response": "Needs a response",
        "pin_message": "Pin a message",
    ]

    private var title: String { Self.titles[entry.tool] ?? entry.tool.replacingOccurrences(of: "_", with: " ") }

    /// A shape as well as a colour, so the state reads without telling green from teal. Orange stays for what needs the user.
    private var status: (symbol: String, color: Color, label: String) {
        if entry.running == true { return ("circle.dotted", .secondary, "Running") }
        if !entry.ok { return ("xmark.circle.fill", .red, "Failed") }
        return entry.isWrite ? ("diamond.fill", .teal, "Sent or changed") : ("circle.fill", .green, "Read")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: status.symbol).font(.system(size: 8, weight: .bold)).foregroundStyle(status.color)
                .frame(width: 10).accessibilityLabel(status.label)
            // Words, not the identifier, short enough for the column.
            Text(Self.shortTitles[entry.tool] ?? title).font(.caption).lineLimit(1)
                .frame(width: 140, alignment: .leading)
            // A failure is the one summary worth a second line, and all of it on a click.
            Text(entry.summary).font(.caption).foregroundStyle(entry.ok ? .secondary : .primary)
                .lineLimit(entry.ok ? 1 : (expanded ? nil : 2))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            // A failed row opens: say so with the usual sign.
            if !entry.ok {
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 4)
            // The time alone reads as today: older entries show their day.
            Text(entry.date, format: Calendar.current.isDateInToday(entry.date) ? .dateTime.hour().minute() : .dateTime.day().month(.abbreviated))
                .font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
        .frame(minHeight: 22)
        .contentShape(Rectangle())
        .onTapGesture { if !entry.ok { expanded.toggle() } }
        .accessibilityAddTraits(entry.ok ? [] : .isButton)
        .accessibilityHint(entry.ok ? "" : "Shows the whole error")
        .help("\(title)\n\(entry.summary)\n\(entry.client ?? "unknown client") · \(entry.milliseconds) ms\(entry.ok ? "" : " · failed")")
    }
}

/// An address kept left to right inside right-to-left text, so `name@example.com` never reads `example.com@name`.
func isolatedLTR(_ text: String) -> String { "\u{2066}\(text)\u{2069}" }

// MARK: Approval

/// Several waiting messages: one shown in full with a pager, the others as one-line rows.
struct ApprovalQueue: View {
    @Bindable var model: AgentModel

    var focused: ApprovalRequest? {
        model.pending.first { $0.id == model.focusedApproval } ?? model.pending.first
    }

    var body: some View {
        if let focused {
            let index = model.pending.firstIndex { $0.id == focused.id } ?? 0
            VStack(alignment: .leading, spacing: 6) {
                ApprovalBlock(request: focused, position: model.pending.count > 1 ? (index, model.pending.count) : nil) { step in
                    let next = (index + step + model.pending.count) % model.pending.count
                    model.focusedApproval = model.pending[next].id
                } decide: { approve in
                    model.decide(focused, approve: approve)
                }
                let others = model.pending.filter { $0.id != focused.id }
                ForEach(others.prefix(Self.visibleOthers)) { other in
                    Button {
                        model.focusedApproval = other.id
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: other.wording.symbol).foregroundStyle(other.wording.tint).frame(width: 16)
                            Text(other.subject.isEmpty ? other.bodyPreview : other.subject).lineLimit(1)
                            Spacer(minLength: 6)
                            // Addresses on one domain differ at the start and the end: cut the middle.
                            Text(other.to.first.map(isolatedLTR) ?? (other.action == .change ? "change" : "")).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        }
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableButtonStyle())
                }
                if others.count > Self.visibleOthers {
                    Text("\(others.count - Self.visibleOthers) more waiting · the arrows above go through all of them")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                }
            }
        }
    }

    /// Keeps the panel and the approval window to a height that fits any screen, however many requests wait.
    static let visibleOthers = 5
}

struct ApprovalBlock: View {
    let request: ApprovalRequest
    @Environment(\.colorSchemeContrast) private var contrast
    /// (index, count) when several requests wait; shows the pager.
    var position: (Int, Int)?
    var page: (Int) -> Void = { _ in }
    let decide: (Bool) -> Void
    /// The lists (To, Cc, Bcc, Files) shown in full.
    @State private var expanded: Set<String> = []

    init(request: ApprovalRequest, position: (Int, Int)? = nil, page: @escaping (Int) -> Void = { _ in }, decide: @escaping (Bool) -> Void) {
        self.request = request
        self.position = position
        self.page = page
        self.decide = decide
    }

    var wording: ApprovalRequest.Wording { request.wording }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(wording.question.uppercased()).font(.caption2.weight(.bold)).tracking(0.5).foregroundStyle(wording.tint)
                if let (index, count) = position {
                    HStack(spacing: 2) {
                        Button { page(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Previous request")
                        Text("\(index + 1) of \(count)").font(.caption2.monospacedDigit())
                        Button { page(1) } label: { Image(systemName: "chevron.right") }.accessibilityLabel("Next request")
                    }
                    .buttonStyle(.borderless)
                    .focusable(false)  // keyboard focus belongs to Send / Don't Send
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                let origin = [request.client, request.tool.replacingOccurrences(of: "_", with: " ")].compactMap { $0 }.joined(separator: " · ")
                Text(origin).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(origin)
            }
            // In full: the subject is part of what is approved.
            if !request.subject.isEmpty { Text(request.subject).font(.headline).fixedSize(horizontal: false, vertical: true) }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
                // With several numbers linked, which one sends is part of what is approved.
                listRow("From", request.from.map { [isolatedLTR($0)] } ?? [])
                listRow(wording.toLabel, request.to.map(isolatedLTR))
                listRow("Cc", request.cc.map(isolatedLTR))
                listRow("Bcc", request.bcc.map(isolatedLTR))
                listRow("Files", request.attachments)
            }
            .font(.caption)
            Divider()
            // The whole preview the server sent (it keeps 600 characters); long ones scroll inside the block.
            ScrollView {
                Text(request.bodyPreview).font(.callout).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
            if request.bodyPreview.hasSuffix("…") {
                Text("Preview: the first 600 characters of the message.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if wording.irreversible {
                // Says why Return does not approve: this one takes a click.
                Label("Can't be undone. Click to confirm.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                if wording.irreversible {
                    // Return keeps; approving is a deliberate click.
                    Button(wording.no, role: .cancel) { decide(false) }.glassButton().keyboardShortcut(.defaultAction)
                    Button(wording.yes, role: .destructive) { decide(true) }.glassButton(destructive: true)
                } else {
                    Button(wording.no, role: .cancel) { decide(false) }.glassButton()
                    Button(wording.yes) { decide(true) }.glassButton(prominent: true).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(wording.tint.opacity(contrast == .increased ? 0.18 : 0.12)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(wording.tint.opacity(contrast == .increased ? 0.9 : 0.35),
                                                                 lineWidth: contrast == .increased ? 1.5 : 1))
        .onChange(of: request.id) { expanded = [] }
    }

    /// A list never cut silently: its count, the first three, and the rest one click away.
    @ViewBuilder
    private func listRow(_ label: String, _ values: [String]) -> some View {
        if !values.isEmpty {
            let shown = 3
            let open = expanded.contains(label)
            GridRow(alignment: .firstTextBaseline) {
                Text(values.count > 1 ? "\(label) (\(values.count))" : label).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text((open ? values : Array(values.prefix(shown))).joined(separator: ", "))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if values.count > shown {
                        Button(open ? "Show fewer" : "and \(values.count - shown) more") {
                            if open { expanded.remove(label) } else { expanded.insert(label) }
                        }
                        .buttonStyle(.link)
                        .focusable(false)  // keyboard focus belongs to Send / Don't Send
                    }
                }
            }
        }
    }
}

struct ApprovalWindow: View {
    @Bindable var model: AgentModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.pending.isEmpty {
                Text("Nothing is waiting for approval.").foregroundStyle(.secondary)
            }
            if !model.pending.isEmpty { ApprovalQueue(model: model) }
            Text("Nothing is sent without your OK. Requests cancel after \(Int(model.settings.approvalTimeout)) seconds.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .padding(.top, 4)
        .frame(width: 460)
    }
}

// MARK: Skills

struct SkillRow: View {
    @Bindable var model: AgentModel
    let skill: TelegramSkill

    var state: SkillInstaller.State { model.skillStates[skill.name] ?? .notInstalled }

    var badge: (String, Color) {
        switch state {
        case .installed: ("Installed", .green)
        case .updateAvailable: ("Update", .orange)
        case .foreign: ("Name taken", .secondary)
        case .notInstalled: ("Not added", .secondary)
        }
    }

    var body: some View {
        Toggle(isOn: Binding(
            get: { model.selectedSkills.contains(skill.name) },
            set: { selected in
                if selected { model.selectedSkills.insert(skill.name) } else { model.selectedSkills.remove(skill.name) }
            }))
        {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    SlashCommand(name: skill.name)
                    Text(skill.summary).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Text(badge.0).font(.caption).foregroundStyle(badge.1)
            }
        }
        .toggleStyle(.checkbox)
        .disabled(state == .foreign)
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }
}

/// `/telegram-catch-up`: how to run a skill in Claude Code. Click copies it.
struct SlashCommand: View {
    let name: String
    @State private var copied = false
    @State private var reset: Task<Void, Never>?

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("/\(name)", forType: .string)
            copied = true
            // A second click restarts the wait instead of being cut short by the first one.
            reset?.cancel()
            reset = Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if !Task.isCancelled { copied = false }
            }
        } label: {
            Text(copied ? "Copied /\(name)" : "/\(name)")
                .font(.callout.monospaced())
                .foregroundStyle(copied ? Color.green : Color.primary)
                .contentTransition(.opacity)
        }
        .buttonStyle(.borderless)
        .animatesChanges(of: copied)
        .help("Type /\(name) in Claude Code to run this skill. Click to copy.")
    }
}

// MARK: Settings

struct SettingsView: View {
    @Bindable var model: AgentModel
    @State private var erasing: Account?
    @State private var unlinking: Account?
    /// One tab per subject, so no tab needs scrolling to find a setting.
    enum Tab: String, CaseIterable, Identifiable {
        case app = "App"
        case numbers = "Accounts"
        case claude = "Claude"
        case sending = "Sending"
        case remote = "Remote"

        var id: String { rawValue }
    }
    @State var tab: Tab = .app

    var body: some View {
        VStack(spacing: 0) {
            // The same bar as the panel's, so the window reads as part of the same app.
            SegmentBar(items: Tab.allCases, selected: tab, select: { tab = $0 }) { Text($0.rawValue) }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 2)
            Form {
                switch tab {
                case .app: appSections
                case .numbers: numbersSections
                case .claude: claudeSections
                case .sending: sendingSections
                case .remote: RemoteSection(model: model)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 560, height: 520, alignment: .top)
        .onChange(of: model.settings) { model.save() }
    }

    /// Login item and updates.
    @ViewBuilder private var appSections: some View {
        Section("App") {
            Toggle("Open at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
            if let group = model.menuBarGroup {
                Toggle("Share one icon with other MP Consulting apps", isOn: Binding(get: { group.isEnabled }, set: { group.isEnabled = $0 }))
            }
        }
        Section("Updates") {
            Toggle("Check for updates every day", isOn: $model.settings.checkForUpdates)
                .disabled(!model.updater.isEnabled)
            Toggle("Update installed Claude skills with the app", isOn: $model.settings.updateInstalledSkills)
            HStack {
                Text("Version \(model.updater.currentVersion?.description ?? TelegramMCPVersion.current)")
                Spacer()
                switch model.updater.state {
                case .checking: ProgressView().controlSize(.small)
                case .upToDate: Text("Up to date").foregroundStyle(.secondary)
                case .available(let release): Text("\(release.version.description) available").foregroundStyle(.tint)
                case .installing(_, let progress):
                    ProgressView(value: progress.fraction).frame(width: 120).help(progress.step)
                case .installedElsewhere(let version):
                    Button("Relaunch to Use \(version.description)") { model.updater.relaunchIntoInstalledVersion() }
                case .failed(let message): Text(message).foregroundStyle(.red).lineLimit(2)
                case .idle: EmptyView()
                }
                Button("Check Now") { Task { await model.updater.check() } }.disabled(!model.updater.isEnabled)
            }
            if !model.updater.isEnabled {
                Text("Updates are available in builds signed by the developer (from GitHub Releases).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// The linked numbers and what is kept on this Mac.
    @ViewBuilder private var numbersSections: some View {
        Section(model.accounts.count > 1 ? "Accounts" : "Account") {
            ForEach(model.accounts) { account in
                let link = model.link(of: account.id)
                LabeledContent {
                    HStack {
                        Text(link.number ?? "Not signed in").foregroundStyle(.secondary)
                        if !link.isLinked { Button("Sign In…") { model.startLinking(account.id) } }
                        // The ways out sit one step away, and each asks first.
                        Menu {
                            if link.isLinked { Button("Sign Out…") { unlinking = account } }
                            Button(account.id == Accounts.defaultID ? "Unlink and Erase Chats…" : "Remove This Account…", role: .destructive) {
                                erasing = account
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("More for \(account.label)").help("Unlink or remove \(account.label)")
                    }
                } label: {
                    AccountLabelField(label: account.label) { model.rename(account.id, to: $0) }
                }
            }
            Button("Add Another Account…") { model.addAccount() }
                .confirmationDialog(
                    "Unlink \(unlinking?.label ?? "")?", isPresented: Binding(get: { unlinking != nil }, set: { if !$0 { unlinking = nil } }),
                    presenting: unlinking
                ) { account in
                    Button("Unlink") { model.unlink(account.id, erase: false) }
                } message: { _ in
                    Text("New messages stop arriving here. The chats already on this Mac stay; signing in again needs your phone.")
                }
            LabeledContent("Stored on this Mac") { Text(model.storedLine).foregroundStyle(.secondary) }
            // One dialog for the section (on the rows it would be installed once per number).
                .confirmationDialog(
                "Erase the chats of \(erasing?.label ?? "") stored on this Mac?", isPresented: Binding(get: { erasing != nil }, set: { if !$0 { erasing = nil } }),
                presenting: erasing
            ) { account in
                Button(account.id == Accounts.defaultID ? "Unlink and Erase" : "Unlink and Remove", role: .destructive) {
                    if account.id == Accounts.defaultID { model.unlink(account.id, erase: true) } else { model.removeAccount(account.id) }
                }
            } message: { _ in
                Text("This Mac leaves that account's devices and its copy of the chats is deleted. Telegram keeps everything.")
            }
            Text("Chats are stored on this Mac only, readable by your account. Telegram allows other apps with their own API id, but it can restrict accounts that look automated.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// How Claude Code and the Claude app reach the server.
    @ViewBuilder private var claudeSections: some View {
        Section("Claude") {
            ClaudeRows(model: model)
            LabeledContent("Server") { Text(model.serverPath).font(.caption.monospaced()).textSelection(.enabled) }
            HStack {
                Button("Copy Claude Code command") { model.copy(model.claudeCodeCommand) }
                Button("Copy Claude app config") { model.copy(model.desktopConfig) }
            }
        }
    }

    /// What Claude may send and change, and which folders files go to and come from.
    @ViewBuilder private var sendingSections: some View {
        Section("Sending") {
            Picker("When Claude sends", selection: $model.settings.sendPolicy) {
                Text("Ask me first").tag(SendPolicy.confirm)
                Text("Send right away").tag(SendPolicy.allow)
                Text("Never send").tag(SendPolicy.never)
            }
            Stepper("Wait up to \(Int(model.settings.approvalTimeout)) s for my answer", value: $model.settings.approvalTimeout, in: 30...600, step: 30)
            Toggle(isOn: $model.settings.allowChanges) {
                Text("Let Claude change chats")
                Text("Reactions, edits, deletions, read marks, chat and group changes, and lookups on Telegram.")
            }
            Toggle(isOn: $model.settings.showTyping) {
                Text("Show “typing…” before a message goes out")
                // What it costs is said here, not in a tooltip: it changes what other people see of you.
                Text("The chat sees you typing for a few seconds, and you show as online meanwhile.")
            }
        }
        Section {
            FolderList(title: "Claude saves files into", folders: $model.settings.writeDirectories)
            FolderList(title: "Claude sends files from", folders: $model.settings.attachDirectories)
        } header: {
            Text("Files")
        } footer: {
            Text("Keys, passwords, settings and mail stay out of reach either way.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// A list of folders: each one with its remove button, and Add Folder… to pick another. Empty means any folder.
struct FolderList: View {
    let title: String
    @Binding var folders: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Button("Add Folder…", action: add)
            }
            if folders.isEmpty {
                Text("Any folder").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(folders, id: \.self) { folder in
                HStack(spacing: 6) {
                    Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(verbatim: (folder as NSString).abbreviatingWithTildeInPath).font(.callout)
                        .lineLimit(1).truncationMode(.middle).help(folder)
                    Spacer()
                    Button { folders.removeAll { $0 == folder } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove \((folder as NSString).lastPathComponent)")
                }
            }
        }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !folders.contains(url.path) { folders.append(url.path) }
    }
}

// MARK: Link to the phone

/// The link's state as rows: the code to scan, the account once connected, unread chats.
/// An account's name, editable in place: it looks like a field, and saves on Return or when focus leaves.
struct AccountLabelField: View {
    let label: String
    let save: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $text, prompt: Text("Name, such as Work"))
            .textFieldStyle(.roundedBorder).labelsHidden().frame(width: 130)
            .focused($focused)
            .accessibilityLabel("Name of this number")
            .onAppear { text = label }
            .onChange(of: label) { _, new in if !focused { text = new } }
            .onSubmit(commit)
            .onChange(of: focused) { _, now in if !now { commit() } }
    }

    private func commit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty name would leave a row nobody can tell apart: keep the old one.
        if trimmed.isEmpty { text = label } else if trimmed != label { save(trimmed) }
    }
}

struct LinkRows: View {
    @Bindable var model: AgentModel
    let account: Account

    private var link: LinkStatus { model.link(of: account.id) }
    private var unreadDetail: String {
        let unread = model.unreadByAccount[account.id] ?? 0
        return unread == 0 ? "No unread chats" : (unread == 1 ? "1 unread chat" : "\(unread) unread chats")
    }
    private var identity: (name: String, handle: String?) { model.identity(account.id) }
    /// "Work: " before a title when several numbers are linked.
    private var prefix: String { model.tag(account).isEmpty ? "" : model.tag(account) + ": " }

    var body: some View {
        switch link.state {
        case "pairing":
            if let code = link.qr {
                VStack(alignment: .center, spacing: 10) {
                    // The code changes every 20 s: it must swap in place, never fade (a half-drawn code does not scan).
                QRCodeView(text: code).frame(width: 232, height: 232).neverAnimated()
                        .accessibilityLabel("Code to scan with Telegram on your phone")
                    Text("\(prefix)On your phone: Telegram › Settings › Devices › Link Desktop Device, then scan this code.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    // A number added here is named here, while the phone is in the other hand.
                    if account.id != Accounts.defaultID {
                        HStack(spacing: 8) {
                            Text("Call it").font(.caption).foregroundStyle(.secondary)
                            AccountLabelField(label: account.label) { model.rename(account.id, to: $0) }
                            Button("Cancel") { model.removeAccount(account.id) }.buttonStyle(.link).controlSize(.small)
                                .help("Forgets this number: nothing was linked yet")
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24).padding(.vertical, 12)
                PhoneSignInRow(model: model, account: account)
            } else {
                Row(systemImage: "qrcode", title: prefix + "Getting a code from Telegram…", detail: "This takes a few seconds.") {
                    ProgressView().controlSize(.small)
                }
            }
        case "code":
            CodeEntryRow(
                title: prefix + "Enter the code Telegram sent", detail: Self.codeDetail(link.codeSentBy), prompt: "12345", secure: false,
                action: "Sign In") { model.enterCode($0, account.id) }
        case "password":
            CodeEntryRow(
                title: prefix + "Enter your cloud password",
                detail: "Two-step verification is on for this account." + (link.passwordHint.map { " Hint: \($0)" } ?? ""), prompt: "Password", secure: true,
                action: "Sign In") { model.enterPassword($0, account.id) }
        case "connecting":
            Row(systemImage: "iphone.radiowaves.left.and.right", title: prefix + "Connecting to Telegram…", detail: link.detail ?? link.number ?? "") {
                ProgressView().controlSize(.small)
            }
        case "connected":
            Row(
                systemImage: "checkmark.message", iconColor: .green, title: prefix + "Signed in as \(identity.name)",
                detail: [identity.handle, unreadDetail].compactMap { $0 }.joined(separator: " · "))
            {
                // Telegram shows the account it is on and has no way to be told another: with several numbers a
                // button on each row would promise the wrong one, so one button sits below the rows instead.
                if model.accounts.count == 1 { Button("Open Telegram") { model.openTelegram() }.glassButton().controlSize(.small) }
            }
        case "unlinked" where link.needsAPI || TelegramAPI.load() == nil:
            APIKeyRows(model: model, account: account)
        case "unlinked":
            Row(
                systemImage: "qrcode.viewfinder", iconColor: .accentColor, title: prefix + "Sign in to Telegram",
                // After a code ran out, say so: otherwise it just vanished.
                detail: link.detail.map { $0 + " Ask for a new one when your phone is at hand." }
                    ?? "Scan a code with Telegram on your phone, as for Telegram Desktop. Your chats are then copied to this Mac.")
            {
                Button(link.detail == nil ? "Sign In…" : "New Code") { model.startLinking(account.id) }.glassButton(prominent: true).controlSize(.small)
            }
            PhoneSignInRow(model: model, account: account)
        default:
            // The connection is down (the attention row says why): still show which number this is.
            if model.knownNumber(account.id) != nil {
                Row(systemImage: "message", title: prefix + "Signed in as \(identity.name)", detail: "Not connected: new messages are waiting.") { EmptyView() }
            }
        }
    }
}

extension LinkRows {
    static func codeDetail(_ by: String?) -> String {
        switch by {
        case "app": "It is in your Telegram app on another device, in the chat with Telegram."
        case "sms": "It came by SMS."
        case "call": "Telegram is calling with it."
        case "flash_call", "missed_call": "Telegram calls: the code is the end of the calling number."
        case "email": "It came by email."
        case "fragment": "It is on fragment.com."
        default: "Telegram sent it to your account."
        }
    }
}

/// Signing in with the phone number instead of the code: for a Mac whose camera-less owner has no second device at hand.
struct PhoneSignInRow: View {
    @Bindable var model: AgentModel
    let account: Account
    @State private var phone = ""
    @State private var open = false

    var body: some View {
        if open {
            HStack(spacing: 8) {
                TextField("Phone number", text: $phone, prompt: Text("+351 912 345 678"))
                    .textFieldStyle(.roundedBorder).labelsHidden()
                    .accessibilityLabel("Phone number, with its country code")
                    .onSubmit { model.signIn(phone: phone, account.id) }
                Button("Send Code") { model.signIn(phone: phone, account.id) }.glassButton(prominent: true).controlSize(.small)
                    .disabled(phone.filter(\.isNumber).count < 6)
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
        } else {
            Button("Use my phone number instead") { open = true }.buttonStyle(.link).controlSize(.small)
                .padding(.horizontal, 16).padding(.bottom, 6)
        }
    }
}

/// One field and a button: the sign-in code, or the cloud password.
struct CodeEntryRow: View {
    let title: String
    let detail: String
    let prompt: String
    let secure: Bool
    let action: String
    let submit: (String) -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Row(systemImage: secure ? "lock" : "number", iconColor: .accentColor, title: title, detail: detail) { EmptyView() }
            HStack(spacing: 8) {
                Group {
                    if secure { SecureField(prompt, text: $text) } else { TextField(prompt, text: $text) }
                }
                .textFieldStyle(.roundedBorder).labelsHidden().accessibilityLabel(title)
                .onSubmit { if !text.isEmpty { submit(text) } }
                Button(action) { submit(text) }.glassButton(prominent: true).controlSize(.small).disabled(text.isEmpty)
            }
            .padding(.horizontal, 16).padding(.bottom, 6)
        }
    }
}

/// The app's own API id and hash: Telegram asks every app for them (my.telegram.org › API development tools).
struct APIKeyRows: View {
    @Bindable var model: AgentModel
    let account: Account
    @State private var id = ""
    @State private var hash = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Row(
                systemImage: "key", iconColor: .accentColor, title: "Get an API id from Telegram",
                detail: "Telegram asks each app for its own: create one (any name) at my.telegram.org › API development tools, then paste its api_id and api_hash below.")
            {
                Link("Open", destination: URL(string: "https://my.telegram.org/apps")!).controlSize(.small)
            }
            HStack(spacing: 8) {
                TextField("api_id", text: $id, prompt: Text("api_id")).textFieldStyle(.roundedBorder).labelsHidden().frame(width: 90)
                    .accessibilityLabel("API id")
                SecureField("api_hash", text: $hash, prompt: Text("api_hash")).textFieldStyle(.roundedBorder).labelsHidden()
                    .accessibilityLabel("API hash")
                Button("Save") { model.saveAPI(id: id, hash: hash, then: account.id) }.glassButton(prominent: true).controlSize(.small)
                    .disabled(Int32(id) == nil || hash.count != 32)
            }
            .padding(.horizontal, 16).padding(.bottom, 6)
        }
    }
}

/// A QR code drawn as dark squares on white, with the quiet margin scanners need.
struct QRCodeView: View {
    let text: String

    var body: some View {
        let matrix = QRCode.matrix(text)
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            guard !matrix.isEmpty else { return }
            let quiet = 3.0
            let cell = min(size.width, size.height) / (Double(matrix.count) + quiet * 2)
            var path = Path()
            for (y, row) in matrix.enumerated() {
                for (x, dark) in row.enumerated() where dark {
                    path.addRect(CGRect(x: (Double(x) + quiet) * cell, y: (Double(y) + quiet) * cell, width: cell + 0.3, height: cell + 0.3))
                }
            }
            context.fill(path, with: .color(.black))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

extension ApprovalRequest {
    /// The question, the two answers, what the list of names is, and a symbol: by what is asked, so the button says what it does.
    struct Wording {
        var question: String
        var yes: String
        var no: String
        var toLabel = "To"
        var symbol = "message"
        /// Deletes for good: the card turns red and the approve button is a click, never Return, so the
        /// reflex of approving a hundred sends cannot wipe a chat.
        var irreversible = false

        var tint: Color { irreversible ? .red : .orange }
    }

    var wording: Wording {
        switch (action, tool) {
        case (.connect, _): Wording(question: "Connect to your Telegram?", yes: "Allow", no: "Deny", toLabel: "Returns to", symbol: "link")
        case (_, "delete_message"):
            // The two deletions reach different people: the question says which one this is.
            subject.hasPrefix("Delete a message for you")
                ? Wording(question: "Delete this message for you?", yes: "Delete for Me", no: "Don't Delete", toLabel: "Chat", symbol: "trash", irreversible: true)
                : Wording(question: "Delete this message for everyone?", yes: "Delete", no: "Don't Delete", symbol: "trash", irreversible: true)
        case (_, "create_group"): Wording(question: "Create this group?", yes: "Create", no: "Don't Create", toLabel: "With", symbol: "person.3")
        case (_, "update_group_members"):
            Wording(
                question: subject.hasPrefix("Change the admins") ? "Change this group's admins?" : "Change this group's members?", yes: "Change",
                no: "Don't Change", toLabel: "Group", symbol: "person.2.badge.gearshape")
        case (_, "rename_group"): Wording(question: "Rename this group?", yes: "Rename", no: "Don't Rename", toLabel: "Group", symbol: "pencil")
        case (_, "update_group"):
            Wording(question: "Change this group's settings?", yes: "Change", no: "Don't Change", toLabel: "Group", symbol: "gearshape")
        case (_, "join_group"): Wording(question: "Join this group?", yes: "Join", no: "Don't Join", toLabel: "Group", symbol: "person.badge.plus")
        case (_, "clear_chat"): Wording(question: "Empty this chat?", yes: "Empty", no: "Keep", toLabel: "Chat", symbol: "eraser", irreversible: true)
        case (_, "send_poll"): Wording(question: "Send this poll?", yes: "Send", no: "Don't Send", symbol: "chart.bar")
        case (_, "send_contact"): Wording(question: "Send this contact card?", yes: "Send", no: "Don't Send", symbol: "person.crop.rectangle")
        case (_, "delete_chat"): Wording(question: "Delete this chat?", yes: "Delete", no: "Keep", toLabel: "Chat", symbol: "trash", irreversible: true)
        case (_, "group_invite_link"):
            Wording(question: "Replace this group's link?", yes: "Replace", no: "Keep", toLabel: "Group", symbol: "link")
        case (_, "leave_group"):
            Wording(question: "Leave this group?", yes: "Leave", no: "Stay", toLabel: "Group", symbol: "rectangle.portrait.and.arrow.right")
        case (.send, _): Wording(question: "Send this message?", yes: "Send", no: "Don't Send")
        default: Wording(question: "Allow this change?", yes: "Go Ahead", no: "Don't", symbol: "slider.horizontal.3")
        }
    }
}
