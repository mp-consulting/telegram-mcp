import Foundation
import MCP
import Testing
import TelegramStore

@testable import TelegramMCPKit

@Suite("stdio server")
struct StdioTests {
    static func toolbox() -> TelegramToolbox {
        TelegramToolbox(storeProvider: { _ in throw ToolError("not needed") }, accounts: { [Account(id: "default", label: "Main")] }, activity: nil)
    }

    /// The first line the server writes, read off the actor threads.
    static func firstLine(from descriptor: Int32) async -> [String: Any] {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                var line: [UInt8] = []
                var byte: UInt8 = 0
                while read(descriptor, &byte, 1) == 1, byte != UInt8(ascii: "\n") { line.append(byte) }
                continuation.resume(returning: (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] ?? [:])
            }
        }
    }

    @Test func aFailedReadEndsTheRunLikeAClosedStdin() async throws {
        let output = open("/dev/null", O_WRONLY)
        defer { close(output) }
        // Reading descriptor -1 fails at once (EBADF), as a client that died with its end of the pipe does later.
        try await TelegramMCPServer.runStdio(toolbox: Self.toolbox(), input: -1, output: output)
    }

    @Test func fastPathTakesHandshakeCallsOnly() {
        let plain = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_chats","arguments":{},"_meta":{"progressToken":7}}}"#.utf8)
        #expect(ToolCallFastPath.call(in: plain)?.name == "list_chats")
        let stateless = Data(
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_chats","_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}"#.utf8)
        #expect(ToolCallFastPath.call(in: stateless) == nil)
    }

    /// A 2026-07-28 call goes through the SDK: the result says it is complete and the client is named.
    @Test func statelessCallIsAnsweredByTheSDK() async throws {
        let toServer = Pipe(), fromServer = Pipe()
        let (input, output) = (toServer.fileHandleForReading.fileDescriptor, fromServer.fileHandleForWriting.fileDescriptor)
        let toolbox = Self.toolbox()
        let run = Task { try await TelegramMCPServer.runStdio(toolbox: toolbox, input: input, output: output) }
        let request =
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"no_such_tool","_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/clientInfo":{"name":"probe","version":"1"}}}}"#
            + "\n"
        try toServer.fileHandleForWriting.write(contentsOf: Data(request.utf8))
        let reply = await Self.firstLine(from: fromServer.fileHandleForReading.fileDescriptor)
        let result = try #require(reply["result"] as? [String: Any])
        #expect(result["resultType"] as? String == "complete")
        #expect(result["isError"] as? Bool == true)
        #expect(toolbox.clientName == "probe")
        try toServer.fileHandleForWriting.close()
        try await run.value
    }
}
