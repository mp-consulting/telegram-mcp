import AppKit
import TelegramMCPKit
import TelegramStore
import SwiftUI

/// Where the Skills window adds skills.
enum SkillTarget: Hashable {
    case claudeCode
    case claudeApp

    var explanation: String {
        switch self {
        case .claudeCode: "Installs into ~/.claude/skills. New Claude Code sessions use them."
        case .claudeApp: "Saves one .zip per skill to upload in Claude › Settings › Capabilities › Skills."
        }
    }
}

/// Something the user has to fix, shown as a row only while it is wrong.
struct AttentionItem: Identifiable, Hashable {
    enum Fix: Hashable { case link(String), reconnect(String), openClaude, claudeTab, dismissError }
    var id: String
    var icon: String
    var title: String
    var detail: String
    var action: String
    var fix: Fix
}

extension AgentModel {
    static let claudeAppBundleID = "com.anthropic.claudefordesktop"

    // MARK: Header

    var headline: String {
        if !pending.isEmpty {
            return pending.count == 1 ? "1 request waiting for your OK" : "\(pending.count) requests waiting for your OK"
        }
        if !attention.isEmpty {
            // The dot on the Claude tab is one more thing: the header and the tabs count the same.
            let count = attention.count + (claudeNeedsAction ? 1 : 0)
            return count == 1 ? "1 thing needs attention" : "\(count) things need attention"
        }
        let states = links.values.map(\.state)
        if states.contains("pairing") { return "Waiting for your phone to scan the code" }
        if states.contains("code") { return "Waiting for the code Telegram sent" }
        if states.contains("password") { return "Waiting for your cloud password" }
        guard states.contains("connected") else {
            return states.contains("connecting") ? "Connecting to Telegram…" : "Not signed in to Telegram"
        }
        let linked = links.values.filter(\.isLinked).count
        var parts = [linked > 1 ? "\(linked) numbers connected" : "Connected"]
        if totalMessages > 0 { parts.append("\(totalMessages.formatted()) messages") }
        if let last = activity.first { parts.append("last call \(last.date.formatted(.relative(presentation: .named)))") }
        return parts.joined(separator: " · ")
    }

    var totalMessages: Int { links.values.reduce(0) { $0 + $1.messages } }
    var totalChats: Int { links.values.reduce(0) { $0 + $1.chats } }

    /// "Work" when several numbers are linked, so a row says whose it is; nothing with one.
    func tag(_ account: Account) -> String { accounts.count > 1 ? account.label : "" }

    var headlineColor: Color {
        if !pending.isEmpty || !attention.isEmpty { return .orange }
        return links.values.contains { $0.state == "connected" } ? .green : .secondary
    }

    /// The Telegram tab's footer: what is stored on this Mac.
    var footerLine: String {
        guard totalMessages > 0 else { return storedLine }
        return storedLine + " on this Mac"
    }

    /// What is stored, without where: the Accounts tab already says "Stored on this Mac".
    var storedLine: String {
        guard totalMessages > 0 else { return anyLinked ? "copying recent chats" : "nothing stored yet" }
        return "\(totalMessages.formatted()) messages in \(totalChats.formatted()) chats"
    }

    var updaterLine: String {
        switch updater.state {
        case .checking: " · checking…"
        case .upToDate: " · up to date"
        case .available(let release): " · \(release.version.description) available"
        case .installing(_, let progress): " · installing (\(Int(progress.fraction * 100))%)"
        case .installedElsewhere(let version): " · \(version.description) installed, relaunch to use it"
        case .failed(let message): " · \(message)"
        case .idle: ""
        }
    }

    /// claude.ai has connected through the remote server: the Claude apps on the same account reach Telegram that way.
    var usesClaudeAI: Bool { settings.remoteAccess && !remote.apps.isEmpty }

    /// A dot on the Claude tab: a client to connect or restart, or skills not added yet. With claude.ai connected,
    /// the local setups are optional and ask for nothing.
    var claudeNeedsAction: Bool {
        if case .failed = remote.status, settings.remoteAccess { return true }
        let code = clientStatus[.claudeCode] ?? .notInstalled
        let app = clientStatus[.claudeDesktop] ?? .notInstalled
        let local = !usesClaudeAI
        let codeTodo = local && (code == .notInstalled || { if case .otherCommand = code { true } else { false } }())
        let appTodo = (local && (app == .notInstalled || { if case .otherCommand = app { true } else { false } }())) || claudeAppNeedsRestart
        return codeTodo || appTodo || (code == .installed && installedSkillCount == 0)
    }

    // MARK: Needs attention

