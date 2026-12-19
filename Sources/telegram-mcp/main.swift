import Foundation
import TelegramFixtures
import TelegramMCPKit
import TelegramStore

#if os(macOS)
import TelegramLink
#endif

let usage = """
    telegram-mcp \(TelegramMCPVersion.current): an MCP server for Telegram.

    USAGE
      telegram-mcp [--read-only] [--write-dir DIR]... [--attach-dir DIR]...
          Serve MCP over stdio (what MCP clients run).
      telegram-mcp link [--phone +NUMBER]
          Sign this Mac in to your Telegram: shows a code to scan with the phone (Telegram › Settings › Devices ›
          Link Desktop Device), or, with --phone, asks for the code Telegram sends. Asks first for the API id and
          hash from my.telegram.org › API development tools, when the app has none yet.
      telegram-mcp unlink [--erase]
          Sign this Mac out (it leaves the account's devices); --erase also deletes the local copy of the chats.
      telegram-mcp status
          Whether the daemon is running, linked and connected.
      telegram-mcp accounts [add LABEL | rename ID LABEL | remove ID]
          Several accounts: lists them, or adds one (link it next with `link --account LABEL`). Each has its own
          chats and daemon; `link`, `unlink`, `status` and `call` take --account, and so does every tool.
      telegram-mcp daemon
          Hold the Telegram connection and keep the local copy of the chats current (the menu bar app and the
          servers start it when it is not running).
      telegram-mcp remote [--port N] [--listen ADDRESS] [--address URL]
          Serve MCP over HTTP with OAuth, for claude.ai through a tunnel (the menu bar app runs this when
          Settings › Remote access is on). URL is the address the tunnel publishes, e.g.
          https://mcp.example.com/me/telegram; defaults come from the settings.
      telegram-mcp doctor
          Check the link, the local history, the Keychain and the menu bar app.
      telegram-mcp install [claude-code | claude-desktop | all]
          Register this server with Claude Code and/or Claude Desktop (default: all found).
      telegram-mcp uninstall [claude-code | claude-desktop | all]
          Remove it again.
      telegram-mcp skills [list | install [NAME]... | uninstall [NAME]... | export DIR]
          Manage the Claude skills that ship with the server (~/.claude/skills).
      telegram-mcp call <tool> ['{"json":"arguments"}']
          Run one tool and print its result (for scripts and debugging).

    OPTIONS
      --account NAME   Which number, by label or id (default: the first).
      --read-only      Only reading tools: no sending, reacting, editing, deleting or marking read.
      --write-dir DIR  Saved attachments and exports may only go inside DIR (repeatable).
      --attach-dir DIR Files to send may only come from DIR (repeatable).

    Data and the settings shared with the menu bar app live in \(SharedPaths.supportDirectory.path).
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

enum Program {
    static var executablePath: String {
        URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// The daemon as tools reach it: started from this binary when it is not running (macOS only).
    static var messenger: DaemonMessenger {
        #if os(macOS)
        DaemonMessenger(executable: ProcessInfo.processInfo.environment["TELEGRAM_MCP_NO_DAEMON"] == nil ? executablePath : nil)
        #else
        DaemonMessenger()
        #endif
    }
}

func printJSON(_ object: Any) {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    print(String(decoding: data, as: UTF8.self))
}

#if os(macOS)
/// Appends to the daemon's log: states and counts, never what messages say.
final class DaemonLog: @unchecked Sendable {
    private let handle: FileHandle?
    private let lock = NSLock()
    private let formatter = ISO8601DateFormatter()
    let echo: Bool

    init(echo: Bool) {
        self.echo = echo
        let url = StorePaths.daemonLog
        try? FileManager.default.createDirectory(at: StorePaths.supportDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 2_000_000 {
            try? FileManager.default.removeItem(at: url)
        }
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
    }

    func write(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        let line = "\(formatter.string(from: Date())) \(message)\n"
        try? handle?.write(contentsOf: Data(line.utf8))
        if echo { FileHandle.standardError.write(Data(line.utf8)) }
    }
}

func runDaemon() async -> Never {
    let log = DaemonLog(echo: isatty(STDERR_FILENO) != 0)
    do {
        try await LinkDaemon.main { log.write($0) }
    } catch {
        fail(String(describing: error))
    }
}

func ask(_ prompt: String, secret: Bool = false) -> String {
    if secret, let typed = getpass(prompt) { return String(cString: typed).trimmingCharacters(in: .whitespacesAndNewlines) }
    print(prompt, terminator: "")
    return (readLine() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Signs in from the terminal: the QR code to scan, or the phone number, the code and the cloud password.
func runLink(phone: String?) -> Never {
    let client = DaemonClient()
    do {
        if TelegramAPI.load() == nil {
            print("Telegram MCP needs its own API id and hash: sign in at https://my.telegram.org › API development tools.")
            let id = Int32(ask("API id: ")) ?? 0
            let hash = ask("API hash: ")
            try TelegramAPI(apiID: id, apiHash: hash).save()
        }
        try client.ensureRunning(executable: Program.executablePath)
        var status = try client.call("status")
        if status["state"] as? String == "connected" {
            print("Already signed in as \(status["peer"] as? String ?? "?").")
            exit(0)
        }
        status = try client.call("link", phone.map { ["phone": $0] } ?? [:])
        var shown = ""
        if phone == nil { print("On your phone: Telegram › Settings › Devices › Link Desktop Device, then scan this code.\n") }
        while true {
            let state = status["state"] as? String ?? ""
            switch state {
            case "pairing":
                if let code = status["qr"] as? String, code != shown {
                    shown = code
                    print(QRCode.terminal(code))
                }
            case "code":
                let by = status["code_sent_by"] as? String ?? "Telegram"
                let code = ask("The code Telegram sent (\(by)): ")
                status = try client.call("link_code", ["code": code], timeout: 60)
                continue
            case "password":
                let hint = (status["password_hint"] as? String).map { " (hint: \($0))" } ?? ""
                let password = ask("Your Telegram cloud password\(hint): ", secret: true)
                status = try client.call("link_password", ["password": password], timeout: 60)
                continue
            case "connected":
                print("Signed in as \(status["peer"] as? String ?? "?"). Recent chats are being copied; that takes a minute or two.")
                exit(0)
            case "unlinked", "refused":
                fail(status["detail"] as? String ?? "Signing in stopped.")
            default:
                break
            }
            sleep(1)
            status = try client.call("status")
        }
    } catch {
        fail(String(describing: error))
    }
}
#endif

/// Exits when the parent (the MCP client) dies, so no orphan server stays behind.
func watchParent() {
    let parent = getppid()
    Thread.detachNewThread {
        while true {
            Thread.sleep(forTimeInterval: 5)
            if getppid() != parent { exit(0) }
        }
    }
}

var arguments = Array(CommandLine.arguments.dropFirst())
var readOnly = false
var writeDirs: [String] = []
var attachDirs: [String] = []
var command: String?
var rest: [String] = []
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--read-only": readOnly = true
    case "--write-dir":
        guard !arguments.isEmpty else { fail("--write-dir needs a folder") }
        writeDirs.append(arguments.removeFirst())
    case "--attach-dir":
        guard !arguments.isEmpty else { fail("--attach-dir needs a folder") }
        attachDirs.append(arguments.removeFirst())
    case "--account":
        guard !arguments.isEmpty else { fail("--account needs a label or id (see `telegram-mcp accounts`)") }
        let wanted = arguments.removeFirst()
        guard let account = Accounts.list().first(where: { $0.id == wanted || $0.label.caseInsensitiveCompare(wanted) == .orderedSame }) else {
            fail("No account \"\(wanted)\". Accounts: \(Accounts.list().map { "\($0.label) [\($0.id)]" }.joined(separator: ", "))")
        }
        // Every path and the daemon client follow it from here on.
        setenv("TELEGRAM_MCP_ACCOUNT", account.id, 1)
    case "-h", "--help", "help":
        print(usage)
        exit(0)
    case "--version":
        print(TelegramMCPVersion.current)
        exit(0)
    default:
        if command == nil, !argument.hasPrefix("-") { command = argument } else { rest.append(argument) }
    }
}

let environmentWriteDirs = ProcessInfo.processInfo.environment["TELEGRAM_MCP_WRITE_DIRS"]?.split(separator: ":").map(String.init) ?? []
let environmentAttachDirs = ProcessInfo.processInfo.environment["TELEGRAM_MCP_ATTACH_DIRS"]?.split(separator: ":").map(String.init) ?? []
let extraWrite = writeDirs + environmentWriteDirs
let extraAttach = attachDirs + environmentAttachDirs
// The Claude app extension passes its "Read-only" setting this way.
if let flag = ProcessInfo.processInfo.environment["TELEGRAM_MCP_READ_ONLY"]?.lowercased(), ["true", "1", "yes"].contains(flag) {
    readOnly = true
}
let isReadOnly = readOnly
let settings = SettingsProvider { settings in
    if isReadOnly {
        settings.allowChanges = false
        settings.sendPolicy = .never
    }
    settings.writeDirectories += extraWrite
    settings.attachDirectories += extraAttach
}

switch command {
case nil, "serve":
    watchParent()
    // The store opens on first use: before a phone is linked the server still starts, and each tool says what to do.
    let toolbox = TelegramToolbox(
        messenger: Program.messenger, settings: settings,
        // Benchmarks and scripted runs set this so they don't show up in the menu bar's Activity.
        activity: ProcessInfo.processInfo.environment["TELEGRAM_MCP_NO_ACTIVITY"] == nil ? ActivityLog() : nil,
        readOnly: readOnly)
    #if os(macOS)
    // New messages only arrive while the daemon runs: start it now rather than at the first send.
    if let executable = Program.messenger.executable {
        Thread.detachNewThread {
            for account in Accounts.list() { try? DaemonClient(account: account.id).ensureRunning(executable: executable) }
        }
    }
    #endif
    try await TelegramMCPServer.runStdio(toolbox: toolbox)

#if os(macOS)
case "daemon": await runDaemon()
case "link":
    let phoneIndex = rest.firstIndex(of: "--phone")
    runLink(phone: phoneIndex.flatMap { rest.indices.contains($0 + 1) ? rest[$0 + 1] : nil })
case "unlink":
    do {
        printJSON(try DaemonClient().call("unlink", ["erase": rest.contains("--erase")]))
    } catch {
        fail(String(describing: error))
    }
#endif

case "accounts":
    do {
        switch rest.first {
        case nil, "list":
            for account in Accounts.list() {
                let own = (try? ChatStore(path: StorePaths.chatDatabase(for: account.id).path, readOnly: true))?.ownPeer
                let state = (try? DaemonClient(account: account.id).call("status", [:], timeout: 3))?["state"] as? String ?? "not running"
                let store = try? ChatStore(path: StorePaths.chatDatabase(for: account.id).path, readOnly: true)
                let number = own == nil ? "not signed in" : store?.ownPhone.map { "+" + $0 } ?? store?.meta("own_username").map { "@" + $0 } ?? "signed in"
                print("\(account.id.padding(toLength: 10, withPad: " ", startingAt: 0)) \(account.label.padding(toLength: 18, withPad: " ", startingAt: 0)) \(number.padding(toLength: 16, withPad: " ", startingAt: 0)) \(state)")
            }
        case "add":
            let account = try Accounts.add(label: rest.dropFirst().joined(separator: " "))
            print("Added \(account.label) [\(account.id)]. Link it: telegram-mcp link --account \(account.id)")
        case "rename":
            guard rest.count >= 3 else { fail("usage: telegram-mcp accounts rename ID LABEL") }
            try Accounts.rename(rest[1], to: rest.dropFirst(2).joined(separator: " "))
        case "remove":
            guard rest.count == 2, rest[1] != Accounts.defaultID, Accounts.list().contains(where: { $0.id == rest[1] }) else {
                fail("usage: telegram-mcp accounts remove ID (the first account stays: unlink it instead)")
            }
            try Accounts.remove(rest[1], executable: Program.executablePath)
            print("Removed.")
        default: fail("usage: telegram-mcp accounts [add LABEL | rename ID LABEL | remove ID]")
        }
    } catch {
        fail(String(describing: error))
    }

case "demo":
    // Made-up chats in an empty data folder: for screenshots and the Linux image. Never over real chats.
    do {
        try FileManager.default.createDirectory(at: StorePaths.supportDirectory, withIntermediateDirectories: true)
        let store = try ChatStore(path: StorePaths.chatDatabase.path, readOnly: false)
        guard try store.counts().messages == 0 else { fail("\(StorePaths.chatDatabase.path) already holds chats; set TELEGRAM_MCP_SUPPORT_DIR to an empty folder.") }
        try DemoData.populate(store)
        print("demo chats written to \(StorePaths.chatDatabase.path)")
    } catch {
        fail(String(describing: error))
    }

case "status":
    do { printJSON(try DaemonClient().call("status")) } catch { fail(String(describing: error)) }

case "ipc":
    // telegram-mcp ipc <method> [json params]: the daemon's own methods, for debugging.
    guard let method = rest.first else { fail("usage: telegram-mcp ipc <method> [json]") }
    do {
        let params = rest.count > 1 ? (try JSONSerialization.jsonObject(with: Data(rest[1].utf8)) as? [String: Any] ?? [:]) : [:]
        printJSON(try DaemonClient().call(method, params))
    } catch {
        fail(String(describing: error))
    }

#if os(macOS)
case "remote":
    // Started by the menu bar app: ends with it.
    if ProcessInfo.processInfo.environment["TELEGRAM_MCP_REMOTE_CHILD"] != nil { watchParent() }
    var current = settings.current
    var options = rest[...]
    while let option = options.popFirst() {
        guard let value = options.popFirst() else { fail("\(option) needs a value") }
        switch option {
        case "--port": current.remotePort = Int(value) ?? 0
        case "--listen": current.remoteListen = value
        case "--address": current.remoteAddress = value
        default: fail("unknown option \(option)")
        }
    }
    guard let address = RemoteServer.Address(current.remoteAddress) else {
        fail("Set the public address first (Settings › Remote access, or --address https://mcp.example.com/me/telegram).")
    }
    guard let port = UInt16(exactly: current.remotePort), port > 0 else { fail("--port is 1 to 65535") }
    let activity = ProcessInfo.processInfo.environment["TELEGRAM_MCP_NO_ACTIVITY"] == nil
    let server = RemoteServer(address: address, access: RemoteAccess(), approvals: ApprovalCenter(), settings: settings) { sessionReadOnly in
        TelegramToolbox(messenger: Program.messenger, settings: settings, activity: activity ? ActivityLog() : nil, readOnly: isReadOnly || sessionReadOnly)
    }
    let listener = try HTTPListener(host: current.remoteListen, port: port) { await server.handle($0) }
    do {
        try await listener.start()
    } catch {
        fail("telegram-mcp: cannot listen on port \(port): \(error)")
    }
    FileHandle.standardError.write(Data("telegram-mcp \(TelegramMCPVersion.build): serving \(address.resource) on port \(port)\n".utf8))
    // Runs until stopped (the menu bar app ends it when remote access is turned off).
    signal(SIGTERM, SIG_IGN)
    let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    termination.setEventHandler {
        listener.stop()
        exit(0)
    }
    termination.resume()
    while true { try await Task.sleep(nanoseconds: 3_600_000_000_000) }
#endif

case "doctor":
    print(try await Doctor.report(settings: settings.current))

case "install", "uninstall":
    let me = URL(filePath: CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath().path
    let installer = ClientInstaller(serverPath: me)
    let target = rest.first ?? "all"
    let clients = target == "all" ? ClientInstaller.Client.allCases : ClientInstaller.Client.allCases.filter { $0.rawValue == target }
    guard !clients.isEmpty else { fail("usage: telegram-mcp \(command!) [claude-code | claude-desktop | all]") }
    for client in clients {
        if installer.status(client) == .clientMissing, target == "all" {
            print("\(client.displayName): not found, skipped")
            continue
        }
        do {
            if command == "install" {
                print("\(client.displayName): \(try installer.install(client))")
            } else {
                try installer.uninstall(client)
                print("\(client.displayName): removed")
            }
        } catch {
            print("\(client.displayName): \(error)")
        }
    }

case "tools-json":
    // Tool names and one-line descriptions, for the .mcpb manifest (see Scripts/make-mcpb.sh).
    let toolbox = TelegramToolbox(storeProvider: { _ in throw ToolError("not needed") }, settings: settings, activity: nil)
    let tools: [[String: String]] = toolbox.definitions.map { definition in
        let text = definition.tool.description ?? ""
        let first = text.firstIndex(of: ".").map { String(text[...$0]) } ?? text
        return ["name": definition.tool.name, "description": first.replacingOccurrences(of: "\n", with: " ")]
    }
    let data = try JSONSerialization.data(withJSONObject: tools, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))

case "skills":
    let installer = SkillInstaller()
    let action = rest.first ?? "list"
    let names = Set(rest.dropFirst())
    let selected = names.isEmpty ? SkillCatalog.all : SkillCatalog.all.filter { names.contains($0.name) }
    if !names.isEmpty, selected.count != names.count {
        fail("unknown skill; available: \(SkillCatalog.all.map(\.name).joined(separator: ", "))")
    }
    switch action {
    case "list":
        for skill in SkillCatalog.all {
            print("\(skill.name.padding(toLength: 26, withPad: " ", startingAt: 0)) \(installer.state(of: skill).rawValue.padding(toLength: 16, withPad: " ", startingAt: 0)) \(skill.summary)")
        }
    case "install":
        let done = try installer.install(selected)
        print("installed \(done.map(\.name).joined(separator: ", ")) into \(installer.directory.path)")
        let skipped = selected.filter { installer.state(of: $0) == .foreign }
        if !skipped.isEmpty { print("skipped (a different skill with that name exists): \(skipped.map(\.name).joined(separator: ", "))") }
    case "uninstall":
        let removed = try installer.uninstall(selected)
        print("removed \(removed.isEmpty ? "nothing" : removed.map(\.name).joined(separator: ", "))")
    case "export":
        guard rest.count >= 2 else { fail("usage: telegram-mcp skills export DIR") }
        let zips = try SkillInstaller.exportZips(SkillCatalog.all, to: URL(filePath: (rest[1] as NSString).expandingTildeInPath))
        for zip in zips { print(zip.path) }
    default:
        fail("usage: telegram-mcp skills [list | install [NAME]... | uninstall [NAME]... | export DIR]")
    }

case "call":
    guard let tool = rest.first else { fail("usage: telegram-mcp call <tool> [json]") }
    var parsed: [String: MCPValue]?
    if rest.count > 1 {
        guard let data = rest[1].data(using: .utf8), let value = try? JSONDecoder().decode([String: MCPValue].self, from: data) else {
            fail("arguments must be a JSON object")
        }
        parsed = value
    }
    let toolbox = TelegramToolbox(messenger: Program.messenger, settings: settings, readOnly: readOnly)
    let result = await toolbox.call(tool, arguments: parsed)
    toolbox.activity?.flush()
    for content in result.content {
        if case .text(let text, _, _) = content { print(text) }
    }
    exit(result.isError == true ? 1 : 0)

default:
    fail("unknown command \(command!)\n\n\(usage)")
}
