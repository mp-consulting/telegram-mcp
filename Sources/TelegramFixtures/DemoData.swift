import Foundation
import TelegramStore

/// A made-up account for tests, screenshots and the Linux build: no real person or message.
public enum DemoData {
    public static let me = "user:1000100"
    public static let lea = "user:1000101"
    public static let hugo = "user:1000102"
    public static let ines = "user:1000103"
    public static let marc = "user:1000104"
    public static let sofia = "user:1000105"
    public static let plumber = "user:1000106"
    public static let unknown = "user:1000107"
    public static let family = "chat:5000001"
    public static let trip = "channel:7000002"
    public static let building = "channel:7000003"
    public static let agenda = "channel:7000004"

    /// Fills an empty store. Dates count back from `now`, so "yesterday" stays yesterday.
    public static func populate(_ store: ChatStore, now: Date = Date()) throws {
        var counter = 0
        func id() -> String {
            counter += 1
            return String(100 + counter)
        }
        func ago(days: Double = 0, hours: Double = 0, minutes: Double = 0) -> Date {
            now.addingTimeInterval(-(days * 86400 + hours * 3600 + minutes * 60))
        }
        try store.setMeta("own_peer", me)
        try store.setMeta("own_phone", "33655500100")
        try store.write { db in
            try db.upsertContact(me, pushName: "Camille Martin", username: "camille_m", phone: "33655500100")
            try db.upsertContact(lea, savedName: "Léa Fontaine", pushName: "Léa", username: "lea_fontaine", phone: "33655500101")
            try db.upsertContact(hugo, savedName: "Hugo Besson", pushName: "Hugo B.", phone: "33655500102")
            try db.upsertContact(ines, savedName: "Inès Carvalho", pushName: "Inès", phone: "33655500103")
            try db.upsertContact(marc, savedName: "Marc Dubois (voisin)", pushName: "Marc", phone: "33655500104")
            try db.upsertContact(sofia, pushName: "Sofia Almeida", username: "sofia_almeida")
            try db.upsertContact(plumber, savedName: "Plomberie Renard", username: "plomberie_renard", phone: "33655500106")
            try db.upsertContact(unknown, pushName: "Tom")
            try db.saveGroup(
                family, subject: "Famille ❤️", topic: "Photos, anniversaires et dimanches", owner: lea, created: ago(days: 900), isAnnouncement: false,
                members: [(lea, true), (hugo, false), (ines, false), (me, true)])
            try db.saveGroup(
                trip, subject: "Lisbonne en mai", topic: nil, owner: me, created: ago(days: 40), isAnnouncement: false,
                members: [(sofia, false), (hugo, false), (ines, true), (me, true)])
            try db.saveGroup(
                building, subject: "Copro 12 rue des Lilas", topic: "Infos de l'immeuble uniquement", owner: marc, created: ago(days: 400),
                isAnnouncement: true, members: [(marc, true), (plumber, false), (me, false)])

            @discardableResult
            func say(
                _ chat: String, _ sender: String, _ text: String?, _ date: Date, kind: String = "text", file: Attachment? = nil, reply: String? = nil,
                status: Message.Status = .read, live: Bool = false
            ) throws -> String {
                let message = id()
                var record = MessageRecord(chat: chat, id: message, sender: sender, isFromMe: sender == me, date: date, kind: kind, text: text)
                record.attachment = file
                record.mediaReference = file == nil ? nil : Data("{}".utf8)
                record.quotedID = reply
                record.status = sender == me ? status : nil
                try db.saveMessage(record, live: live)
                return message
            }

            // Léa: dinner plans, answered.
            let dinner = try say(lea, lea, "Tu es libre samedi soir ? On fête les 30 ans de Paul 🎉", ago(days: 3, hours: 5))
            try say(lea, me, "Oui ! À quelle heure ?", ago(days: 3, hours: 4), reply: dinner)
            try say(lea, lea, "20h chez nous. Tu peux apporter le dessert ?", ago(days: 3, hours: 3))
            try say(lea, me, "Parfait, je prends un fraisier.", ago(days: 3, hours: 2))
            try db.applyReaction(chat: lea, messageID: dinner, sender: me, emoji: "🎉", date: ago(days: 3, hours: 4))
            try say(lea, lea, nil, ago(days: 1, hours: 6), kind: "image", file: Attachment(kind: "image", mimetype: "image/jpeg", size: 284_000))
            try say(lea, lea, "Le gâteau d'hier 😍 merci encore", ago(days: 1, hours: 6))

            // Hugo: he is waiting for an answer (unread).
            try say(hugo, me, "Tu as pu regarder le devis ?", ago(days: 6))
            try say(hugo, hugo, "Oui, je te l'envoie", ago(days: 5, hours: 20))
            try say(
                hugo, hugo, "Devis cuisine, version 2", ago(days: 5, hours: 20), kind: "document",
                file: Attachment(kind: "document", mimetype: "application/pdf", fileName: "devis-cuisine-v2.pdf", size: 412_300))
            try say(hugo, hugo, "Tu me dis si le montant te va ? Il me faut une réponse avant vendredi.", ago(hours: 5), live: true)
            try say(hugo, hugo, "Et le plan de travail en chêne est en option https://example.com/plan-chene", ago(hours: 5), live: true)

            // Inès: I wrote last, days ago.
            try say(ines, ines, "Je t'ai rendu ton livre ?", ago(days: 12))
            try say(ines, me, "Pas encore 😄 tu me le ramènes à Lisbonne ?", ago(days: 11), status: .read)
            try say(ines, me, "Au fait, tu as réservé le train pour l'aéroport ?", ago(days: 4), status: .delivered)

            // Sofia: a voice note and a location.
            try say(sofia, sofia, nil, ago(days: 2, hours: 3), kind: "audio", file: Attachment(kind: "audio", mimetype: "audio/ogg; codecs=opus", seconds: 42, isVoiceNote: true))
            var place = MessageRecord(chat: sofia, id: id(), sender: sofia, isFromMe: false, date: ago(days: 2, hours: 2), kind: "location", text: "Miradouro de Santa Luzia, Lisboa")
            place.latitude = 38.7118
            place.longitude = -9.1303
            try db.saveMessage(place)
            try say(sofia, me, "Obrigado ! On se retrouve là-bas à 18h.", ago(days: 2, hours: 1))

            // The plumber: an appointment.
            try say(plumber, me, "Bonjour, la chaudière fuit de nouveau. Vous pouvez passer cette semaine ?", ago(days: 8))
            try say(plumber, plumber, "Bonjour, jeudi 14h vous convient ?", ago(days: 7, hours: 20))
            try say(plumber, me, "Jeudi 14h c'est noté, merci.", ago(days: 7, hours: 19))
            try say(plumber, plumber, "Intervention terminée. Facture en pièce jointe.", ago(days: 5, hours: 2), kind: "document",
                file: Attachment(kind: "document", mimetype: "application/pdf", fileName: "facture-2031.pdf", size: 96_120))

            // Someone not in the address book.
            try say(unknown, unknown, "Hi! Is the bike still for sale?", ago(hours: 2), live: true)

            // Family group.
            try say(family, lea, "Dimanche midi chez maman, tout le monde vient ?", ago(days: 2, hours: 8))
            try say(family, hugo, "Présent !", ago(days: 2, hours: 7))
            try say(family, me, "Oui, j'apporte le vin", ago(days: 2, hours: 7))
            let photo = try say(family, ines, "Souvenir de l'été dernier", ago(days: 1, hours: 2), kind: "image", file: Attachment(kind: "image", mimetype: "image/jpeg", size: 1_240_000))
            try db.applyReaction(chat: family, messageID: photo, sender: lea, emoji: "❤️", date: ago(days: 1, hours: 1))
            try db.applyReaction(chat: family, messageID: photo, sender: hugo, emoji: "😂", date: ago(days: 1, hours: 1))
            try say(family, lea, "Qui peut passer prendre mamie à la gare à 11h ?", ago(minutes: 50), live: true)
            try say(family, hugo, "Pas moi, je travaille le matin", ago(minutes: 40), live: true)

            // Trip group.
            try say(trip, me, "Vols réservés : départ le 14 mai 7h10, retour le 18 à 21h45 ✈️", ago(days: 20))
            try say(trip, sofia, "Top ! Je vous attends à l'aéroport", ago(days: 20))
            try say(trip, ines, "J'ai trouvé un appartement à Alfama, 480 € les 4 nuits", ago(days: 15))
            try say(trip, hugo, "Parfait pour moi", ago(days: 15))
            let poll = MessageRecord(chat: trip, id: id(), sender: ines, isFromMe: false, date: ago(days: 9), kind: "poll", text: "Resto du premier soir ?\n• Fado et petiscos\n• Poisson grillé\n• Pizza")
            try db.saveMessage(poll)
            try db.savePoll(chat: trip, id: poll.id, selectable: 1, options: ["Fado et petiscos", "Poisson grillé", "Pizza"], counts: [3, 1, 0])
            try say(trip, me, "Fado pour moi", ago(days: 9))

            // Building group (admins only write), muted.
            try say(building, marc, "Coupure d'eau mardi de 9h à 12h pour travaux sur la colonne.", ago(days: 1, hours: 4), live: true)
            try say(building, marc, "Rappel : assemblée générale le 12 à 19h, salle du rez-de-chaussée.", ago(hours: 9), live: true)
            // A channel the account follows: posts from its admins only.
            try db.upsertChat(agenda, kind: .channel, name: "Lisboa Agenda")
            try db.upsertContact(agenda, pushName: "Lisboa Agenda", username: "lisboa_agenda")
            try say(agenda, agenda, "Ce week-end : Festas de Lisboa, marchés de Noël au Rossio et concert gratuit place du Commerce samedi 21h.", ago(days: 1, hours: 9))
            try say(agenda, agenda, "Musées gratuits le premier dimanche du mois, n'oubliez pas de réserver pour le MAAT.", ago(hours: 20), live: true)
            try db.upsertChat(building, mutedUntil: .some(now.addingTimeInterval(365 * 86400)))
            try db.upsertChat(lea, pinned: true)
            try db.upsertChat(plumber, archived: true)
        }
    }

    /// A store with the demo account, in a new folder.
    public static func makeStore(in folder: String = NSTemporaryDirectory() + "telegram-demo-\(UUID().uuidString)", now: Date = Date()) throws -> ChatStore {
        let store = try ChatStore(path: folder + "/chats.sqlite", readOnly: false)
        try populate(store, now: now)
        return store
    }
}
