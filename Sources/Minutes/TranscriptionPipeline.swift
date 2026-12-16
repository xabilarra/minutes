import CryptoKit
import Foundation
import MinutesCapture
import MinutesCore
import os

/// Transcribes finished recordings one at a time and writes the transcript files.
///
/// A meeting's CAF tracks are converted to `yo.m4a` / `ellos.m4a` and deleted only after the
/// transcript has been written, so a failed meeting can always be retried.
actor TranscriptionPipeline {
    struct Status: Equatable, Sendable {
        var queued = 0
        var active: String?
        var failed = 0
        /// Progress of the active meeting once its chunks are planned; nil otherwise.
        var progress: Progress?
    }

    /// Chunks of the active meeting already transcribed (cached ones included) out of all of them.
    struct Progress: Equatable, Sendable {
        var done: Int
        var total: Int
        /// Set while every Groq model is rate limited: when the next request goes out.
        var waitingUntil: Date?
        var downloading = false

        /// "Transcribiendo 3/11", plus "· límite de Groq, sigue a las 16:55" while waiting.
        var summary: String {
            if downloading { return String(localized: "Descargando Parakeet V3…") }
            let count = String(localized: "Transcribiendo \(done)/\(total)")
            guard let waitingUntil else { return count }
            let time = waitingUntil.formatted(date: .omitted, time: .shortened)
            return count + " · " + String(localized: "límite de Groq, sigue a las \(time)")
        }
    }

    enum PipelineError: LocalizedError {
        case missingAPIKey
        case exportMismatch(String)

        var errorDescription: String? {
            switch self {
            case .missingAPIKey:
                return String(localized: "Falta la clave de Groq. Añádela en la ventana de Minutes o desde el menú (Configurar clave de Groq…).")
            case .exportMismatch(let file):
                return String(localized: "El archivo \(file) exportado no coincide con la duración grabada; se ha conservado el audio original.")
            }
        }
    }

    static let chunkConcurrency = 3

    /// Whisper's vocabulary, copied into the app by scripts/build-app.sh. Without it Groq's text is kept,
    /// which truncates accented words on the segments Groq merges.
    static let tokenizer: WhisperTokenizer? = {
        guard let url = Bundle.main.url(forResource: "whisper-multilingual", withExtension: "tiktoken"),
              let tokenizer = try? WhisperTokenizer(contentsOf: url)
        else {
            Logger(subsystem: "io.github.xabilarra.Minutes", category: "transcription")
                .error("Whisper vocabulary missing; keeping Groq's segment text")
            return nil
        }
        return tokenizer
    }()

    private let root: URL
    private let local: LocalTranscription
    private let selectedProvider: @Sendable () -> TranscriptionProvider
    private let apiKeyProvider: @Sendable () -> String?
    private let languageProvider: @Sendable () -> String?
    private let vocabularyProvider: @Sendable () -> String
    private let makeClient: @Sendable (String) -> GroqClient
    private let exportFinalAudio: @Sendable (URL, URL) throws -> Void
    private let onStatus: @Sendable (Status) -> Void
    private let onFinished: @Sendable (URL, String?) -> Void
    private var queue: [URL] = []
    private var isDraining = false
    private var status = Status()
    /// Models that answered chunks of the active meeting in this run.
    private var modelsUsed: Set<String> = []
    private let logger = Logger(subsystem: "io.github.xabilarra.Minutes", category: "transcription")

    /// - Parameters:
    ///   - vocabularyProvider: the user's terms (see `TranscriptVocabulary`), read once per meeting.
    ///   - makeClient: builds the Groq client for an API key (tests inject a fake transport).
    ///   - exportFinalAudio: converts a CAF track to its final m4a (tests inject failures).
    init(
        root: URL,
        local: LocalTranscription = LocalTranscription(modelRoot: URL.applicationSupportDirectory.appending(path: "Minutes/Models")),
        selectedProvider: @escaping @Sendable () -> TranscriptionProvider = { .local },
        apiKeyProvider: @escaping @Sendable () -> String?,
        languageProvider: @escaping @Sendable () -> String? = { nil },
        vocabularyProvider: @escaping @Sendable () -> String = { "" },
        makeClient: @escaping @Sendable (String) -> GroqClient = { GroqClient(apiKey: $0, tokenizer: TranscriptionPipeline.tokenizer) },
        exportFinalAudio: @escaping @Sendable (URL, URL) throws -> Void = { try AudioFileTools.exportM4A(from: $0, to: $1) },
        onStatus: @escaping @Sendable (Status) -> Void,
        onFinished: @escaping @Sendable (URL, String?) -> Void
    ) {
        self.root = root
        self.local = local
        self.selectedProvider = selectedProvider
        self.apiKeyProvider = apiKeyProvider
        self.languageProvider = languageProvider
        self.vocabularyProvider = vocabularyProvider
        self.makeClient = makeClient
        self.exportFinalAudio = exportFinalAudio
        self.onStatus = onStatus
        self.onFinished = onFinished
    }

    /// Only a newly finished recording may opt in. Retries never inherit a new cloud preference.
    func enqueueNew(_ folder: URL, provider: TranscriptionProvider) {
        guard !queue.contains(folder), status.active != folder.lastPathComponent else { return }
        do {
            var metadata = try MetadataStore.read(from: folder)
            if metadata.transcription.state == .pending, metadata.transcription.provider == nil {
                metadata.transcription.provider = provider.rawValue
                try MetadataStore.write(metadata, to: folder)
            }
        } catch {
            onFinished(folder, error.localizedDescription)
            return
        }
        enqueue(folder)
    }

    func enqueue(_ folder: URL) {
        guard !queue.contains(folder), status.active != folder.lastPathComponent else { return }
        queue.append(folder)
        publish()
        guard !isDraining else { return }
        isDraining = true
        Task { await drain() }
    }

    /// Re-queues meetings left pending or interrupted by a previous run.
    func resumePending() {
        for folder in meetingFolders() {
            guard let metadata = try? MetadataStore.read(from: folder) else { continue }
            if metadata.transcription.state == .pending || metadata.transcription.state == .transcribing {
                enqueue(folder)
            }
        }
        refreshFailedCount()
    }

    func retryFailed(groqOnly: Bool = false) {
        for folder in meetingFolders() {
            guard let metadata = try? MetadataStore.read(from: folder),
                  metadata.transcription.state == .failed,
                  !groqOnly || metadata.transcription.provider == TranscriptionProvider.groq.rawValue
            else { continue }
            enqueue(folder)
        }
    }

    private func drain() async {
        while !queue.isEmpty {
            let folder = queue.removeFirst()
            status.active = folder.lastPathComponent
            publish()
            let failure = await process(folder)
            status.active = nil
            status.progress = nil
            refreshFailedCount()
            onFinished(folder, failure)
        }
        isDraining = false
        publish()
    }

    /// Returns nil on success or the error message on failure (also stored in meta.json).
    private func process(_ folder: URL) async -> String? {
        guard var metadata = try? MetadataStore.read(from: folder) else {
            return String(localized: "No se puede leer \(MeetingFile.metadata.rawValue) en \(folder.lastPathComponent).")
        }
        // Both the meeting and the current preference must authorize cloud processing.
        let provider: TranscriptionProvider = metadata.transcription.provider == TranscriptionProvider.groq.rawValue
            && selectedProvider() == .groq ? .groq : .local
        let model = provider == .local ? LocalTranscription.model : GroqClient.defaultModel
        let language = provider == .groq ? languageProvider() : nil
        let storedLanguage = language ?? TranscriptionLanguage.automatic
        let vocabulary = TranscriptVocabulary(vocabularyProvider())
        metadata.transcription = TranscriptionStatus(
            state: .transcribing, provider: provider.rawValue, model: model, language: storedLanguage)

        let workDirectory = FileManager.default.temporaryDirectory
            .appending(path: "Minutes-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: workDirectory) }
        do {
            try MetadataStore.write(metadata, to: folder)
            let engine: Engine
            if provider == .groq {
                guard let apiKey = apiKeyProvider(), !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw PipelineError.missingAPIKey
                }
                engine = .groq(makeClient(apiKey), language: language)
            } else {
                engine = .local
            }
            try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
            let cache = ChunkCache(folder: folder, language: storedLanguage, provider: provider)
            let tracks = try [
                TrackPlan(Self.audioSource(.micRaw, .micAudio, in: folder), speaker: .me),
                TrackPlan(Self.audioSource(.systemRaw, .systemAudio, in: folder), speaker: .them),
            ]
            modelsUsed = []
            status.progress = Progress(done: 0, total: tracks.map(\.chunks.count).reduce(0, +))
            publish()
            var transcribed: [Speaker: [TranscriptSegment]] = [:]
            for track in tracks {
                transcribed[track.speaker] = try await transcribeTrack(
                    track, engine: engine, workDirectory: workDirectory, cache: cache)
            }
            let segments = vocabulary.correct(
                TranscriptAssembler.assemble(me: transcribed[.me] ?? [], them: transcribed[.them] ?? []))

            // Raw tracks are deleted last: any failure before this point leaves everything retryable.
            try exportVerifiedAudio(in: folder)
            metadata.transcription = TranscriptionStatus(
                state: .done, provider: provider.rawValue, model: provider == .local ? model : modelDescription,
                language: storedLanguage, completedAt: Date())
            try TranscriptRenderer.markdown(segments, metadata: metadata)
                .write(to: folder.appending(path: MeetingFile.transcriptMarkdown.rawValue), atomically: true, encoding: .utf8)
            try TranscriptRenderer.json(segments, metadata: metadata)
                .write(to: folder.appending(path: MeetingFile.transcriptJSON.rawValue), options: .atomic)
            try MetadataStore.write(metadata, to: folder)
            removeRawAudio(in: folder)
            cache.remove()
            logger.info("Transcribed \(folder.lastPathComponent, privacy: .private(mask: .hash)): \(segments.count) segments")
            return nil
        } catch {
            let message = error.localizedDescription
            metadata.transcription = TranscriptionStatus(
                state: .failed, provider: provider.rawValue, model: model, language: storedLanguage, error: message)
            try? MetadataStore.write(metadata, to: folder)
            logger.error("Transcription failed for \(folder.lastPathComponent, privacy: .private(mask: .hash)): \(message, privacy: .private)")
            return message
        }
    }

    /// The recorded CAF, or the final m4a when an earlier run already converted the track.
    private static func audioSource(_ raw: MeetingFile, _ final: MeetingFile, in folder: URL) -> URL? {
        [raw, final]
            .map { folder.appending(path: $0.rawValue) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// A track and the chunks its speech is sent in (none when the track is missing).
    private struct TrackPlan {
        let url: URL?
        let speaker: Speaker
        let chunks: [SpeechChunk]

        init(_ url: URL?, speaker: Speaker) throws {
            self.url = url
            self.speaker = speaker
            guard let url else {
                chunks = []
                return
            }
            let pieces = SpeechPlan.pieces(
                levels: try AudioFileTools.windowLevelsDB(of: url), windowDuration: AudioFileTools.levelWindowDuration,
                totalDuration: try AudioFileTools.duration(of: url), thresholdDB: TranscriptionPipeline.segmentSilenceThresholdDB)
            chunks = SpeechPlan.chunks(pieces)
        }
    }

    /// "whisper-large-v3", or "whisper-large-v3, whisper-large-v3-turbo" when the fallback answered too.
    private var modelDescription: String {
        ([GroqClient.defaultModel] + modelsUsed.subtracting([GroqClient.defaultModel]).sorted()).joined(separator: ", ")
    }

    private enum Engine: Sendable {
        case local
        case groq(GroqClient, language: String?)

        var concurrency: Int {
            switch self {
            case .local: 1
            case .groq: TranscriptionPipeline.chunkConcurrency
            }
        }
    }

    private func transcribeTrack(
        _ track: TrackPlan, engine: Engine, workDirectory: URL, cache: ChunkCache
    ) async throws -> [TranscriptSegment] {
        guard let url = track.url else { return [] }
        let speaker = track.speaker
        var results: [Int: [TranscriptSegment]] = [:]
        try await withThrowingTaskGroup(of: (Int, ChunkResult).self) { group in
            var inFlight = 0
            for chunk in track.chunks {
                if inFlight >= engine.concurrency, let (index, result) = try await group.next() {
                    results[index] = result.segments
                    chunkDone(model: result.model)
                    inFlight -= 1
                }
                if let cached = cache.segments(speaker: speaker, chunk: chunk) {
                    results[chunk.index] = cached
                    chunkDone(model: nil)
                    continue
                }
                group.addTask {
                    let result = try await self.transcribeChunk(
                        chunk, of: url, speaker: speaker, engine: engine, workDirectory: workDirectory)
                    cache.store(result.segments, speaker: speaker, chunk: chunk)
                    return (chunk.index, result)
                }
                inFlight += 1
            }
            for try await (index, result) in group {
                results[index] = result.segments
                chunkDone(model: result.model)
            }
        }
        return track.chunks.flatMap { results[$0.index] ?? [] }
    }

    private func chunkDone(model: String?) {
        if let model { modelsUsed.insert(model) }
        status.progress?.done += 1
        status.progress?.waitingUntil = nil
        publish()
    }

    private func noteLocal(_ event: LocalTranscription.Event) {
        status.progress?.downloading = event == .downloading
        publish()
    }

    private func note(_ event: GroqClient.Event) {
        switch event {
        case let .switchedModel(from, to):
            logger.notice("Groq rate limit on \(from, privacy: .public); switching to \(to, privacy: .public)")
        case let .waitingForRateLimit(model, seconds):
            logger.notice("Groq rate limit on every model; waiting \(seconds, privacy: .public) s for \(model, privacy: .public)")
            let until = Date().addingTimeInterval(seconds)
            let latest = max(until, status.progress?.waitingUntil ?? until)
            status.progress?.waitingUntil = latest
            publish()
        }
    }

    private struct ChunkResult: Sendable {
        let segments: [TranscriptSegment]
        let model: String
    }

    private nonisolated func transcribeChunk(
        _ chunk: SpeechChunk, of url: URL, speaker: Speaker, engine: Engine, workDirectory: URL
    ) async throws -> ChunkResult {
        let chunkURL = workDirectory.appending(path: "\(speaker.rawValue)-\(chunk.index).m4a")
        try AudioFileTools.exportM4A(from: url, to: chunkURL, ranges: chunk.pieces.map { ($0.start, $0.duration) })
        defer { try? FileManager.default.removeItem(at: chunkURL) }
        guard case let .groq(client, language) = engine else {
            let raw = try await local.transcribe(fileURL: chunkURL, chunk: chunk) { await self.noteLocal($0) }
            return ChunkResult(segments: TranscriptAssembler.segments(from: raw, chunk: chunk, speaker: speaker),
                               model: LocalTranscription.model)
        }
        let transcription = try await client.transcription(
            fileURL: chunkURL, fallbackModel: GroqClient.fallbackModel, language: language,
            onEvent: { await self.note($0) })
        let segments = TranscriptAssembler.segments(from: transcription.segments, chunk: chunk, speaker: speaker)
        // A level that cannot be read keeps the segment: losing speech is worse than keeping a guess.
        return ChunkResult(segments: segments.filter { (try? Self.isAudible($0, in: url)) ?? true }, model: transcription.model)
    }

    /// Whisper invents text ("Gracias.") over silence. Calibrated on a real Meet test: invented
    /// segments peaked at -57…-65 dB, faint real speech at -43 dB, normal speech at -24…-30 dB;
    /// -50 dB leaves about 7 dB of margin on each side. Audio quieter than this is not uploaded either.
    static let segmentSilenceThresholdDB = -50.0

    private static func isAudible(_ segment: TranscriptSegment, in url: URL) throws -> Bool {
        let duration = max(segment.end - segment.start, 0.5)
        return try AudioFileTools.peakWindowLevelDB(of: url, start: segment.start, duration: duration)
            > segmentSilenceThresholdDB
    }

    private static let tracks: [(raw: MeetingFile, final: MeetingFile)] = [(.micRaw, .micAudio), (.systemRaw, .systemAudio)]

    /// Converts every CAF track to its final m4a and checks the durations match. Deletes nothing.
    private func exportVerifiedAudio(in folder: URL) throws {
        for track in Self.tracks {
            let rawURL = folder.appending(path: track.raw.rawValue)
            guard FileManager.default.fileExists(atPath: rawURL.path) else { continue }
            let finalURL = folder.appending(path: track.final.rawValue)
            try exportFinalAudio(rawURL, finalURL)
            let rawDuration = try AudioFileTools.duration(of: rawURL)
            let finalDuration = try AudioFileTools.duration(of: finalURL)
            guard abs(rawDuration - finalDuration) < 1.0 else {
                throw PipelineError.exportMismatch(track.final.rawValue)
            }
        }
    }

    /// Called only after the transcript and meta.json (state done) are written.
    private func removeRawAudio(in folder: URL) {
        for track in Self.tracks {
            try? FileManager.default.removeItem(at: folder.appending(path: track.raw.rawValue))
        }
    }

    private func meetingFolders() -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return contents.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    private func refreshFailedCount() {
        status.failed = meetingFolders().filter {
            (try? MetadataStore.read(from: $0))?.transcription.state == .failed
        }.count
        publish()
    }

    private func publish() {
        status.queued = queue.count
        onStatus(status)
    }
}

/// Transcribed chunks kept in the meeting folder until the transcript is written, so a retry
/// (after Groq's hourly limit, a network failure or a quit) only sends the audio still missing.
struct ChunkCache: Sendable {
    static let directoryName = ".transcripcion-parcial"

    let directory: URL
    let language: String
    let provider: TranscriptionProvider

    init(folder: URL, language: String, provider: TranscriptionProvider) {
        self.provider = provider
        directory = folder.appending(path: Self.directoryName, directoryHint: .isDirectory)
        self.language = language
    }

    func segments(speaker: Speaker, chunk: SpeechChunk) -> [TranscriptSegment]? {
        guard let data = try? Data(contentsOf: url(speaker, chunk)) else { return nil }
        return try? JSONDecoder().decode([TranscriptSegment].self, from: data)
    }

    /// Best effort: a chunk that cannot be cached is simply transcribed again on a retry.
    func store(_ segments: [TranscriptSegment], speaker: Speaker, chunk: SpeechChunk) {
        guard let data = try? JSONEncoder().encode(segments) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url(speaker, chunk), options: .atomic)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Language and a fingerprint of every piece (to the millisecond) are part of the name, so another
    /// language or chunk plan never reuses a stale chunk.
    private func url(_ speaker: Speaker, _ chunk: SpeechChunk) -> URL {
        let layout = chunk.pieces.map { "\(Int(($0.start * 1000).rounded())):\(Int(($0.duration * 1000).rounded()))" }
        let digest = SHA256.hash(data: Data(layout.joined(separator: ",").utf8))
        let fingerprint = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        let prefix = provider == .local ? LocalTranscription.model + "-" : ""
        return directory.appending(path: "\(prefix)\(language)-\(speaker.rawValue)-\(chunk.index)-\(fingerprint).json")
    }
}
