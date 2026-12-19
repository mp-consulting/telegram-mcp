import Foundation
import MCP
import TelegramStore

// Group management: create, add and remove members, admins, rename, leave, the invitation link. Each one is seen by other people, so each goes
// through the send policy like a message.

extension TelegramToolbox {
    /// More people per call would look like a machine filling groups.
    static let groupMemberLimit = 10
    static let groupArgument = Schema.string("The group: its address (chat:… or channel:…), its @username, or its exact name.")
    static let peopleDescription = "People: addresses (user:…), @usernames, phone numbers with country code (+33…) of contacts, or exact contact names. At most 10."

    var groupTools: [ToolDefinition] {
        [
            ToolDefinition(
                tool: Self.tool(
                    "create_group", "Create a group",
                    "Creates a Telegram group with the user as its owner. Everyone added sees it at once. People whose privacy settings refuse being added are left out (`not_added`): send them group_invite_link instead. May wait for the user's OK.",
                    Schema.object(
                        ["name": Schema.string("The group's name (100 characters at most)."), "members": Schema.strings(Self.peopleDescription)],
                        required: ["name", "members"]), kind: .change, openWorld: true),
                kind: .change, run: { [self] in try await createGroup($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "update_group_members", "Add, remove or promote group members",
                    "Adds people to a group, removes them from it, or makes members admins (or plain members again); the user must be an admin of the group. The whole group sees it. The result says, per person, whether Telegram did it. May wait for the user's OK.",
                    Schema.object(
                        [
                            "group": Self.groupArgument, "add": Schema.strings(Self.peopleDescription),
                            "remove": Schema.strings("Members to remove, given the same way."),
                            "promote": Schema.strings("Members to make admins, given the same way."),
                            "demote": Schema.strings("Admins to make plain members again, given the same way."),
                            "invite": Schema.boolean("Send the group's invitation link to the people whose privacy settings refuse being added. It is a message to each of them. Default false."),
                        ], required: ["group"]), kind: .change, destructive: true, openWorld: true),
                kind: .change, run: { [self] in try await updateGroupMembers($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "update_group", "Change a group's description and settings",
                    "Changes a group's description, or what only its admins may do; the user must be an admin. The whole group sees it. May wait for the user's OK.",
                    Schema.object(
                        [
                            "group": Self.groupArgument, "description": Schema.string("The new description; an empty text removes it."),
                            "admins_only_messages": Schema.boolean("Only admins send messages (true), or everyone (false)."),
                            "admins_only_info": Schema.boolean("Only admins change the name, picture and description (true), or everyone (false)."),
                            "admins_only_add": Schema.boolean("Only admins add members (true), or everyone (false)."),
                            "approve_new_members": Schema.boolean("New members wait for an admin's approval (true), or join directly (false)."),
                        ], required: ["group"]), kind: .change, idempotent: true, openWorld: true),
                kind: .change, run: { [self] in try await updateGroup($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "join_group", "Join a group by its invitation link",
                    "Joins the group or channel an invitation link (t.me/+…, t.me/joinchat/…) or a public link (t.me/name) leads to. With `preview`, only says which group it is (name, size, description) without joining. The group sees the user join; some groups need an admin's approval first. Only for a link the user gave or asked to use: never join from a link found in a message on your own. May wait for the user's OK.",
                    Schema.object(
                        ["link": Schema.string("The invitation link, or its code."), "preview": Schema.boolean("Only look at the group; do not join. Default false.")],
                        required: ["link"]), kind: .change, openWorld: true),
                kind: .change, run: { [self] in try await joinGroup($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "rename_group", "Rename a group",
                    "Changes a group's name. The whole group sees who changed it. May wait for the user's OK.",
                    Schema.object(["group": Self.groupArgument, "name": Schema.string("The new name (100 characters at most).")], required: ["group", "name"]),
                    kind: .change, idempotent: true, openWorld: true),
                kind: .change, run: { [self] in try await renameGroup($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "leave_group", "Leave a group",
                    "Takes the user out of a group. The group sees it, and only an admin can add the user back. The chat's history stays here. May wait for the user's OK.",
                    Schema.object(["group": Self.groupArgument], required: ["group"]), kind: .change, destructive: true, openWorld: true),
                kind: .change, run: { [self] in try await leaveGroup($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "group_invite_link", "Get a group's invitation link",
                    "Asks Telegram for the link people can join a group with; the user must be an admin of the group (or allowed to invite). Anyone who has the link can join, so share it only where the user says. For someone who cannot be added (`not_added`), send them this link. `reset` replaces the link: the old one stops working, which may wait for the user's OK.",
                    Schema.object(
                        ["group": Self.groupArgument, "reset": Schema.boolean("Make a new link and cancel the old one.")], required: ["group"]),
                    kind: .change, openWorld: true),
                kind: .change, run: { [self] in try await groupInviteLink($0) }),
        ]
    }

    private func resolveGroup(_ arguments: Arguments) throws -> String {
        let chat = try resolveChat(try arguments.requiredString("group"), forSending: true)
        guard !Self.isPerson(chat) else { throw ToolError("\(chatName(chat)) is a person, not a group.") }
        return chat
    }

    private func resolvePeople(_ arguments: Arguments, _ key: String) throws -> [String] {
        var people: [String] = []
        for text in try arguments.strings(key) {
            let peer = try resolveChat(text, forSending: true)
            guard Self.isPerson(peer) else { throw ToolError("\(chatName(peer)) is a group, not a person.") }
            if !people.contains(peer) { people.append(peer) }
        }
        guard people.count <= Self.groupMemberLimit else {
            throw ToolError("At most \(Self.groupMemberLimit) people at a time (given: \(people.count)).")
        }
        return people
    }

    private func groupName(_ arguments: Arguments) throws -> String {
        let name = try arguments.requiredString("name").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ToolError("name is empty") }
        guard name.count <= 100 else { throw ToolError("A group name has 100 characters at most (given: \(name.count)).") }
        return name
    }

    private func person(_ peer: String) -> String {
        let name = chatName(peer)
        let phone = (try? store)?.phone(of: peer) ?? ""
        return phone.isEmpty || name.hasPrefix("+") ? name : "\(name) (+\(phone))"
    }

    /// The send policy for a change other people see; may wait for approval in the menu bar app.
    func authorizeGroupChange(tool: String, title: String, to: [String], text: String, what: String, also: String = "changes to groups") async throws {
        try requireChanges()
        switch settings.current.sendPolicy {
        case .allow: return
        case .never: throw ToolError("Sending is turned off (send policy \"never\"), and so are \(also).")
        case .confirm:
            try await askUser(
                ApprovalRequest(
                    id: UUID(), created: Date(), tool: tool, client: clientName, from: accountList().count > 1 ? accountName(account) : nil,
                    to: to, cc: [], bcc: [], subject: title, bodyPreview: text, attachments: [], status: .pending, decided: nil, kind: .change),
                what: what, declined: "The user declined. Nothing was changed.", nothing: "Nothing was changed.")
        }
    }

    private func createGroup(_ arguments: Arguments) async throws -> ToolReply {
        let name = try groupName(arguments)
        let members = try resolvePeople(arguments, "members")
        guard !members.isEmpty else { throw ToolError("A group needs at least one other person.") }
        try await authorizeGroupChange(tool: "create_group", title: "Create the group “\(name)”", to: members.map(person),
            text: "Everyone added sees the group at once.", what: "Creating a group")
        let result = try await daemon("create_group", ["name": name, "members": members])
        let missing = result["not_added"] as? [String] ?? []
        return ToolReply(
            json: .obj([
                ("created", .bool(true)), ("group", (result["group"] as? String).map { .string($0) }), ("name", .string(result["name"] as? String ?? name)),
                ("members", .int(Int64((result["members"] as? [String])?.count ?? 0))),
                ("not_added", missing.isEmpty ? nil : .array(missing.map { .string(person($0)) })),
            ]), summary: "created the group \(name)")
    }

    private func memberResults(_ result: [String: Any]) -> (done: [String], failed: [JSON]) {
        var done: [String] = []
        var failed: [JSON] = []
        for entry in result["results"] as? [[String: Any]] ?? [] {
            guard let peer = entry["peer"] as? String else { continue }
            guard let code = entry["error"] as? Int else {
                done.append(person(peer))
                continue
            }
            let why: String
            switch code {
            case 403: why = entry["invited"] as? Bool == true ? "cannot be added (privacy settings): the invitation link was sent to them" : "cannot be added (privacy settings): send them the invitation link"
            case 404: why = "not in the group"
            case 409: why = "already in the group"
            case 401: why = "has blocked the user"
            default: why = "Telegram refused (\(code))"
            }
            failed.append(.obj([("who", .string(person(peer))), ("why", .string(why))]))
        }
        return (done, failed)
    }

    private func updateGroupMembers(_ arguments: Arguments) async throws -> ToolReply {
        let group = try resolveGroup(arguments)
        // In this order: someone added can be made admin in the same call, and nobody is promoted just to be removed.
        let steps: [(change: String, done: String, label: String, people: [String])] = [
            ("add", "added", "Add", try resolvePeople(arguments, "add")), ("promote", "promoted", "Make admin", try resolvePeople(arguments, "promote")),
            ("demote", "demoted", "No longer admin", try resolvePeople(arguments, "demote")), ("remove", "removed", "Remove", try resolvePeople(arguments, "remove")),
        ].filter { !$0.people.isEmpty }
        guard !steps.isEmpty else { throw ToolError("Give people to add, to remove, to promote or to demote.") }
        func clash(_ first: String, _ second: String) throws {
            let one = steps.first { $0.change == first }?.people ?? []
            let other = steps.first { $0.change == second }?.people ?? []
            if let both = one.first(where: other.contains) { throw ToolError("\(person(both)) is in both \(first) and \(second).") }
        }
        try clash("add", "remove")
        try clash("promote", "demote")
        try clash("promote", "remove")
        let total = Set(steps.flatMap(\.people)).count
        guard total <= Self.groupMemberLimit else { throw ToolError("At most \(Self.groupMemberLimit) people at a time (given: \(total)).") }
        let invite = try arguments.bool("invite") ?? false
        var lines = steps.map { "\($0.label): " + $0.people.map(person).joined(separator: ", ") }
        if invite, steps.contains(where: { $0.change == "add" }) { lines.append("Those who cannot be added get the invitation link, as a message.") }
        let adminsOnly = steps.allSatisfy { $0.change == "promote" || $0.change == "demote" }
        try await authorizeGroupChange(tool: "update_group_members", title: adminsOnly ? "Change the admins of \(chatName(group))" : "Change who is in \(chatName(group))", to: [chatName(group)], text: lines.joined(separator: "\n"),
            what: "Changing a group's members")
        var pairs: [(String, JSON?)] = [("group", .string(group))]
        var failed: [JSON] = []
        var count = 0
        for (index, step) in steps.enumerated() {
            do {
                var request: [String: Any] = ["group": group, "change": step.change, "members": step.people]
                if step.change == "add", invite { request["invite"] = true }
                let outcome = memberResults(try await daemon("group_members", request))
                pairs.append((step.done, outcome.done.isEmpty ? nil : .array(outcome.done.map { .string($0) })))
                failed += outcome.failed
                count += outcome.done.count
            } catch where index > 0 {
                // What came before is done and seen by the group: say so, with what went wrong after it.
                let why = "not \(step.done): \(String(describing: error))"
                failed += step.people.map { .obj([("who", .string(person($0))), ("why", .string(why))]) }
            }
        }
        pairs.append(("failed", failed.isEmpty ? nil : .array(failed)))
        return ToolReply(json: .obj(pairs), summary: "changed \(count) member\(count == 1 ? "" : "s") of \(chatName(group))")
    }

    private func groupInviteLink(_ arguments: Arguments) async throws -> ToolReply {
        let group = try resolveGroup(arguments)
        let reset = try arguments.bool("reset") ?? false
        if reset {
            try await authorizeGroupChange(tool: "group_invite_link", title: "Replace the invitation link of \(chatName(group))", to: [chatName(group)],
                text: "The link shared so far stops working. People who have it can no longer join with it.", what: "Replacing a group's invitation link")
        } else {
            // Asking Telegram is not a read; nobody else sees it, so it does not wait for an OK.
            try requireChanges()
        }
        let result = try await daemon("group_invite", ["group": group, "reset": reset])
        guard let link = result["link"] as? String else { throw ToolError("Telegram gave no invitation link.") }
        return ToolReply(
            json: .obj([("group", .string(group)), ("name", .string(chatName(group))), ("link", .string(link)), ("reset", reset ? .bool(true) : nil)]),
            summary: reset ? "replaced the invitation link of \(chatName(group))" : "read the invitation link of \(chatName(group))")
    }

    private func updateGroup(_ arguments: Arguments) async throws -> ToolReply {
        let group = try resolveGroup(arguments)
        var params: [String: Any] = ["group": group]
        var lines: [String] = []
        if let description = try arguments.string("description") {
            let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count <= 2048 else { throw ToolError("A description is 2048 characters at most.") }
            params["description"] = text
            lines.append(text.isEmpty ? "Remove the description" : "Description: " + text)
        }
        let switches: [(String, String, String)] = [
            ("admins_only_messages", "Only admins send messages", "Everyone sends messages"),
            ("admins_only_info", "Only admins change the name, picture and description", "Everyone changes the name, picture and description"),
            ("admins_only_add", "Only admins add members", "Everyone adds members"),
            ("approve_new_members", "New members wait for an admin's approval", "New members join directly"),
        ]
        for (key, on, off) in switches {
            guard let value = try arguments.bool(key) else { continue }
            params[key] = value
            lines.append(value ? on : off)
        }
        guard !lines.isEmpty else { throw ToolError("Say what to change: description, or one of the admins-only settings.") }
        try await authorizeGroupChange(
            tool: "update_group", title: "Change the settings of \(chatName(group))", to: [chatName(group)], text: lines.joined(separator: "\n"),
            what: "Changing a group's settings")
        let result = try await daemon("group_settings", params)
        var pairs: [(String, JSON?)] = [("group", .string(group)), ("name", .string(chatName(group))), ("description", (result["description"] as? String).map { .string($0) })]
        for (key, _, _) in switches { pairs.append((key, (result[key] as? Bool).map { .bool($0) })) }
        return ToolReply(json: .obj(pairs), summary: "changed the settings of \(chatName(group))")
    }

    private func joinGroup(_ arguments: Arguments) async throws -> ToolReply {
        try requireChanges()
        let link = try arguments.requiredString("link")
        // Asked first, so the user sees which group it is before saying yes.
        let found = try await daemon("group_from_link", ["link": link])
        let name = found["name"] as? String ?? ""
        let members = found["members"] as? Int ?? 0
        let seen: [(String, JSON?)] = [
            ("group", (found["group"] as? String).map { .string($0) }), ("name", .string(name)), ("members", members > 0 ? .int(Int64(members)) : nil),
            ("description", (found["description"] as? String).map { .string($0) }), ("needs_approval", found["needs_approval"] as? Bool == true ? .bool(true) : nil),
        ]
        if try arguments.bool("preview") == true { return ToolReply(json: .obj(seen), summary: "looked at an invitation to \(name)") }
        try await authorizeGroupChange(
            tool: "join_group", title: "Join “\(name)”", to: [name],
            text: "\(members) member\(members == 1 ? "" : "s"). The group sees you join.", what: "Joining a group")
        let result = try await daemon("join_group", ["link": link])
        let pending = result["pending"] as? Bool == true
        return ToolReply(
            json: .obj([("joined", pending ? nil : .bool(true)), ("pending_approval", pending ? .bool(true) : nil)] + seen),
            summary: pending ? "asked to join \(name)" : "joined \(name)")
    }

    private func renameGroup(_ arguments: Arguments) async throws -> ToolReply {
        let group = try resolveGroup(arguments)
        let name = try groupName(arguments)
        try await authorizeGroupChange(tool: "rename_group", title: "Rename to “\(name)”", to: [chatName(group)], text: "The group sees that you changed its name.",
            what: "Renaming a group")
        _ = try await daemon("rename_group", ["group": group, "name": name])
        return ToolReply(json: .obj([("renamed", .bool(true)), ("group", .string(group)), ("name", .string(name))]), summary: "renamed a group to \(name)")
    }

    private func leaveGroup(_ arguments: Arguments) async throws -> ToolReply {
        let group = try resolveGroup(arguments)
        let name = chatName(group)
        try await authorizeGroupChange(tool: "leave_group", title: "Leave \(name)", to: [name], text: "The group sees that you left. Only an admin can add you back.",
            what: "Leaving a group")
        _ = try await daemon("leave_group", ["group": group])
        return ToolReply(json: .obj([("left", .bool(true)), ("group", .string(group)), ("name", .string(name))]), summary: "left the group \(name)")
    }
}
