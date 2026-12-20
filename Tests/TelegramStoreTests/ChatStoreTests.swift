import Foundation
import Testing

@testable import TelegramStore

@Suite struct ChatStoreTests {
    let anna = "user:1001"
    let ben = "user:1002"
    let me = "user:1009"
    let family = "chat:500"

    func makeStore() throws -> ChatStore {
        let path = NSTemporaryDirectory() + "tg-store-\(UUID().uuidString)/chats.sqlite"
        let store = try ChatStore(path: path, readOnly: false)
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        try store.write { db in
            try db.upsertContact(anna, savedName: "Anna Müller", pushName: "anna", phone: "33600000001")
            try db.upsertContact(ben, pushName: "Ben", username: "ben_m", phone: "33600000002")
            try db.saveGroup(
                family, subject: "Famille", topic: "Dimanche", owner: anna, created: start, isAnnouncement: false,
                members: [(anna, true), (ben, false), (me, false)])
            try db.saveMessage(MessageRecord(chat: anna, id: "A1", sender: anna, isFromMe: false, date: start, kind: "text", text: "Dîner chez moi samedi ?"), live: true)
            var reply = MessageRecord(chat: anna, id: "A2", sender: me, isFromMe: true, date: start + 60, kind: "text", text: "Avec plaisir")
            reply.quotedID = "A1"
            reply.status = .sent
            try db.saveMessage(reply, live: true)
            var file = MessageRecord(chat: family, id: "G1", sender: ben, isFromMe: false, date: start + 120, kind: "document", text: "le contrat")
            file.attachment = Attachment(kind: "document", mimetype: "application/pdf", fileName: "contrat-location.pdf", size: 2048, seconds: nil, isVoiceNote: false, localPath: nil)
            file.mediaReference = Data([1, 2, 3])
            try db.saveMessage(file, live: true)
            try db.saveMessage(MessageRecord(chat: family, id: "G2", sender: anna, isFromMe: false, date: start + 180, kind: "text", text: "Merci Ben, https://example.com/plan"), live: true)
        }
        return store
    }

    @Test func chatsAreNamedAndOrdered() throws {
        let store = try makeStore()
        let chats = try store.chats(withLastMessage: true)
        #expect(chats.map(\.name) == ["Famille", "Anna Müller"])
        #expect(chats[0].unread == 2)
        #expect(chats[0].lastMessage?.id == "G2")
        #expect(chats[0].lastMessage?.senderName == "Anna Müller")
        #expect(try store.chats(matching: "muller").map(\.peer) == [anna])
        #expect(try store.chats(kind: .group).count == 1)
        #expect(try store.chats(matching: "0000 0001").map(\.peer) == [anna])
    }

    @Test func eventsAreReadWithTheChatButNotSearched() throws {
        let store = try makeStore()
        try store.write { db in
            try db.saveMessage(
                MessageRecord(chat: anna, id: "A3", sender: anna, isFromMe: false, date: Date(timeIntervalSince1970: 1_780_000_600), kind: "system", text: "call"),
                live: true)
        }
        var query = MessageQuery()
        query.chat = anna
        #expect(try store.messages(query).map(\.id) == ["A2", "A1"])
        query.includeEvents = true
        #expect(try store.messages(query).map(\.id) == ["A3", "A2", "A1"])
        #expect(try store.chats(matching: "anna", withLastMessage: true).first?.lastMessage?.id == "A3")
        #expect(try store.chats(matching: "anna", withLastMessage: true, lastMessageIsEvent: false).first?.lastMessage?.id == "A2")
    }

    @Test func theAccountIsNamedByItsOwnContact() throws {
        let store = try makeStore()
        #expect(store.ownIdentity.name == nil)
        try store.setMeta("own_peer", me)
        try store.write { try $0.upsertContact(me, pushName: "Camille", username: "camille_m") }
        #expect(store.ownIdentity.name == "Camille")
        #expect(store.ownIdentity.username == "camille_m")
    }

    @Test func searchFoldsAccentsAndFindsFileNames() throws {
        let store = try makeStore()
        var query = MessageQuery()
        query.text = "diner"
        #expect(try store.messages(query).map(\.id) == ["A1"])
        query.text = "contrat loc"
        #expect(try store.messages(query).map(\.id) == ["G1"])
        query.text = "\"merci ben\""
        #expect(try store.messages(query).map(\.id) == ["G2"])
        query.text = nil
        query.kinds = ["link"]
        #expect(try store.messages(query).map(\.id) == ["G2"])
        query.kinds = ["media"]
        #expect(try store.messages(query).first?.attachment?.fileName == "contrat-location.pdf")
        query.kinds = []
        query.sender = anna
        #expect(try store.messages(query).map(\.id) == ["G2", "A1"])
        query.sender = nil
        query.fromMe = true
        #expect(try store.messages(query).map(\.id) == ["A2"])
        #expect(try store.mediaReference(chat: family, id: "G1") == Data([1, 2, 3]))
    }

