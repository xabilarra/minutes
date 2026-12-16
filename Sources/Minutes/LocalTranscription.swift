import FluidAudio
import Foundation
import MinutesCore

/// Keep one instance for the pipeline. Only model acquisition has network access.
actor LocalTranscription {
    static let model = "parakeet-tdt-0.6b-v3"
    enum Event: Sendable { case downloading, loading, transcribing }
    struct Token: Sendable {
        let text: String
        let start: Double
        let end: Double
    }
    typealias Recognize = @Sendable (URL) async throws -> [Token]
    typealias Load = @Sendable (URL) async throws -> Recognize?
    typealias Download = @Sendable (URL) async throws -> Void

    private let directory: URL
    private let load: Load
    private let download: Download
    private var recognize: Recognize?
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(modelRoot: URL, load: @escaping Load = loadLocal, download: @escaping Download = downloadModel) {
        // FluidAudio resolves the repository name relative to the supplied directory's parent.
        directory = modelRoot.appending(path: Self.model, directoryHint: .isDirectory)
        self.load = load
        self.download = download
    }

    /// Times are relative to the packed audio, ready for TranscriptAssembler.segments.
    func transcribe(
        fileURL: URL, chunk: SpeechChunk? = nil,
        onEvent: @Sendable (Event) async -> Void = { _ in }
    ) async throws -> [RawSegment] {
        // Actor reentrancy alone would allow overlapping loads and jobs on the same manager.
        if busy { await withCheckedContinuation { waiting.append($0) } }
        busy = true
        defer {
            if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
        }
        try Task.checkCancellation()
        if recognize == nil {
            await onEvent(.loading)
            recognize = try await load(directory)
            if recognize == nil {
                await onEvent(.downloading)
                try await download(directory)
                await onEvent(.loading)
                recognize = try await load(directory)
            }
        }
        guard let recognize else { throw CocoaError(.fileReadNoSuchFile) }
        try Task.checkCancellation()
        await onEvent(.transcribing)
        let tokens = try await recognize(fileURL)
        return Self.segments(tokens, chunk: chunk)
    }

    private static func downloadModel(_ directory: URL) async throws {
        _ = try await AsrModels.download(
            to: directory, version: .v3, encoderPrecision: .int8, encoderComputeUnits: .cpuAndNeuralEngine)
    }

    private static func loadLocal(_ directory: URL) async throws -> Recognize? {
        // The SDK validates bundle completeness (including partial weights and vocabulary).
        // Don't download again on a Core ML runtime error with a complete cache.
        guard AsrModels.modelsExist(at: directory, version: .v3, encoderPrecision: .int8) else { return nil }
        let models = try AsrModels.loadLocal(
            from: directory, version: .v3, encoderPrecision: .int8, encoderComputeUnits: .cpuAndNeuralEngine)
        let manager = AsrManager()
        try await manager.loadModels(models)
        return { url in
            var state = try TdtDecoderState(decoderLayers: 2)
            let result = try await manager.transcribe(url, decoderState: &state)
            guard let timings = result.tokenTimings, !timings.isEmpty else {
                if result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [] }
                throw CocoaError(.fileReadCorruptFile)
            }
            return timings.map { Token(text: $0.token, start: $0.startTime, end: $0.endTime) }
        }
    }

    private static func segments(_ tokens: [Token], chunk: SpeechChunk?) -> [RawSegment] {
        var result: [RawSegment] = []
        var current: RawSegment?
        var pieces = (chunk?.pieces ?? []).makeIterator()
        var boundary = pieces.next()?.duration ?? .infinity
        for (index, token) in tokens.enumerated() {
            let text = token.text.replacingOccurrences(of: "▁", with: " ")
            guard !text.isEmpty, text != "<blank>", text != "<pad>" else { continue }
            // Snap to the same cumulative joint as SpeechChunk.trackTime, even after skipped pieces.
            var start = token.start
            let previousBoundary = boundary
            while start >= boundary || abs(start - boundary) <= 1e-9 {
                if abs(start - boundary) <= 1e-9 { start = boundary }
                boundary += pieces.next()?.duration ?? .infinity
            }
            // Never join across removed silence. Bound long runs at word boundaries, not subwords.
            if let phrase = current, start >= previousBoundary || start - phrase.end >= 1
                || (token.start - phrase.start >= 10 && text.first?.isWhitespace == true) {
                result.append(phrase)
                current = nil
            }
            // With no duration, FluidAudio can extend a token to the next emission across
            // seconds of silence. In that case keep a single Parakeet frame instead.
            let spansPause = token.end - token.start >= 1.5 && index + 1 < tokens.count
                && token.end == tokens[index + 1].start
            let end = min(boundary, spansPause ? token.start + 0.08 : token.end)
            if current == nil {
                let first = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !first.isEmpty else { continue }
                current = RawSegment(start: start, end: end, text: first)
            } else {
                current?.text += text
                current?.end = end
            }
        }
        if let current { result.append(current) }
        return result
    }
}
