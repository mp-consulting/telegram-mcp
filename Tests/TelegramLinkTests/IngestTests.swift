import Foundation
import MTProto
import Testing

@testable import TelegramLink
@testable import TelegramStore

/// What the daemon files from Telegram's answers, on made-up TL objects (no connection).
@Suite struct IngestTests {
    let chats: ChatStore
    let session: SessionStore
    let ingest: Ingest

    init() throws {
        let folder = NSTemporaryDirectory() + "tg-ingest-\(UUID().uuidString)"
        chats = try ChatStore(path: folder + "/chats.sqlite", readOnly: false)
        session = try SessionStore(path: folder + "/session.sqlite")
        ingest = Ingest(chats: chats, session: session, own: "user:1")
    }

    static func user(_ id: Int64, _ first: String, username: String? = nil, phone: String? = nil, contact: Bool = false) -> TLObject {
        var fields: [String: TLValue] = ["id": .long(id), "access_hash": .long(id * 7), "first_name": .string(first)]
        if let username { fields["username"] = .string(username) }
        if let phone { fields["phone"] = .string(phone) }
        if contact { fields["contact"] = true }
        return TLObject("user", fields)
    }

    static func message(_ id: Int32, in peer: TLObject, from: Int64?, text: String, out: Bool = false, date: Int32 = 1_780_000_000) -> TLObject {
        var fields: [String: TLValue] = ["id": .int(id), "peer_id": peer.value, "date": .int(date), "message": .string(text)]
        if let from { fields["from_id"] = TLObject("peerUser", ["user_id": .long(from)]).value }
        if out { fields["out"] = true }
        return TLObject("message", fields)
    }

    @Test func usersAndChannelsAreNamedAndReachable() throws {
        let channel = TLObject("channel", ["id": .long(77), "access_hash": .long(99), "title": "Lisboa Agenda", "username": "lisboa_agenda", "broadcast": true])
        try ingest.entities(users: [Self.user(42, "Léa", username: "lea_f", phone: "33655500101", contact: true)], chats: [channel])
        #expect(chats.contactName("user:42") == "Léa")
        #expect(chats.phone(of: "user:42") == "33655500101")
        #expect(chats.peer(forUsername: "LEA_F") == "user:42")
        #expect(session.accessHash("user:42") == 294)
        #expect(ingest.inputPeer("channel:77")?.long("access_hash") == 99)
        #expect(ingest.inputPeer("user:1")?.name == "inputPeerSelf")
        #expect(try chats.chat("channel:77")?.kind == .channel)
        #expect(try chats.chat("channel:77")?.name == "Lisboa Agenda")
        // A "min" copy does not replace the full access hash.
        var min = Self.user(42, "Léa").fields
        min["min"] = true
        min["access_hash"] = .long(5)
        try ingest.entities(users: [TLObject("user", min)], chats: [])
        #expect(session.accessHash("user:42") == 294)
    }

    @Test func messagesRepliesAndMediaAreStored() throws {
        let lea = TLObject("peerUser", ["user_id": .long(42)])
        var reply = Self.message(11, in: lea, from: 1, text: "Avec plaisir", out: true).fields
        reply["reply_to"] = TLObject("messageReplyHeader", ["reply_to_msg_id": .int(10)]).value
        let photo = TLObject(
            "photo",
            ["id": .long(5), "access_hash": .long(6), "file_reference": .bytes(Data([1, 2])), "dc_id": .int(4),
             "sizes": [TLObject("photoSize", ["type": "m", "w": 320, "h": 240, "size": 1000]).value, TLObject("photoSize", ["type": "y", "w": 1280, "h": 960, "size": 90000]).value]])
        var picture = Self.message(12, in: lea, from: 42, text: "").fields
        picture["media"] = TLObject("messageMediaPhoto", ["photo": photo.value]).value
        let added = try ingest.messages(
            [Self.message(10, in: lea, from: 42, text: "Dîner samedi ?"), TLObject("message", reply), TLObject("message", picture)], live: true)
        #expect(added == 3)
        let stored = try #require(try chats.message(chat: "user:42", id: "11"))
        #expect(stored.isFromMe)
        #expect(stored.quotedID == "10")
        let image = try #require(try chats.message(chat: "user:42", id: "12"))
        #expect(image.kind == "image")
        #expect(image.attachment?.size == 90000)
        let reference = try #require(try chats.mediaReference(chat: "user:42", id: "12"))
        let fields = try #require(try JSONSerialization.jsonObject(with: reference) as? [String: Any])
        let location = try #require(LinkDaemon.location(fields))
        #expect(location.name == "inputPhotoFileLocation")
        #expect(location.string("thumb_size") == "y")
        #expect(location.bytes("file_reference") == Data([1, 2]))
        // The same message again is not a new one.
        #expect(try ingest.messages([Self.message(10, in: lea, from: 42, text: "Dîner samedi ?")], live: true) == 0)
    }

