import Foundation
import MinutesCore
import Testing
@testable import Minutes

@Suite struct LocalTranscriptionTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func concurrentChunksShareOneDownloadAndKeepTimedPhrases() async throws {
        let cache = Cache()
        let client = LocalTranscription(modelRoot: root, load: cache.load, download: cache.download)
        async let first = client.transcribe(fileURL: root.appending(path: "a.wav"))
        async let second = client.transcribe(fileURL: root.appending(path: "b.wav"))
        let expected = [RawSegment(start: 0.4, end: 1.6, text: "Hola mundo."),
                        RawSegment(start: 5.6, end: 6, text: "Adiós")]
        let results = try await (first, second)
        #expect(results.0 == expected)
        #expect(results.1 == expected)
        #expect(await cache.downloads == [root.appending(path: "parakeet-tdt-0.6b-v3", directoryHint: .isDirectory)])
        #expect(await cache.loads == 2) // One miss, one load after download.
    }

    @Test func warmCacheWorksOffline() async throws {
        let cache = Cache(ready: true)
        let client = LocalTranscription(modelRoot: root, load: cache.load, download: cache.download)
        _ = try await client.transcribe(fileURL: root.appending(path: "a.wav"))
        #expect(await cache.downloads.isEmpty)
    }

    @Test func interruptedDownloadCanBeRetried() async throws {
        let cache = Cache(interrupt: true)
        let client = LocalTranscription(modelRoot: root, load: cache.load, download: cache.download)
        let file = root.appending(path: "a.wav")
        await #expect(throws: URLError.self) { try await client.transcribe(fileURL: file) }
        #expect(try await client.transcribe(fileURL: file).count == 2)
        #expect(await cache.downloads.count == 2)
    }

    @Test func packedJointRestoresTrackTimeEvenWithoutAPause() async throws {
        let cache = Cache(ready: true)
        let client = LocalTranscription(modelRoot: root, load: cache.load, download: cache.download)
        let chunk = SpeechChunk(index: 0, pieces: [.init(start: 2, duration: 1), .init(start: 30, duration: 6)])
        let raw = try await client.transcribe(fileURL: root.appending(path: "packed.wav"), chunk: chunk)
        let mapped = TranscriptAssembler.segments(from: raw, chunk: chunk, speaker: .me)
        #expect(mapped.map(\.text) == ["Hola", "mundo.", "Adiós"])
        #expect(mapped.map(\.start) == [2.4, 30, 34.6])
    }

    @Test(arguments: [false, true]) func fractionalJointRestoresTrackTime(skipEarlier: Bool) async throws {
        let chunk = SpeechChunk(index: 0, pieces: [
            .init(start: 0, duration: 0.8), .init(start: 20, duration: 1.6), .init(start: 40, duration: 1)])
        let client = LocalTranscription(modelRoot: root, load: { _ in
            { _ in
                let last = LocalTranscription.Token(text: " después", start: 2.4, end: 2.9)
                return skipEarlier ? [last] : [.init(text: "antes", start: 1.8, end: 2.3), last]
            }
        })
        let raw = try await client.transcribe(fileURL: root.appending(path: "packed.wav"), chunk: chunk)
        let mapped = TranscriptAssembler.segments(from: raw, chunk: chunk, speaker: .me)
        #expect(mapped.map(\.text) == (skipEarlier ? ["después"] : ["antes", "después"]))
        #expect(mapped.map(\.start) == (skipEarlier ? [40] : [21, 40]))
        #expect(mapped.map(\.end) == (skipEarlier ? [40.5] : [21.5, 40.5]))
    }

    @Test func nextTokenFallbackDurationDoesNotSwallowSilence() async throws {
        let client = LocalTranscription(modelRoot: root, load: { _ in
            { _ in [.init(text: " Hola", start: 0, end: 5), .init(text: " otra", start: 5, end: 6)] }
        })
        let raw = try await client.transcribe(fileURL: root.appending(path: "a.wav"))
        #expect(raw.map(\.text) == ["Hola", "otra"])
        #expect(raw.first?.end ?? 5 < 1)
    }

    @Test func completeCacheLoadFailureDoesNotTriggerNetwork() async throws {
        let cache = Cache()
        let client = LocalTranscription(
            modelRoot: root, load: { _ in throw CocoaError(.fileReadNoPermission) }, download: cache.download)
        let file = root.appending(path: "a.wav")
        await #expect(throws: CocoaError.self) { try await client.transcribe(fileURL: file) }
        #expect(await cache.downloads.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MINUTES_SMOKE_WAV"] != nil))
    func realLocalSmoke() async throws {
        let fixture = try #require(ProcessInfo.processInfo.environment["MINUTES_SMOKE_WAV"])
        let models = try #require(ProcessInfo.processInfo.environment["MINUTES_SMOKE_MODELS"])
        try #require(fixture.hasPrefix("/") && models.hasPrefix("/") && models != "/")
        let client = LocalTranscription(modelRoot: URL(fileURLWithPath: models, isDirectory: true))
        let segments = try await client.transcribe(fileURL: URL(fileURLWithPath: fixture)) { print($0) }
        for segment in segments { print("\(segment.start)–\(segment.end): \(segment.text)") }
        #expect(segments.allSatisfy { $0.start >= 0 && $0.end > $0.start && !$0.text.isEmpty })
        // The public Spanish fixture has three phrases separated by four seconds of silence.
        let gaps = zip(segments, segments.dropFirst()).filter { $1.start - $0.end >= 2 }
        #expect(gaps.count >= 2)
    }

    private actor Cache {
        var loads = 0
        var downloads: [URL] = []
        var ready: Bool
        var interrupt: Bool

        init(ready: Bool = false, interrupt: Bool = false) {
            self.ready = ready
            self.interrupt = interrupt
        }

        func load(_ directory: URL) async throws -> LocalTranscription.Recognize? {
            loads += 1
            guard ready else { return nil }
            return { _ in [
                .init(text: "▁Ho", start: 0.4, end: 0.6), .init(text: "la", start: 0.6, end: 0.8),
                .init(text: "▁mundo", start: 1, end: 1.5), .init(text: ".", start: 1.5, end: 1.6),
                .init(text: "▁Adiós", start: 5.6, end: 6),
            ] }
        }

        func download(_ directory: URL) async throws {
            downloads.append(directory)
            if interrupt {
                interrupt = false
                throw URLError(.networkConnectionLost)
            }
            ready = true
        }
    }
}