    var attention: [AttentionItem] {
        var items: [AttentionItem] = []
        // Something this app tried and could not do (an answer it could not record, the index, a setting).
        if let lastError {
            items.append(AttentionItem(
                id: "error", icon: "exclamationmark.triangle", title: "Something didn't work",
                detail: lastError, action: "Dismiss", fix: .dismissError))
        }
        for account in accounts {
            let status = link(of: account.id)
            let whose = tag(account).isEmpty ? "" : " (\(tag(account)))"
            switch status.state {
            case "refused":
                items.append(AttentionItem(
                    id: "refused-\(account.id)", icon: "iphone.slash", title: "Telegram signed this Mac out" + whose,
                    detail: status.detail ?? "This Mac was removed from the account's devices. Sign in again.", action: "Sign In…",
                    fix: .link(account.id)))
            case "daemon_not_running":
                items.append(AttentionItem(
                    id: "daemon-\(account.id)", icon: "bolt.horizontal.circle", title: "The Telegram connection isn't running" + whose,
                    detail: "New messages are not received until it starts.", action: "Start", fix: .reconnect(account.id)))
            default: break
            }
        }
        if isSetUpTwiceInClaudeApp {
            items.append(AttentionItem(
                id: "claude-twice", icon: "square.on.square", title: "Telegram is set up twice in Claude",
                detail: "Remove the Telegram extension in Claude › Settings › Extensions; this app's entry stays and updates with it.",
                action: "Open Claude", fix: .openClaude))
        }
        // A client that starts another server than this app's (the Claude extension, an old build) reports changes
        // that this version would not make.
        for (client, version) in ActivityEntry.clientsOnOlderServer(in: activity) {
            items.append(AttentionItem(
                id: "older-server-\(client)", icon: "clock.arrow.circlepath", title: "\(client) uses an older server",
                detail: "It ran \(version ?? "an earlier version"), not \(TelegramMCPVersion.current). Restart it, and check which server it starts.",
                action: "Show setup", fix: .claudeTab))
        }
        return items
    }

    func perform(_ item: AttentionItem) {
        switch item.fix {
        case .claudeTab: panelTab = .claude
        case .dismissError: lastError = nil
        case .link(let account): startLinking(account)
        case .reconnect(let account): reconnect(account)
        case .openClaude:
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.claudeAppBundleID) {
                NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
            }
        }
    }

    // MARK: Claude

    var installedSkillCount: Int {
        skillStates.values.filter { $0 == .installed || $0 == .updateAvailable }.count
    }

    var claudeCodeDetail: String {
        switch clientStatus[.claudeCode] ?? .notInstalled {
        case .installed:
            let skills = installedSkillCount
            return skills == 0 ? "Server connected · no skills yet" : "Server connected · \(skills) skill\(skills == 1 ? "" : "s")"
        case .otherCommand: return "Uses another Telegram server; connect to switch"
        case .notInstalled: return usesClaudeAI ? "Not needed: uses claude.ai" : "Adds the server and the skills"
        case .clientMissing: return "Claude Code isn't installed"
        }
    }

    var claudeAppDetail: String {
        switch clientStatus[.claudeDesktop] ?? .notInstalled {
        case .installed:
            return claudeAppNeedsRestart ? "Added. Restart Claude to load it." : "Server connected · for skills, pick Claude app below"
        case .otherCommand: return "Uses another Telegram server; connect to switch"
        case .notInstalled:
            if claudeAppNeedsRestart { return "Removed. Restart Claude to unload the local server." }
            return usesClaudeAI ? "Not needed: uses claude.ai" : "Adds the server; Claude needs a restart"
        case .clientMissing: return "The Claude app isn't installed"
        }
    }

    /// Our entry changed after the running Claude app read it: it only loads servers at launch. Asks the system
    /// and the disk, so `refreshClients` calls it and the views read the stored `claudeAppNeedsRestart`.
    func computeClaudeAppNeedsRestart() -> Bool {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.claudeAppBundleID).first,
              let launched = app.launchDate,
              let changed = clientInstaller.desktopEntryChanged
        else { return false }
        return changed > launched
    }

    /// Server and every skill in one click.
    func connectClaudeCode() {
        install(in: .claudeCode)
        if clientStatus[.claudeCode] == .installed { installAllSkills() }
    }

    func installAllSkills() {
        selectedSkills = Set(SkillCatalog.all.map(\.name))
        installSelectedSkills()
        clientMessage = skillsMessage
    }

    /// Quits the Claude app and opens it again once it has exited, so it loads the new server.
    func restartClaudeApp() {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.claudeAppBundleID).first else {
            return
        }
        let pid = app.processIdentifier
        let url = app.bundleURL ?? URL(filePath: "/Applications/Claude.app")
        app.terminate()
        clientMessage = "Restarting Claude…"
        Task { @MainActor [weak self] in
            for _ in 0..<100 where NSRunningApplication(processIdentifier: pid) != nil {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            let configuration = NSWorkspace.OpenConfiguration()
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            self?.clientMessage = "Claude restarted with Telegram. Its skills are added from Skills… › Claude app."
            self?.refreshClients()
        }
    }

    /// Zips the selected skills into ~/Downloads/Telegram MCP Skills and shows them in Finder.
    func exportSkillsForClaudeApp() {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads/Telegram MCP Skills")
        do {
            let zips = try SkillInstaller.exportZips(SkillCatalog.all.filter { selectedSkills.contains($0.name) }, to: folder)
            NSWorkspace.shared.activateFileViewerSelecting(zips)
            skillsMessage = "Saved \(zips.count) skill\(zips.count == 1 ? "" : "s") to Downloads › Telegram MCP Skills. In Claude, open Settings › Capabilities › Skills and upload each .zip."
        } catch {
            skillsMessage = "Could not export: \(error.localizedDescription)"
        }
    }
}
