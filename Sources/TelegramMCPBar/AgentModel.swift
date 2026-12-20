import AppKit
import Foundation
import TelegramMCPKit
import TelegramStore
import MPMenuBarKit
import Observation
import ServiceManagement
import UserNotifications

/// State and background work of the menu bar agent.
@MainActor
@Observable
final class AgentModel {
    var settings = Settings.load()
    var checks: [Doctor.Check] = []
    var activity: [ActivityEntry] = []
    var pending: [ApprovalRequest] = []
    /// What the daemon says about the link to the phone; refreshed every second or two.
    /// The linked numbers, and what each one's daemon says.
    var accounts: [Account] = Accounts.list()
    var links: [String: LinkStatus] = [:]
    /// Chats with unread messages, muted ones left out.
    var unreadChats = 0
    /// Unread, unmuted chats per account.
    var unreadByAccount: [String: Int] = [:]
    @ObservationIgnored private var lastDaemonLaunch = Date.distantPast
    @ObservationIgnored private var isAskingDaemon = false
    var lastError: String?
    var launchAtLogin = SMAppService.mainApp.status == .enabled
    var skillStates: [String: SkillInstaller.State] = [:]
    var selectedSkills = Set<String>()
    var skillsMessage: String?
    let skillInstaller = SkillInstaller()
    var clientStatus: [ClientInstaller.Client: ClientInstaller.Status] = [:]
    var clientMessage: String?
    let updater = Updater()
    var skillTarget: SkillTarget = .claudeCode
    var panelTab: PanelTab = .telegram
    /// Which waiting message the panel shows in full when several wait.
    var focusedApproval: UUID?

    let approvals = ApprovalCenter()
    let log = ActivityLog()
    /// The remote server for claude.ai, while Settings › Remote access is on.
    let remote = RemoteHost()
    @ObservationIgnored private var stores: [String: ChatStore] = [:]
    @ObservationIgnored private var activityStamp: ActivityLog.Stamp?
    @ObservationIgnored private var approvalsWatcher: DispatchSourceFileSystemObject?
    private var tasks: [Task<Void, Never>] = []
    private var notifiedApprovals = Set<UUID>()
    /// Set by the app delegate at launch; the Settings tab toggles grouping through it.
    @ObservationIgnored var menuBarGroup: MenuBarGroup?
    var openApprovalWindow: (() -> Void)?
    var closeApprovalWindow: (() -> Void)?
    /// Shows the settings window (a menu bar app has no menu to open it from).
    var openSettings: (() -> Void)?

    /// Path of the MCP server binary that ships in this app (its own bundle in Contents/Helpers). Fixed for the
    /// life of the process, so it is looked up once rather than on every render.
    let serverPath: String = {
        let helper = Bundle.main.bundleURL.appending(path: ClientInstaller.helperExecutable).path
        if FileManager.default.isExecutableFile(atPath: helper) { return helper }
        let besideExecutable = (CommandLine.arguments[0] as NSString).deletingLastPathComponent + "/telegram-mcp"
        return FileManager.default.isExecutableFile(atPath: besideExecutable) ? besideExecutable : "telegram-mcp"
    }()
    /// The Claude app read its config before this app changed it (see `refreshClients`).
    /// Settable for the staged snapshots.
    var claudeAppNeedsRestart = false
    /// Telegram is both this app's server and the Claude extension in the Claude app (see `refreshClients`).
    private(set) var isSetUpTwiceInClaudeApp = false
    @ObservationIgnored private var isRunningChecks = false

    var claudeCodeCommand: String { "claude mcp add telegram -- \"\(serverPath)\"" }

    var desktopConfig: String {
        """
        {
          "mcpServers": {
            "telegram": { "command": "\(serverPath)" }
          }
        }
        """
    }

    var hasProblem: Bool { checks.contains { $0.state == .failed } }

    var clientInstaller: ClientInstaller { ClientInstaller(serverPath: serverPath) }

