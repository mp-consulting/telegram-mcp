import Foundation

extension Client {
    /// Uploads a file in 512 KB parts and returns the `InputFile` to attach to a message.
    public func upload(_ data: Data, name: String) async throws -> TLObject {
        let partSize = 512 * 1024
        let fileID = Random.int64()
        let parts = max(1, (data.count + partSize - 1) / partSize)
        let big = data.count > 10 * 1024 * 1024
        for part in 0..<parts {
            let start = part * partSize
            let chunk = data.subdata(in: start..<min(start + partSize, data.count))
            let request =
                big
                ? TLObject(
                    "upload.saveBigFilePart",
                    ["file_id": .long(fileID), "file_part": .int(Int32(part)), "file_total_parts": .int(Int32(parts)), "bytes": .bytes(chunk)])
                : TLObject("upload.saveFilePart", ["file_id": .long(fileID), "file_part": .int(Int32(part)), "bytes": .bytes(chunk)])
            guard try await invoke(request).bool == true else { throw TLError("Telegram refused part \(part) of the upload") }
        }
        if big {
            return TLObject("inputFileBig", ["id": .long(fileID), "parts": .int(Int32(parts)), "name": .string(name)])
        }
        return TLObject("inputFile", ["id": .long(fileID), "parts": .int(Int32(parts)), "name": .string(name), "md5_checksum": ""])
    }

    /// Downloads a file by its location (`inputDocumentFileLocation`, `inputPhotoFileLocation`…) from its data centre.
    public func download(_ location: TLObject, dc: Int?, size: Int?) async throws -> Data {
        let chunk = 1024 * 1024
        var data = Data()
        var dc = dc
        while true {
            let request = TLObject(
                "upload.getFile", ["location": location.value, "offset": .long(Int64(data.count)), "limit": .int(Int32(chunk))])
            let answer: TLValue
            do {
                answer = try await invoke(request, dc: dc)
            } catch let error as RPCError where error.message.hasPrefix("FILE_MIGRATE_") {
                dc = error.migrateDC
                continue
            }
            guard let file = answer.object else { throw TLError("unreadable file part") }
            guard file.name == "upload.file", let bytes = file.bytes("bytes") else {
                throw TLError("this file is only available from a CDN, which is not supported yet")
            }
            data.append(bytes)
            if bytes.count < chunk { break }
            if let size, data.count >= size { break }
        }
        return data
    }
}
