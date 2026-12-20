import AppKit
import MPMenuBarKit
import SwiftUI
import TelegramMCPKit
import TelegramStore

/// Menu bar agent: status, send approvals, Claude setup, skills, activity and settings for the MCP server.
@main
struct TelegramMCPBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // Hidden while another MP Consulting app shows the shared icon (see `MenuBarGroup`).
        MenuBarExtra(isInserted: Binding(get: { !delegate.group.hidesOwnIcon }, set: { _ in })) {
            MenuContent(model: delegate.model)
        } label: {
            MenuBarIcon(model: delegate.model)
        }
        .menuBarExtraStyle(.window)

    }
}

struct MenuBarIcon: View {
    @Bindable var model: AgentModel

    var body: some View {
        Image(systemName: model.pending.isEmpty
            ? (model.hasProblem || !model.anyLinked ? "exclamationmark.bubble" : "message")
            : "message.badge.filled.fill")
    }
}

/// Starts the background work at launch (not when the menu first opens) and owns the AppKit
/// windows that must appear on their own: the floating approval panel and the preview window.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AgentModel()
    /// The shared menu bar icon of the MP Consulting apps; this app's panel opens under it while grouped.
    lazy var group = MenuBarGroup(member: MenuBarMember(
        id: Bundle.main.bundleIdentifier ?? "com.mpconsulting.TelegramMCP",
        name: "Telegram MCP", symbol: "message", order: 30
    )) { [weak self] anchor in
        guard let self else { return }
        groupPanel.show(MenuContent(model: model), below: anchor)
    }
    private let groupPanel = MenuBarPanel()
    private var approvalPanel: NSPanel?
    private var previewWindows: [NSWindow] = []
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        model.openApprovalWindow = { [weak self] in self?.showApprovals() }
        model.closeApprovalWindow = { [weak self] in self?.approvalPanel?.orderOut(nil) }
        model.openSettings = { [weak self] in self?.showSettings() }
        model.start()
        model.menuBarGroup = group
        group.start()
        syncGroup()
        if CommandLine.arguments.contains("--preview") { showPreview() }
        if let index = CommandLine.arguments.firstIndex(of: "--snapshot"), index + 1 < CommandLine.arguments.count {
            GlassRendering.offscreen = true
            let folder = URL(filePath: CommandLine.arguments[index + 1])
            Task { @MainActor in
                // Let the model load status, activity and approvals first.
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if CommandLine.arguments.contains("--demo") { Snapshots.stage(model) }
                Snapshots.render(model: model, to: folder)
                NSApp.terminate(nil)
            }
        }
    }

    /// The settings as a window of our own: SwiftUI's Settings scene does not open from a menu bar app's panel.
    func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            window.title = "Telegram MCP Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Keeps this app's badge and what needs attention current in the shared menu.
    private func syncGroup() {
        withObservationTracking {
            let attention = model.attention
            group.update(
                badge: model.pending.count,
                problem: attention.count > 1 ? "\(attention.count) things need attention" : attention.first?.title)
        } onChange: {
            Task { @MainActor [weak self] in self?.syncGroup() }
        }
    }

    /// A floating panel above other windows, so a send request is never missed.
    func showApprovals() {
        if approvalPanel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 460, height: 300),
                styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            panel.title = "Approve Message"
            panel.titlebarAppearsTransparent = true
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.isReleasedWhenClosed = false
            panel.contentViewController = NSHostingController(rootView: ApprovalWindow(model: model))
            approvalPanel = panel
        }
        approvalPanel?.center()
        approvalPanel?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// `--preview`: the panel's three tabs as ordinary windows (for screenshots and design work).
    private func showPreview() {
        func window(_ title: String, _ view: some View, at origin: NSPoint) {
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = title
            window.setFrameOrigin(origin)
            window.makeKeyAndOrderFront(nil)
            previewWindows.append(window)
        }
        window("Telegram MCP — Telegram", MenuContent(model: model, fixedTab: .telegram), at: NSPoint(x: 60, y: 120))
        window("Telegram MCP — Claude", MenuContent(model: model, fixedTab: .claude), at: NSPoint(x: 480, y: 120))
        window("Telegram MCP — Settings", MenuContent(model: model, fixedTab: .settings), at: NSPoint(x: 900, y: 120))
        NSApp.activate()
    }
}

