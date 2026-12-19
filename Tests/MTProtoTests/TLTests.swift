import Foundation
import Testing

@testable import MTProto

@Suite struct TLTests {
    let coder = TLCoder()

    @Test func schemaLoads() {
        let schema = TLSchema.shared
        #expect(schema.constructors.count > 1500)
        #expect(schema.functions["messages.sendMessage"] != nil)
        #expect(schema.constructors["resPQ"]?.id == 0x0516_2463)
        #expect(schema.functions["invokeWithLayer"]?.params.last?.type == .query)
        #expect(TLSchema.layer >= 200)
    }

    @Test func encodesTheDocumentationRequest() throws {
        // req_pq_multi with the nonce from core.telegram.org/mtproto/samples-auth_key.
        let nonce = hex("3E0549828CCA27E966B301A48FECE2FC")
        let data = try coder.encode(TLObject("req_pq_multi", ["nonce": .int128(nonce)]))
        #expect(data.hexString == "f18e7ebe" + nonce.hexString)
    }

    @Test func stringsArePadded() throws {
        var writer = TLWriter()
        writer.string("abc")
        #expect(writer.data.hexString == "03616263")
        writer = TLWriter()
        writer.bytes(Data(count: 300))
        #expect(writer.data.count == 304)
        #expect(writer.data.prefix(4).hexString == "fe2c0100")
        var reader = TLReader(writer.data)
        #expect(try reader.bytes() == Data(count: 300))
        #expect(reader.remaining == 0)
    }

    @Test func flagsRoundTrip() throws {
        let request = TLObject(
            "messages.sendMessage",
            [
                "no_webpage": true, "peer": TLObject("inputPeerSelf").value, "message": "hello",
                "random_id": .long(42), "reply_to": TLObject("inputReplyToMessage", ["reply_to_msg_id": 7]).value,
            ])
        let data = try coder.encode(request)
        var reader = TLReader(data)
        let id = try reader.uint32()
        #expect(id == TLSchema.shared.functions["messages.sendMessage"]!.id)
        let flags = try reader.uint32()
        #expect(flags & 0b10 != 0)  // no_webpage: flags.1
        #expect(flags & 0b1 != 0)  // reply_to: flags.0
    }

    @Test func decodesObjectsWithFlagsAndVectors() throws {
        let message = TLObject(
            "message",
            [
                "out": true, "id": 12, "peer_id": TLObject("peerUser", ["user_id": .long(777)]).value, "date": 1_700_000_000,
                "message": "Bonjour", "entities": .vector([TLObject("messageEntityBold", ["offset": 0, "length": 3]).value]),
            ])
        let decoded = try coder.decode(try coder.encode(message)).object
        #expect(decoded?.name == "message")
        #expect(decoded?.flag("out") == true)
        #expect(decoded?.flag("mentioned") == false)
        #expect(decoded?.string("message") == "Bonjour")
        #expect(decoded?.object("peer_id")?.long("user_id") == 777)
        #expect(decoded?.objects("entities").first?.int("length") == 3)
        #expect(decoded?.int("date") == 1_700_000_000)
    }

    @Test func decodesGzipPacked() throws {
        let inner = try coder.encode(TLObject("peerChannel", ["channel_id": .long(5)]))
        var writer = TLWriter()
        writer.uint32(TLCoder.gzipPackedID)
        writer.bytes(try Gzip.deflate(inner))
        #expect(try coder.decode(writer.data).object?.long("channel_id") == 5)
    }

    @Test func vectorsOfLongsAsResults() throws {
        var writer = TLWriter()
        writer.uint32(TLCoder.vectorID)
        writer.int32(2)
        writer.int64(1)
        writer.int64(2)
        let value = try coder.decode(writer.data, as: .vector(.long))
        #expect(value.vector?.compactMap(\.long) == [1, 2])
    }

    @Test func refusesMissingFields() {
        #expect(throws: TLError.self) { try coder.encode(TLObject("peerUser")) }
    }
}