    func start() {
        guard tasks.isEmpty else { return }
        requestNotificationPermission()
        // Clients set up before 0.6 start the server where it no longer is.
        let repointed = clientInstaller.repointFormerServerPath()
        if !repointed.isEmpty {
            clientMessage = "Updated the server's location for \(repointed.map(\.displayName).joined(separator: " and ")). "
                + "Restart it to use the new version."
        }
        refreshClients()
        updater.automaticChecks = { [weak self] in self?.settings.checkForUpdates ?? true }
        updater.start()
        refreshInstalledSkills()
        // New approval requests show up at once through the folder watcher; the loop keeps the heartbeat
        // (servers treat it as stale after 20 s) and catches anything the watcher missed.
        watchApprovals()
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                self?.approvals.beat()
                self?.refreshApprovals()
                if let self { self.remote.apply(self.settings, serverPath: self.serverPath) }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        })
        // Activity log and status checks: slower loop.
        tasks.append(Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                self.refreshActivity()
                if tick % 15 == 0 { await self.refreshChecks() }
                tick += 1
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        })
        // The link to the phone: often while a code is on screen, so a scan shows at once.
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshLink()
                let fast = self?.links.values.contains { $0.state == "pairing" || $0.state == "connecting" } ?? false
                try? await Task.sleep(nanoseconds: fast ? 1_000_000_000 : 3_000_000_000)
            }
        })
    }

    // MARK: Link to the phone

    func link(of account: String) -> LinkStatus { links[account] ?? LinkStatus() }

    /// The number an account was linked as, from its chats on this Mac (the daemon may be down).
    func knownNumber(_ account: String) -> String? { stores[account]?.ownPhone.map { "+" + $0 } }

    /// How the account is named: by its Telegram name, with its @username (else its number) beside it; the number
    /// alone when no name is known yet.
    func identity(_ account: String) -> (name: String, handle: String?) {
        let own = stores[account]?.ownIdentity
        let number = link(of: account).phone.map { "+" + $0 } ?? knownNumber(account)
        let username = own?.username.map { "@" + $0 }
        guard let name = own?.name else { return (number ?? username ?? "your account", number == nil ? nil : username) }
        return (name, username ?? number)
    }

    var anyLinked: Bool { links.values.contains { $0.isLinked } }

    /// Asks each account's daemon for its state, starting those that are not running (at most every 20 s).
    func refreshLink() async {
        guard !isAskingDaemon else { return }
        isAskingDaemon = true
        defer { isAskingDaemon = false }
        let current = Accounts.list()
        if current != accounts { accounts = current }
        let path = serverPath
        let launch = ProcessInfo.processInfo.environment["TELEGRAM_MCP_NO_DAEMON"] == nil
            && FileManager.default.isExecutableFile(atPath: path) && Date().timeIntervalSince(lastDaemonLaunch) > 20
        let ids = current.map(\.id)
        let read = await Task.detached(priority: .utility) { () -> (statuses: [String: LinkStatus], launched: Bool) in
            var statuses: [String: LinkStatus] = [:]
            var launched = false
            for id in ids {
                let down = launch && !DaemonClient(account: id).isRunning
                launched = launched || down
                statuses[id] = LinkStatus.read(account: id, launching: down ? path : nil)
            }
            return (statuses, launched)
        }.value
        if read.launched { lastDaemonLaunch = Date() }
        // A click on Link… shows "pairing" before the daemon says so: keep it until the daemon has caught up.
        var statuses = read.statuses
        for (id, shown) in links where shown.state == "pairing" && shown.qr == nil && statuses[id]?.state == "unlinked" && statuses[id]?.detail == nil {
            statuses[id] = shown
        }
        if statuses != links {
            links = statuses
            if anyLinked { clearError(startingWith: "Telegram:") }
        }
        for id in ids where stores[id] == nil { stores[id] = try? ChatStore(path: StorePaths.chatDatabase(for: id).path, readOnly: true) }
        let open = ids.compactMap { id in stores[id].map { (id, $0) } }
        let counts = await Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: open.map { id, store in
                (id, (try? store.chats(unreadOnly: true, limit: 500).filter { ($0.mutedUntil ?? .distantPast) < Date() }.count) ?? 0)
            })
        }.value
        if counts != unreadByAccount { unreadByAccount = counts }
        let unread = counts.values.reduce(0, +)
        if unread != unreadChats { unreadChats = unread }
    }

    private func askDaemon(_ method: String, _ params: [String: Sendable] = [:], account: String, then: (@MainActor () -> Void)? = nil) {
        let path = serverPath
        Task { [weak self] in
            let failure = await Task.detached { () -> String? in
                do {
                    let client = DaemonClient(account: account)
                    if FileManager.default.isExecutableFile(atPath: path) { try client.ensureRunning(executable: path) }
                    _ = try client.call(method, params, timeout: 30)
                    return nil
                } catch { return String(describing: error) }
            }.value
            if let failure { self?.lastError = "Telegram: \(failure)" } else { self?.clearError(startingWith: "Telegram:") }
            then?()
            await self?.refreshLink()
        }
    }

    /// Shows the code to scan with the phone.
    func startLinking(_ account: String = Accounts.defaultID) {
        panelTab = .telegram
        guard TelegramAPI.load() != nil else {
            links[account] = LinkStatus(state: "unlinked", needsAPI: true)
            return
        }
        // Answer the click at once; the daemon's code follows in a second or two.
        links[account] = LinkStatus(state: "pairing")
        askDaemon("link", account: account)
    }

    /// Signs in with the phone number instead: Telegram sends a code, to the app or by SMS.
    func signIn(phone: String, _ account: String = Accounts.defaultID) {
        let digits = phone.filter(\.isNumber)
        guard digits.count >= 6 else {
            lastError = "Telegram: give the number with its country code, such as +351 912 345 678."
            return
        }
        askDaemon("link", ["phone": "+" + digits], account: account)
    }

    func enterCode(_ code: String, _ account: String = Accounts.defaultID) {
        askDaemon("link_code", ["code": code.filter(\.isNumber)], account: account)
    }

    func enterPassword(_ password: String, _ account: String = Accounts.defaultID) {
        askDaemon("link_password", ["password": password], account: account)
    }

    /// The app's API id and hash (my.telegram.org), shared by every account. The daemons read them when they sign in.
    func saveAPI(id: String, hash: String, then account: String = Accounts.defaultID) {
        let api = TelegramAPI(apiID: Int32(id.trimmingCharacters(in: .whitespaces)) ?? 0, apiHash: hash.trimmingCharacters(in: .whitespaces).lowercased())
        do {
            try api.save()
            clearError(startingWith: "Telegram:")
            // A daemon started without them made no client yet: a reconnect makes one.
            askDaemon("reconnect", account: account) { [weak self] in self?.startLinking(account) }
        } catch {
            lastError = "Telegram: \(error)"
        }
    }

    /// Another number: a new account, and its code to scan.
    func addAccount() {
        do {
            let account = try Accounts.add(label: "")
            accounts = Accounts.list()
            startLinking(account.id)
        } catch {
            lastError = "Telegram: \(error)"
        }
    }

    func rename(_ account: String, to label: String) {
        try? Accounts.rename(account, to: label)
        accounts = Accounts.list()
    }

    /// Signs this Mac out (it leaves the account's devices); `erase` also deletes the local copy of the chats.
    func unlink(_ account: String, erase: Bool) {
        if erase { stores[account] = nil }
        askDaemon("unlink", ["erase": erase], account: account)
    }

    /// Unlinks an added number and forgets it: its chats and keys are deleted. The first account stays.
    func removeAccount(_ account: String) {
        guard account != Accounts.defaultID else { return }
        stores[account] = nil
        let path = serverPath
        Task { [weak self] in
            await Task.detached {
                try? Accounts.remove(account, executable: path)
            }.value
            self?.links[account] = nil
            await self?.refreshLink()
        }
    }

    func reconnect(_ account: String) { askDaemon("reconnect", account: account) }

    // MARK: Approvals

    func refreshApprovals() {
        let current = approvals.pending()
        if current.map(\.id) != pending.map(\.id) { pending = current }
        let fresh = current.filter { !notifiedApprovals.contains($0.id) }
        guard !fresh.isEmpty else { return }
        for request in fresh {
            notifiedApprovals.insert(request.id)
            notify(request)
        }
        panelTab = .telegram
        NSApp.activate()
        openApprovalWindow?()
    }

    /// Calls `refreshApprovals` whenever a request file is added, replaced or removed.
    private func watchApprovals() {
        try? FileManager.default.createDirectory(at: approvals.directory, withIntermediateDirectories: true)
        let fd = open(approvals.directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            MainActor.assumeIsolated {
                guard let self, let source else { return }
                // The folder itself was moved or deleted: watch the new one.
                if source.data.contains(.delete) || source.data.contains(.rename) {
                    source.cancel()
                    self.approvalsWatcher = nil
                    self.watchApprovals()
                }
                self.refreshApprovals()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        approvalsWatcher = source
    }

    func decide(_ request: ApprovalRequest, approve: Bool) {
        do {
            try approvals.decide(request.id, approve: approve)
        } catch {
            // Without the approval key nothing can be signed, and the server treats the request as declined. The
            // request stays on screen with the error, so nobody thinks a message went out that did not.
            lastError = "Could not record your answer: \(error)"
            return
        }
        pending.removeAll { $0.id == request.id }
        if focusedApproval == request.id { focusedApproval = pending.first?.id }
        if pending.isEmpty { closeApprovalWindow?() }
    }

    private func requestNotificationPermission() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(_ request: ApprovalRequest) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = request.action == .connect ? "Connect an app to your Telegram?" : request.wording.question
        // The text stays in the app: a notification can show on a locked screen.
        content.subtitle = request.subject.isEmpty ? (request.to.isEmpty ? "" : "To " + request.to.joined(separator: ", ")) : request.subject
        content.body = request.client.map { "Asked by \($0)" } ?? ""
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: request.id.uuidString, content: content, trigger: nil))
    }

    func openTelegram() {
        if let url = URL(string: "telegram://") { NSWorkspace.shared.open(url) }
    }

    // MARK: Status

    /// Reads the log only when its size or date changed, and publishes only a different list.
    func refreshActivity() {
        let stamp = log.stamp()
        guard stamp != activityStamp else { return }
        activityStamp = stamp
        let entries = log.recent(limit: 40)
        if entries != activity { activity = entries }
    }

    func refreshChecks() async {
        launchAtLogin = SMAppService.mainApp.status == .enabled
        refreshClients()
        guard !isRunningChecks else { return }
        isRunningChecks = true
        let settings = self.settings
        let checks = await firstResult(within: 15) { [weak self] in
            let checks = await Doctor.checks(settings: settings)
            await MainActor.run { self?.isRunningChecks = false }
            return checks
        }
        if let checks {
            self.checks = checks.filter { $0.name != "Menu bar app" && $0.name != "Settings" }
        }
    }

    /// The result of `work`, or nil once `seconds` pass first. Unlike a task group, which waits for every child
    /// before it returns, this leaves a slow `work` running on its own and answers on time.
    private func firstResult<T: Sendable>(within seconds: Double, _ work: @escaping @Sendable () async -> T) async -> T? {
        let answered = Answered()
        return await withCheckedContinuation { continuation in
            Task { @MainActor in
                let value = await work()
                if answered.claim() { continuation.resume(returning: value) }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if answered.claim() { continuation.resume(returning: nil) }
            }
        }
    }

    // MARK: Claude clients

    func refreshClients() {
        let installer = clientInstaller
        let status = Dictionary(uniqueKeysWithValues: ClientInstaller.Client.allCases.map { ($0, installer.status($0)) })
        if status != clientStatus { clientStatus = status }
        let restart = computeClaudeAppNeedsRestart()
        if restart != claudeAppNeedsRestart { claudeAppNeedsRestart = restart }
        let twice = installer.isSetUpTwiceInClaudeDesktop
        if twice != isSetUpTwiceInClaudeApp { isSetUpTwiceInClaudeApp = twice }
    }

    /// An error shown under Needs attention stays until what failed works again, or the user dismisses it; one
    /// part succeeding does not hide another part's error.
    func clearError(startingWith prefix: String) {
        if lastError?.hasPrefix(prefix) == true { lastError = nil }
    }

    func install(in client: ClientInstaller.Client) {
        do {
            clientMessage = try clientInstaller.install(client)
        } catch {
            clientMessage = "Could not add to \(client.displayName): \(error)"
        }
        refreshClients()
    }

    func uninstall(from client: ClientInstaller.Client) {
        do {
            try clientInstaller.uninstall(client)
            clientMessage = "Removed from \(client.displayName)."
        } catch {
            clientMessage = "Could not remove from \(client.displayName): \(error)"
        }
        refreshClients()
    }

    // MARK: Skills

    func refreshSkills() {
        skillStates = Dictionary(uniqueKeysWithValues: SkillCatalog.all.map { ($0.name, skillInstaller.state(of: $0)) })
        if selectedSkills.isEmpty {
            // Preselect what is not installed yet or has an update.
            selectedSkills = Set(SkillCatalog.all.filter { [.notInstalled, .updateAvailable].contains(skillStates[$0.name]) }.map(\.name))
        }
    }

    /// Runs at launch, so an app update also updates the skills it installed earlier.
    func refreshInstalledSkills() {
        guard settings.updateInstalledSkills else { return }
        if let updated = try? skillInstaller.refreshInstalled(), !updated.isEmpty {
            skillsMessage = "Updated \(updated.count) Claude skill\(updated.count == 1 ? "" : "s") to this version."
        }
        refreshSkills()
    }

    private var chosenSkills: [TelegramSkill] { SkillCatalog.all.filter { selectedSkills.contains($0.name) } }

    func installSelectedSkills() {
        do {
            let done = try skillInstaller.install(chosenSkills)
            skillsMessage = "Added \(done.count) skill\(done.count == 1 ? "" : "s") to Claude Code (~/.claude/skills). New Claude Code sessions pick them up."
        } catch {
            skillsMessage = "Could not install: \(error.localizedDescription)"
        }
        selectedSkills = []
        refreshSkills()
    }

    func uninstallSelectedSkills() {
        do {
            let removed = try skillInstaller.uninstall(chosenSkills)
            skillsMessage = "Removed \(removed.count) skill\(removed.count == 1 ? "" : "s")."
        } catch {
            skillsMessage = "Could not remove: \(error.localizedDescription)"
        }
        selectedSkills = []
        refreshSkills()
    }

    func exportSelectedSkillsToChosenFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Choose a folder for the skill .zip files (upload them in Claude → Settings → Capabilities → Skills)."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            let zips = try SkillInstaller.exportZips(chosenSkills, to: folder)
            NSWorkspace.shared.activateFileViewerSelecting(zips)
            skillsMessage = "Exported \(zips.count) skill\(zips.count == 1 ? "" : "s") to \(folder.lastPathComponent)."
        } catch {
            skillsMessage = "Could not export: \(error.localizedDescription)"
        }
    }

    // MARK: Settings

    func save() {
        do {
            try settings.save()
            clearError(startingWith: "Could not save settings")
            remote.apply(settings, serverPath: serverPath)
        } catch {
            lastError = "Could not save settings: \(error.localizedDescription)"
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            lastError = "Launch at login: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

}

/// Lets the first of two tasks, both on the main actor, resume a continuation; the other finds it taken.
@MainActor
private final class Answered {
    private var taken = false

    func claim() -> Bool {
        defer { taken = true }
        return !taken
    }
}

/// The daemon's answer to `status`, as the panel shows it.
struct LinkStatus: Equatable, Sendable {
    /// unlinked, pairing, code, password, connecting, connected, refused, or daemon_not_running.
    var state = "daemon_not_running"
    var detail: String?
    /// The text of the code to scan, while pairing.
    var qr: String?
    var peer: String?
    var phone: String?
    var username: String?
    /// How Telegram sent the sign-in code (app, sms, call…), while waiting for it.
    var codeSentBy: String?
    var passwordHint: String?
    /// The app has no API id and hash yet.
    var needsAPI = false
    var chats = 0
    var messages = 0

    init(state: String = "daemon_not_running", needsAPI: Bool = false) {
        self.state = state
        self.needsAPI = needsAPI
    }

    var isLinked: Bool { state == "connected" || state == "connecting" }

    /// The account, as people write it: its number, else its username.
    var number: String? {
        if let phone, !phone.isEmpty { return "+" + phone }
        return username.map { "@" + $0 }
    }

    static func read(account: String, launching executable: String?) -> LinkStatus {
        var status = LinkStatus()
        let client = DaemonClient(account: account)
        if let executable { try? client.ensureRunning(executable: executable) }
        guard let reply = try? client.call("status", [:], timeout: 5) else { return status }
        status.state = reply["state"] as? String ?? "daemon_not_running"
        status.detail = reply["detail"] as? String
        status.qr = reply["qr"] as? String
        status.peer = reply["peer"] as? String
        status.phone = reply["phone"] as? String
        status.username = reply["username"] as? String
        status.codeSentBy = reply["code_sent_by"] as? String
        status.passwordHint = reply["password_hint"] as? String
        status.needsAPI = reply["needs_api"] as? Bool == true
        status.chats = reply["chats"] as? Int ?? 0
        status.messages = reply["messages"] as? Int ?? 0
        return status
    }
}