/// `--snapshot DIR`: renders each tab and the approval window to PNG without a screen (for the README).
@MainActor
enum Snapshots {
    /// `--demo` with `--snapshot`, on a folder filled by `telegram-mcp demo`: shows the made-up account as connected
    /// and Claude as set up, with a few requests in the activity list, so the pictures show a working app.
    static func stage(_ model: AgentModel) {
        for account in model.accounts {
            var link = model.link(of: account.id)
            link.state = "connected"
            link.detail = nil
            let store = try? ChatStore(path: StorePaths.chatDatabase(for: account.id).path, readOnly: true)
            link.phone = store?.ownPhone
            if let counts = try? store?.counts() {
                link.chats = counts.chats
                link.messages = counts.messages
            }
            model.links[account.id] = link
        }
        model.lastError = nil
        model.claudeAppNeedsRestart = false
        model.clientStatus = Dictionary(uniqueKeysWithValues: ClientInstaller.Client.allCases.map { ($0, .installed) })
        let requests: [(tool: String, summary: String, isWrite: Bool, minutes: Double)] = [
            ("send_message", "Sent to Léa Fontaine", true, 2), ("search_messages", "4 messages about “dimanche”", false, 3),
            ("extract_text", "Voice note from Hugo: 64 words", false, 11), ("list_chats", "6 chats with unread messages", false, 12),
        ]
        model.activity = requests.map {
            ActivityEntry(
                date: Date().addingTimeInterval(-$0.minutes * 60), pid: 1, client: "Claude", tool: $0.tool, ok: true, milliseconds: 40,
                summary: $0.summary, isWrite: $0.isWrite)
        }
    }

    static func render(model: AgentModel, to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var windows: [NSWindow] = []
        // Dark images keep the plain names; light ones get a "-light" suffix (the README picks per reader).
        for (appearanceName, suffix) in [(NSAppearance.Name.darkAqua, ""), (.aqua, "-light")] {
            NSApp.appearance = NSAppearance(named: appearanceName)
            func save(_ view: some View, _ name: String) {
                // AppKit draws the hosted view into a bitmap: real controls and scroll views, no screen needed.
                let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
                host.appearance = NSAppearance(named: appearanceName)
                host.frame = NSRect(origin: .zero, size: host.fittingSize)
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearanceName)
                window.contentView = host
                window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
                window.orderFrontRegardless()
                windows.append(window)
                host.layoutSubtreeIfNeeded()
                // A view that sizes itself to what it measured (the panel fits its tab) settles on a second pass.
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                if host.fittingSize != host.frame.size {
                    host.frame = NSRect(origin: .zero, size: host.fittingSize)
                    window.setContentSize(host.fittingSize)
                    host.layoutSubtreeIfNeeded()
                }
                host.display()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                if let png = bitmap.representation(using: .png, properties: [:]) {
                    try? png.write(to: folder.appending(path: "\(name)\(suffix).png"))
                }
            }
            save(MenuContent(model: model, fixedTab: .telegram), "tab-telegram")
            save(MenuContent(model: model, fixedTab: .claude), "tab-claude")
            save(MenuContent(model: model, fixedTab: .settings), "tab-settings")
            save(ApprovalWindow(model: model), "approval")
            for (tab, name) in [(SettingsView.Tab.app, "app"), (.sending, "sending"), (.numbers, "numbers"), (.claude, "claude"), (.remote, "remote")] {
                save(SettingsView(model: model, tab: tab), "settings-\(name)")
            }
            // One of each kind of question, to check their wording side by side.
            func sample(_ tool: String, _ kind: ApprovalRequest.Kind, _ subject: String, _ to: [String], _ text: String) -> ApprovalRequest {
                ApprovalRequest(
                    id: UUID(), created: Date(), tool: tool, client: "Claude", from: nil, to: to, cc: [], bcc: [], subject: subject, bodyPreview: text,
                    attachments: [], status: .pending, decided: nil, kind: kind)
            }
            let samples = [
                sample("send_poll", .send, "", ["Léa Fontaine"], "📊 Quel jour ?\n• Samedi\n• Dimanche"),
                sample("join_group", .change, "Join “Voisins”", ["Voisins"], "12 members. The group sees you join, and its members see your number."),
                sample("update_group", .change, "Change the settings of Famille", ["Famille"], "Description: Dimanche chez mamie\nOnly admins send messages"),
                sample("delete_message", .change, "Delete a message for you in Famille", ["Famille"], "Delete for me: On se retrouve à 10 h"),
                sample("clear_chat", .change, "Empty the chat with Léa Fontaine", ["Léa Fontaine"], "Every message goes, on your phone and your other devices too. It cannot be undone."),
            ]
            save(VStack(spacing: 12) { ForEach(samples) { ApprovalBlock(request: $0) { _ in } } }.padding(16).frame(width: 460), "approval-samples")
            if model.settings.remoteAccess {
                save(Form { RemoteSection(model: model) }.formStyle(.grouped).frame(width: 540), "settings-remote")
                if let connect = model.pending.first(where: { $0.action == .connect }) {
                    save(ApprovalBlock(request: connect) { _ in }.padding(16).frame(width: 460), "approval-connect")
                }
            }
        }
    }
}
