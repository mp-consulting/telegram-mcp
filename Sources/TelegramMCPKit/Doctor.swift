import Foundation
import MCP
import TelegramStore

public typealias MCPValue = MCP.Value

/// Environment checks shared by `telegram-mcp doctor` and the menu bar app.
public enum Doctor {
    public struct Check: Sendable, Identifiable {
        public enum State: Sendable { case ok, warning, failed }
        public var id: String { name }
        public var name: String
        public var state: State
        public var detail: String
    }

    /// Blocking reads and a socket call: always on the concurrent pool, whoever calls it.
    #if compiler(>=6.2)
    @concurrent
    #endif
    public static func checks(settings: Settings) async -> [Check] {
        var checks: [Check] = []
        let accounts = Accounts.list()
        for account in accounts {
            // One number: plain names. Several: each check says whose it is.
            let suffix = accounts.count > 1 ? " (\(account.label))" : ""
            var linked = false
            do {
                let status = try DaemonClient(account: account.id).call("status", [:], timeout: 5)
                let state = status["state"] as? String ?? "unknown"
                let detail = status["detail"] as? String
                let number = (status["phone"] as? String).flatMap { $0.isEmpty ? nil : "+" + $0 }
                switch state {
                case "connected":
                    linked = true
                    checks.append(Check(name: "Telegram" + suffix, state: .ok, detail: "connected" + (number.map { " as \($0)" } ?? "")))
                case "connecting":
                    linked = true
                    checks.append(Check(name: "Telegram" + suffix, state: .warning, detail: "linked, connecting" + (detail.map { " (\($0))" } ?? "")))
                case "refused": checks.append(Check(name: "Telegram" + suffix, state: .failed, detail: detail ?? "Telegram refused the connection"))
                default:
                    checks.append(
                        Check(
                            name: "Telegram" + suffix, state: .failed,
                            detail: "no phone linked" + (detail.map { " (\($0))" } ?? "") + ": open the app, or run `telegram-mcp link`, and scan the code"))
                }
            } catch {
                checks.append(Check(name: "Telegram" + suffix, state: .failed, detail: "the daemon is not running: open the Telegram MCP app, or run `telegram-mcp link`"))
            }

            do {
                let counts = try ChatStore(path: StorePaths.chatDatabase(for: account.id).path, readOnly: true).counts()
                var detail = "\(counts.messages.formatted()) messages in \(counts.chats.formatted()) chats"
                if let oldest = counts.oldest { detail += ", from \(Render.isoDate(oldest).prefix(10))" }
                checks.append(Check(name: "Local history" + suffix, state: counts.messages > 0 || !linked ? .ok : .warning, detail: detail))
            } catch {
                checks.append(Check(name: "Local history" + suffix, state: linked ? .failed : .warning, detail: "\(error)"))
            }
        }

        checks.append(keychainCheck())

        // The last day only: a server that died long ago is history, not a problem to fix.
        let stuck = ActivityLog().stuck().filter { Date().timeIntervalSince($0.date) < 86_400 }
        if !stuck.isEmpty {
            let lines = stuck.prefix(5).map { entry in
                let alive = kill(entry.pid, 0) == 0 ? "still running" : "server gone"
                return "\(entry.tool) since \(Render.isoDate(entry.date)) (pid \(entry.pid), \(alive))"
            }
            checks.append(
                Check(
                    name: "Unfinished calls", state: .warning,
                    detail: "\(stuck.count) started over 2 minutes ago and never finished: " + lines.joined(separator: "; ")))
        }

        checks.append(contentsOf: clientChecks(ActivityLog().recent(limit: 400)))

        let agent = ApprovalCenter().isAgentRunning()
        checks.append(
            Check(
                name: "Menu bar app", state: agent || settings.sendPolicy != .confirm ? .ok : .failed,
                detail: agent ? "running" : (settings.sendPolicy == .confirm ? "not running, but send policy needs it for approvals" : "not running")))
        checks.append(
            Check(
                name: "Settings", state: .ok,
                detail: "send policy \(settings.sendPolicy.rawValue), changes \(settings.allowChanges ? "allowed" : "off")"))
        return checks
    }

    /// The server build each client used last (from the activity log), and a warning when one used an older server
    /// than this one in the last hour.
    static func clientChecks(_ entries: [ActivityEntry], current: String = TelegramMCPVersion.current, now: Date = Date()) -> [Check] {
        let week = entries.filter { now.timeIntervalSince($0.date) < 7 * 86_400 }
        let versions = ActivityEntry.serverVersions(in: week)
        guard !versions.isEmpty else { return [] }
        var checks = [
            Check(
                name: "Clients", state: .ok,
                detail: versions.map { "\($0.client): \($0.version ?? "?") (\(Render.isoDate($0.date)))" }.joined(separator: "; "))
        ]
        let older = ActivityEntry.clientsOnOlderServer(in: week, current: current, now: now)
        if !older.isEmpty {
            checks.append(
                Check(
                    name: "Older server", state: .warning,
                    detail: older.map { "\($0.client) ran \($0.version ?? "an older version")" }.joined(separator: ", ")
                        + " in the last hour, older than \(current). Restart it, and check which server it starts."))
        }
        return checks
    }

    /// Where the approval key is. A release build loads it; other builds only look, so a check never brings up a
    /// Keychain prompt.
    static func keychainCheck() -> Check {
        guard KeychainSecret.claimsSharedGroup else {
            let present = KeychainSecret.inLoginKeychain(service: SigningKey.service, account: SigningKey.account)
            return Check(
                name: "Keychain", state: .ok,
                detail: "login Keychain (this build is not the app's), " + (present ? "approval key present" : "no key yet"))
        }
        do {
            _ = try SigningKey.fromKeychain()
            return Check(name: "Keychain", state: .ok, detail: "approval key in the app's shared Keychain group")
        } catch {
            return Check(name: "Keychain", state: .failed, detail: "\(error)")
        }
    }

    public static func report(settings: Settings) async throws -> String {
        await checks(settings: settings).map { check -> String in
            let mark =
                switch check.state {
                case .ok: "✓"
                case .warning: "!"
                case .failed: "✗"
                }
            return "\(mark) \(check.name): \(check.detail)"
        }.joined(separator: "\n")
    }
}
