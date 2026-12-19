#if os(macOS)
import AVFoundation
import Foundation
import PDFKit
import Speech
import Vision

/// Text out of a file, worked out on this Mac: what is said in a recording, what is written in a picture or a PDF.
/// Nothing leaves the machine.
enum MediaText {
    struct Failure: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    static let limit = 20_000

    /// What is said in an audio file. `language`: a BCP 47 code (`fr`, `pt-PT`); the Mac's own language when nil.
    static func transcript(of url: URL, language: String?) async throws -> (text: String, language: String) {
        guard #available(macOS 26, *) else { throw Failure("Transcribing on this Mac needs macOS 26 or later.") }
        let wanted = Locale(identifier: language ?? Locale.preferredLanguages.first ?? "en-US")
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else {
            throw Failure("This Mac cannot transcribe \(wanted.identifier). Pass another language.")
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        // The first use of a language downloads Apple's model for it.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await request.downloadAndInstall() }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let file = try AVAudioFile(forReading: url)
        async let heard: String = transcriber.results.reduce(into: "") { $0 += String($1.text.characters) }
        if let last = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        let text = try await heard.trimmingCharacters(in: .whitespacesAndNewlines)
        return (String(text.prefix(limit)), locale.identifier(.bcp47))
    }

    /// What is written in a picture.
    static func text(inImage image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    static func text(inImageAt url: URL) throws -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw Failure("That picture cannot be opened.")
        }
        return String(try text(inImage: image).prefix(limit))
    }

    /// A PDF's own text; a scanned one (no text in it) is read as pictures, its first pages only.
    static func text(inPDFAt url: URL, scannedPages: Int = 5) throws -> String {
        guard let document = PDFDocument(url: url) else { throw Failure("That PDF cannot be opened.") }
        guard !document.isLocked else { throw Failure("That PDF is protected by a password.") }
        let own = (document.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if own.count >= 20 { return String(own.prefix(limit)) }
        var pages: [String] = []
        for index in 0..<min(document.pageCount, scannedPages) {
            guard let page = document.page(at: index) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            let scale = 2000 / max(bounds.width, bounds.height, 1)
            let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            var rect = CGRect(origin: .zero, size: size)
            guard let image = page.thumbnail(of: size, for: .mediaBox).cgImage(forProposedRect: &rect, context: nil, hints: nil) else { continue }
            pages.append(try text(inImage: image))
        }
        return String(pages.joined(separator: "\n\n").prefix(limit))
    }

    /// A recording's length in seconds (0 when it cannot be read).
    static func duration(of url: URL) -> Double {
        guard let file = try? AVAudioFile(forReading: url) else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }
}
#endif