    @Test func editsDeletionsReactionsAndStatus() throws {
        let store = try makeStore()
        try store.write { db in
            try db.applyEdit(chat: anna, id: "A1", text: "Dîner dimanche ?")
            try db.applyReaction(chat: anna, messageID: "A1", sender: me, emoji: "👍", date: Date())
            try db.raiseStatus(chat: nil, ids: ["A2"], to: .read)
            try db.raiseStatus(chat: anna, ids: ["A2"], to: .delivered)
            try db.applyRevoke(chat: family, id: "G2")
        }
        let edited = try #require(try store.message(chat: anna, id: "A1"))
        #expect(edited.isEdited)
        #expect(edited.text == "Dîner dimanche ?")
        #expect(edited.reactions.map(\.emoji) == ["👍"])
        #expect(try store.message(chat: anna, id: "A2")?.status == .read)
        #expect(try store.message(chat: family, id: "G2")?.isDeleted == true)
        var query = MessageQuery()
        query.text = "samedi"
        #expect(try store.messages(query).isEmpty)
        query.text = "dimanche"
        #expect(try store.messages(query).count == 1)
        query.text = "merci"
        #expect(try store.messages(query).isEmpty)
    }

    @Test func duplicatesAreIgnoredAndContextIsOrdered() throws {
        let store = try makeStore()
        let again = try store.write { db in
            try db.saveMessage(MessageRecord(chat: anna, id: "A1", sender: anna, isFromMe: false, date: Date(), kind: "text", text: "other"), live: true)
        }
        #expect(!again)
        #expect(try store.chat(anna)?.unread == 0)  // answering a chat reads it
        #expect(try store.context(chat: anna, id: "A2", before: 5, after: 5).map(\.id) == ["A1", "A2"])
        #expect(try store.counts().messages == 4)
    }

    @Test func contactsAndGroups() throws {
        let store = try makeStore()
        #expect(try store.contacts(matching: "ann").map(\.peer) == [anna])
        #expect(try store.contacts(matching: "+33 6 00 00 00 02").map(\.peer) == [ben])
        #expect(try store.contacts(matching: "0600000002").map(\.peer) == [ben])
        let group = try #require(try store.group(family))
        #expect(group.subject == "Famille")
        #expect(group.members.first?.name == "Anna Müller")
        #expect(group.members.first?.isAdmin == true)
        #expect(group.members.contains { $0.name == "User 1009" })
        #expect(try store.contacts(matching: "@ben_m").map(\.peer) == [ben])
        #expect(store.peer(forUsername: "Ben_M") == ben)
        #expect(store.phone(of: ben) == "33600000002")
    }

    @Test func readOnlyReadsWhatTheWriterWrote() throws {
        let store = try makeStore()
        let reader = try ChatStore(path: store.path, readOnly: true)
        #expect(try reader.counts().messages == 4)
        try store.write { db in
            try db.saveMessage(MessageRecord(chat: anna, id: "A3", sender: anna, isFromMe: false, date: Date(), kind: "text", text: "encore"))
        }
        #expect(try reader.counts().messages == 5)
        #expect(throws: (any Error).self) { try ChatStore(path: "/nonexistent/x.sqlite", readOnly: true) }
    }

    @Test func leavingAGroupDropsTheMembership() throws {
        let store = try makeStore()
        let other = "chat:501"
        try store.write { try $0.saveGroup(other, subject: "Travail", topic: nil, owner: anna, created: nil, isAnnouncement: false, members: [(anna, true), (me, false)]) }
        func groupsOfMe() throws -> Int { try store.groups(with: me).count }
        #expect(try groupsOfMe() == 2)
        try store.write { try $0.keepMemberships(of: me, to: [family]) }
        #expect(try groupsOfMe() == 1)
        #expect(try store.group(other)?.members.map(\.peer) == [anna])
        try store.write { try $0.removeGroupMember(group: family, member: me) }
        #expect(try groupsOfMe() == 0)
    }

    @Test func theAddressBookNameWinsAndCanBeTakenAway() throws {
        let store = try makeStore()
        try store.write { try $0.setSavedName(ben, "Benoît Martin") }
        #expect(store.contactName(ben) == "Benoît Martin")
        try store.write { try $0.setSavedName(ben, nil) }
        #expect(store.contactName(ben) == "Ben")
        try store.write { try $0.setSavedName("user:1042", "Nouvelle") }
        #expect(store.contactName("user:1042") == "Nouvelle")
        // Taking a name from someone never stored leaves no empty contact behind.
        let before = try store.contacts(limit: 500).count
        try store.write { try $0.setSavedName("user:1077", nil) }
        #expect(try store.contacts(limit: 500).count == before)
    }
}

@Suite struct ChangeAuthorTests {
    @Test func onlyTheAuthorEditsAndOnlyAuthorOrAdminDeletes() throws {
        let store = try ChatStore(path: NSTemporaryDirectory() + "authors-\(UUID().uuidString)/chats.sqlite", readOnly: false)
        let group = "channel:900"
        let (ann, bob, eve) = ("user:111", "user:222", "user:333")
        try store.write { db in
            try db.saveGroup(group, subject: "G", topic: nil, owner: ann, created: nil, isAnnouncement: false, members: [(ann, true), (bob, false), (eve, false)])
            for id in ["M1", "M2", "M3"] {
                try db.saveMessage(MessageRecord(chat: group, id: id, sender: bob, isFromMe: false, date: Date(), kind: "text", text: "original"))
            }
            try db.applyEdit(chat: group, id: "M1", text: "forged", from: eve)
            try db.applyRevoke(chat: group, id: "M1", from: eve)
            try db.applyEdit(chat: group, id: "M2", text: "corrected", from: bob)
            try db.applyRevoke(chat: group, id: "M3", from: ann)
        }
        #expect(try store.message(chat: group, id: "M1")?.text == "original")
        #expect(try store.message(chat: group, id: "M1")?.isDeleted == false)
        #expect(try store.message(chat: group, id: "M2")?.text == "corrected")
        #expect(try store.message(chat: group, id: "M3")?.isDeleted == true)
    }
}