    @Test func updatesEditDeleteAndRead() throws {
        let group = TLObject("peerChat", ["chat_id": .long(500)])
        try ingest.entities(users: [], chats: [TLObject("chat", ["id": .long(500), "title": "Famille", "participants_count": 3, "date": 1, "version": 1])])
        try ingest.messages([Self.message(20, in: group, from: 42, text: "Pizza ?"), Self.message(21, in: group, from: 43, text: "Oui")], live: true)
        #expect(try chats.chat("chat:500")?.unread == 2)
        var edited = Self.message(20, in: group, from: 42, text: "Sushi ?").fields
        edited["edit_date"] = .int(1_780_000_100)
        try ingest.update(TLObject("updateEditMessage", ["message": TLObject("message", edited).value, "pts": 3, "pts_count": 1]))
        #expect(try chats.message(chat: "chat:500", id: "20")?.text == "Sushi ?")
        try ingest.update(TLObject("updateReadHistoryInbox", ["peer": group.value, "max_id": 21, "still_unread_count": 0, "pts": 4, "pts_count": 1]))
        #expect(try chats.chat("chat:500")?.unread == 0)
        try ingest.update(TLObject("updateDeleteMessages", ["messages": [.int(21)], "pts": 5, "pts_count": 1]))
        #expect(try chats.message(chat: "chat:500", id: "21")?.isDeleted == true)
    }

    @Test func pollsKeepTheirCounts() throws {
        let group = TLObject("peerChat", ["chat_id": .long(500)])
        func text(_ string: String) -> TLValue { TLObject("textWithEntities", ["text": .string(string), "entities": []]).value }
        let poll = TLObject(
            "poll",
            ["id": .long(9), "question": text("Samedi ou dimanche ?"), "hash": .long(0),
             "answers": [TLObject("pollAnswer", ["text": text("Samedi"), "option": .bytes(Data([0]))]).value,
                         TLObject("pollAnswer", ["text": text("Dimanche"), "option": .bytes(Data([1]))]).value]])
        let results = TLObject("pollResults", ["results": [TLObject("pollAnswerVoters", ["option": .bytes(Data([1])), "voters": 2]).value]])
        var message = Self.message(30, in: group, from: 42, text: "").fields
        message["media"] = TLObject("messageMediaPoll", ["poll": poll.value, "results": results.value]).value
        try ingest.messages([TLObject("message", message)], live: false)
        let stored = try #require(try chats.poll(chat: "chat:500", id: "30"))
        #expect(stored.question == "Samedi ou dimanche ?")
        #expect(stored.options.map(\.count) == [0, 2])
        try ingest.update(
            TLObject("updateMessagePoll", ["poll_id": .long(9), "poll": poll.value, "results": TLObject("pollResults", ["results": [
                TLObject("pollAnswerVoters", ["option": .bytes(Data([0])), "voters": 1]).value, TLObject("pollAnswerVoters", ["option": .bytes(Data([1])), "voters": 3]).value,
            ]]).value]))
        #expect(try chats.poll(chat: "chat:500", id: "30")?.options.map(\.count) == [1, 3])
    }

    @Test func shortUpdatesBecomeMessages() throws {
        let short = TLObject("updateShortMessage", ["id": 40, "user_id": .long(42), "message": "Salut", "pts": 6, "pts_count": 1, "date": 1_780_000_000])
        try ingest.messages([LinkDaemon.message(fromShort: short, own: "user:1")], live: true)
        let stored = try #require(try chats.message(chat: "user:42", id: "40"))
        #expect(stored.sender == "user:42")
        #expect(!stored.isFromMe)
    }

    @Test func linksAreRecognized() {
        #expect(LinkDaemon.username(in: "@lisboa_agenda") == "lisboa_agenda")
        #expect(LinkDaemon.username(in: "https://t.me/lisboa_agenda/123") == "lisboa_agenda")
        #expect(LinkDaemon.username(in: "tg://resolve?domain=lisboa_agenda&post=4") == "lisboa_agenda")
        #expect(LinkDaemon.username(in: "https://t.me/+AbCdEf") == nil)
        #expect(LinkDaemon.username(in: "Léa") == nil)
        #expect(LinkDaemon.inviteHash(in: "https://t.me/+AbCdEf") == "AbCdEf")
        #expect(LinkDaemon.inviteHash(in: "t.me/joinchat/XyZ123") == "XyZ123")
        #expect(LinkDaemon.inviteHash(in: "tg://join?invite=Q1w2") == "Q1w2")
        #expect(LinkDaemon.inviteHash(in: "https://t.me/lisboa_agenda") == nil)
        #expect(LinkDaemon.mimeType("/tmp/a.PDF") == "application/pdf")
    }
}
