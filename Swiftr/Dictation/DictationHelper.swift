import CohereMetal
import FluidAudio
import Foundation
import HerdrKit

/// Swiftr's dictation helper: this same program started with
/// `--dictation-helper`, turning speech into text with the downloaded
/// models in a process of its own, so their memory goes back when it quits
/// and their crash can't take Swiftr along. Requests come in on standard
/// input and answers go out on standard output, a line of JSON each
/// (`DictationRequest`, `DictationEvent`). It quits when Swiftr closes its
/// input, or after ten idle minutes, as Lavoi keeps its models.
nonisolated enum DictationHelper {
    static let flag = "--dictation-helper"

    static func run() -> Never {
        // Answers go out on a copy of standard output; what the models
        // print goes to standard error, where it can't garble them.
        let out = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        // Swiftr downloads the models: FluidAudio never fetches anything.
        ModelHub.offlineMode = true
        let listener = DictationListener(answers: DictationAnswers(fd: out))
        // The requests go to the listener in the order they came: a
        // dictation heard while it's said sends its sound in many.
        let (requests, incoming) = AsyncStream.makeStream(of: DictationRequest.self)
        Task {
            for await request in requests { await listener.handle(request) }
        }
        // A dictation's sound is a long line: read in big pieces, not byte
        // by byte.
        Thread.detachNewThread {
            var buffer = Data()
            let input = FileHandle.standardInput
            while true {
                // This thread's own autorelease pool never drains: without
                // one per read, it keeps every byte it reads.
                let chunk = autoreleasepool { input.availableData }
                // Swiftr closed the pipe: it quit, or crashed.
                if chunk.isEmpty { exit(0) }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[buffer.startIndex ..< newline])
                    buffer.removeSubrange(buffer.startIndex ... newline)
                    guard let request = try? JSONDecoder().decode(DictationRequest.self, from: line) else { continue }
                    incoming.yield(request)
                }
            }
        }
        dispatchMain()
    }
}

/// Writes answers whole, one at a time.
private nonisolated final class DictationAnswers: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()

    init(fd: Int32) {
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func send(_ event: DictationEvent) {
        guard var data = try? JSONEncoder().encode(event) else { return }
        data.append(0x0A)
        lock.withLock { try? handle.write(contentsOf: data) }
    }
}

/// Runs one job at a time, keeping the models it loaded.
private actor DictationListener {
    private enum Speech {
        case parakeet(AsrManager)
        case cohere(CoherePipeline, CoherePipeline.LoadedModels)
        /// Cohere Transcribe 2 Nano on the GPU.
        case metal(CohereMetal.Engine)
    }

    private let answers: DictationAnswers
    private var speech: (folder: String, kind: DictationSpeechModel, engine: Speech)?
    private var ctc: (folder: String, models: CtcModels)?
    private var boosting: (key: [String], gate: Bool, session: VocabularyBoostingSession)?
    private var tidier: DictationTidier?
    private var idle: Task<Void, Never>?
    /// Keeps the GPU's clocks up while someone speaks (`keepWarm`): until
    /// `warmUntil`, which each piece of sound puts off.
    private var warming: Task<Void, Never>?
    private var warmUntil = ContinuousClock.now
    private var warmings = 0
    /// The dictation heard while it's said, if one is under way.
    private var live: Live?
    /// Jobs run in the order they came.
    private var last: Task<Void, Never>?
    private static let idleLimit = Duration.seconds(600)
    private static let rate = 16_000

    init(answers: DictationAnswers) {
        self.answers = answers
    }

    func handle(_ request: DictationRequest) {
        idle?.cancel()
        let previous = last
        last = Task {
            await previous?.value
            await self.run(request)
        }
    }

    private func run(_ request: DictationRequest) async {
        do {
            switch request.op {
            case .prepare:
                try await prepare(request)
                answers.send(DictationEvent(job: request.job, done: true))
            case .transcribe:
                answers.send(try await transcribe(request))
            case .begin:
                await begin(request)
            case .append:
                await append(request)
            case .finish:
                answers.send(try await finish(request))
            case .cancel:
                guard live?.job == request.job else { break }
                live = nil
                stopWarming()
            }
        } catch {
            answers.send(DictationEvent(job: request.job, done: true, error: Self.describe(error)))
        }
        waitIdle()
    }

    /// Loads the models and runs each once on a second of silence: the
    /// first time ever, the Neural Engine compiles them then.
    private func prepare(_ request: DictationRequest) async throws {
        let silence = [Float](repeating: 0, count: Self.rate)
        if let folder = request.speech {
            let kind = request.speechModel ?? .parakeetUltra
            let loaded = speech?.folder == folder && speech?.kind == kind
            switch try await speechEngine(folder, kind: kind) {
            case .parakeet(let manager):
                _ = try await transcribeParakeet(silence, with: manager)
            case .cohere(let pipeline, let models):
                if !loaded {
                    do {
                        _ = try await pipeline.transcribe(audio: silence, models: models, language: nil)
                    } catch {
                        speech = nil
                        throw error
                    }
                }
            case .metal(let engine):
                do {
                    // The first run builds the GPU's pipelines; later ones
                    // raise its clocks.
                    try engine.keepWarm()
                } catch {
                    speech = nil
                    throw error
                }
                // Job 0 comes from Settings (a download, an update); the
                // others from a key held down.
                if request.job != 0 { keepWarm(for: .seconds(60)) }
            }
        }
        if let folder = request.vocabularyModel {
            _ = try await boostingSession(DictationVocabulary.builtIn, folder: folder,
                                          confidenceGate: Self.hasConfidences(request.speechModel ?? .parakeetUltra))
        }
        if let folder = request.tidyModel {
            _ = try await tidyModel(folder).tidy("ok", names: [], deadline: .now + .seconds(5))
        }
    }

    private func transcribe(_ request: DictationRequest) async throws -> DictationEvent {
        stopWarming()
        guard let folder = request.speech, let audio = request.audio else { throw HelperError.nothingToHear }
        var timings: [String: Double] = [:]
        var clock = ContinuousClock.now
        func lap(_ name: String) {
            timings[name] = (ContinuousClock.now - clock).milliseconds
            clock = .now
        }
        var samples = Self.samples(audio)
        // Parakeet wants a second at least.
        if samples.count < Self.rate { samples += [Float](repeating: 0, count: Self.rate - samples.count) }
        let kind = request.speechModel ?? .parakeetUltra
        let engine = try await speechEngine(folder, kind: kind)
        lap("load")
        let checksNames = request.vocabularyModel != nil && !(request.terms ?? []).isEmpty
        let transcript: String
        let tokenTimings: [TokenTiming]?
        switch engine {
        case .parakeet(let manager):
            let result = try await transcribeParakeet(samples, with: manager)
            transcript = result.text
            tokenTimings = result.tokenTimings
        case .cohere(let pipeline, let models):
            let result = try await pipeline.transcribeLong(audio: samples, models: models, language: nil,
                                                           transcriptMode: .clean, skipSilentWindows: true)
            transcript = result.text
            tokenTimings = nil
        case .metal(let engine):
            // Each word's time, for the names pass alone: they cost the
            // alignment heads' run.
            let result = try engine.transcribe(samples, mode: .clean, language: "auto", timestamps: checksNames)
            transcript = result.text
            tokenTimings = checksNames ? Self.tokenTimings(result) : nil
        }
        lap("speech")
        let raw = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        var heard = raw
        if let ctcFolder = request.vocabularyModel, let terms = request.terms, !terms.isEmpty, let tokenTimings, !tokenTimings.isEmpty {
            let session = try await boostingSession(terms, folder: ctcFolder, confidenceGate: Self.hasConfidences(kind))
            // Only when a word looks like a name: the pass costs a second
            // model's run.
            if session.hasCTCRescoringCandidates(text: heard, tokenTimings: tokenTimings),
               let rescored = await session.rescore(text: heard, tokenTimings: tokenTimings, audioSamples: samples), rescored.wasModified
            {
                heard = rescored.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            lap("vocabulary")
        }
        heard = DictationText.withoutStumbles(DictationText.withoutFillers(heard))
        var text = heard
        var tidy = "off"
        if let folder = request.tidyModel, !heard.isEmpty {
            let tidier = try await tidyModel(folder)
            lap("tidy load")
            // Past this the person waits too long: the rest goes as heard.
            let deadline = ContinuousClock.now + .milliseconds(1500 + heard.utf8.count * 5)
            let outcome = try DictationTidy.tidy(heard, terms: request.terms ?? []) { piece, names in
                try tidier.tidy(piece, names: names, deadline: deadline)
            }
            text = outcome.text
            tidy = outcome.note
            lap("tidy")
        }
        return DictationEvent(job: request.job, raw: raw, heard: heard, text: text, tidy: tidy, timings: timings, done: true)
    }

    // MARK: Models

    private func transcribeParakeet(_ samples: [Float], with manager: AsrManager) async throws -> ASRResult {
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        return try await manager.transcribe(samples, decoderState: &state)
    }

    private func speechEngine(_ folder: String, kind: DictationSpeechModel) async throws -> Speech {
        if let speech, speech.folder == folder, speech.kind == kind { return speech.engine }
        speech = nil
        let root = URL(filePath: folder, directoryHint: .isDirectory)
        let engine: Speech
        switch kind {
        case .parakeetUltra:
            let models = try await AsrModels.load(from: root, version: .ultra)
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            engine = .parakeet(manager)
        case .cohereNano:
            // Made once from Cohere's weights, then mapped straight into
            // the GPU's memory.
            let bundle = try CohereConvert.bundle(in: root, revision: ModelFolder(url: root).revision ?? "")
            engine = .metal(try CohereMetal.Engine(folder: bundle))
        case .cohere:
            let assets = root.appending(path: "f16", directoryHint: .isDirectory)
            let models = try await CoherePipeline.loadModels(encoderDir: assets, decoderDir: assets, vocabDir: assets, model: .transcribe2)
            engine = .cohere(CoherePipeline(), models)
        }
        speech = (folder, kind, engine)
        return engine
    }

    /// While someone speaks, runs Nano on a second of silence every 200 ms,
    /// so the GPU's clocks are up when they stop (cohere-metal's README,
    /// "Latency after idle"). Ends at the next transcription, or `limit`
    /// after the last call; it doesn't put off the idle quit.
    private func keepWarm(for limit: Duration) {
        warmUntil = max(warmUntil, .now + limit)
        guard warming == nil else { return }
        warmings += 1
        let run = warmings
        warming = Task {
            while ContinuousClock.now < warmUntil {
                guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { break }
                if case .metal(let engine)? = speech?.engine { try? engine.keepWarm() }
            }
            if warmings == run { warming = nil }
        }
    }

    private func stopWarming() {
        warming?.cancel()
        warming = nil
        warmings += 1
        warmUntil = .now
    }

    // MARK: Heard while said

    /// A dictation Nano hears while it's said (`DictationLive`): its sound so
    /// far, and the sentences kept for good.
    private struct Live {
        let job: Int
        let vocabulary: String?
        let terms: [String]
        var audio: [Float] = []
        /// The sentences kept, as Nano wrote them and after the names pass.
        var raw: [String] = []
        var heard: [String] = []
        /// The first sample not kept yet, and how much sound the last run had.
        var start = 0
        var ran = 0
        /// Where runs begin: a little before `start`, so the words after a
        /// cut are heard with those before them (heard alone, « et » can
        /// come out « est », and a short last sentence in another language).
        /// The words that start before `boundary` (seconds from `context`)
        /// were kept already.
        var context = 0
        var boundary = 0.0
        /// What the last run heard from `start`, and the word after the last
        /// cut, as the run that cut heard it there.
        var previous: [DictationLive.Word]?
        var after: String?
        /// How many cuts lost or changed the word after them: 0 is right.
        var mismatches = 0
        var runs = 0
        var runTime = 0.0
        /// Why it can't be heard, told at `finish`.
        var error: String?

        /// Puts `samples` at `at` in the sound: after what came, or in the
        /// place of what came again.
        mutating func place(_ samples: [Float], at: Int?) {
            let at = max(0, at ?? audio.count)
            if at > audio.count { audio += [Float](repeating: 0, count: at - audio.count) }
            let overlap = min(audio.count - at, samples.count)
            if overlap > 0 { audio.replaceSubrange(at ..< at + overlap, with: samples[..<overlap]) }
            audio += samples[overlap...]
        }

        /// Counts the last cut as a loss when `text`, heard after it,
        /// doesn't start with the word the run that cut heard there.
        mutating func check(_ text: String) {
            if let after, !DictationLive.startsWith(text, word: after) { mismatches += 1 }
        }

        /// `text`, heard after the last cut, with its first letter as the
        /// run that cut wrote it.
        func continuing(_ text: String) -> String {
            DictationLive.continuing(text, like: after)
        }
    }

    /// Nano runs again once this much more sound came.
    private static let runEvery = 2 * rate
    /// Past this much sound not kept, a sentence is cut at a pause too.
    private static let longSentence = 8 * rate
    /// How much of the sound kept each run hears again before the rest.
    private static let contextLength = 3 * rate
    /// The GPU stays warm this long after the last piece of sound.
    private static let liveWarmth = Duration.seconds(2)

    /// Readies a dictation heard while it's said: the model and its first
    /// run, the names pass. A failure waits for `finish`.
    private func begin(_ request: DictationRequest) async {
        stopWarming()
        live = Live(job: request.job, vocabulary: request.vocabularyModel, terms: request.terms ?? [])
        do {
            guard let folder = request.speech,
                  case .metal(let engine) = try await speechEngine(folder, kind: request.speechModel ?? .cohereNano)
            else { throw HelperError.notLive }
            try engine.keepWarm()
            if let folder = request.vocabularyModel, let terms = request.terms, !terms.isEmpty {
                _ = try await boostingSession(terms, folder: folder, confidenceGate: false)
            }
            keepWarm(for: Self.liveWarmth)
        } catch {
            if live?.job == request.job { live?.error = Self.describe(error) }
        }
    }

    /// More of the sound: Nano runs again once enough came.
    private func append(_ request: DictationRequest) async {
        guard var session = live, session.job == request.job, session.error == nil, let audio = request.audio else { return }
        session.place(Self.samples(audio), at: request.at)
        live = session
        keepWarm(for: Self.liveWarmth)
        // Every 2 s of sound, and less often as the window grows with no
        // cut (a noisy room hides the pauses): each run hears it all again.
        let window = session.ran - session.context
        guard session.audio.count - session.ran >= max(Self.runEvery, window / 6) else { return }
        do {
            try await keepSentences()
        } catch {
            live?.error = Self.describe(error)
        }
    }

    /// Runs Nano on the sound not kept yet, after a little of what was kept,
    /// and keeps the sentences more speech follows, cut in the pause after
    /// them; in a long sentence, the words before a pause this run and the
    /// last heard alike.
    private func keepSentences() async throws {
        guard var session = live, case .metal(let engine)? = speech?.engine else { return }
        let clock = ContinuousClock.now
        session.ran = session.audio.count
        session.runs += 1
        let window = Array(session.audio[session.context...])
        let result = try engine.transcribe(window, mode: .clean, language: "auto", timestamps: true)
        let words = DictationText.timedWords(result.text, times: result.words.map { ($0.start, $0.end) })
        // The words not kept yet; times from the window's start.
        let first = words.firstIndex { $0.start >= session.boundary } ?? words.count
        let fresh = Array(words[first...])
        // Cut where the sound pauses too, not only the words' times, and
        // early enough that the next run hears the room before its first
        // word: else it loses that word.
        let rate = Double(Self.rate)
        func cut(after i: Int) -> Int? {
            DictationLive.pauseStart(window, from: Int(fresh[i].end * rate), to: Int(fresh[i + 1].start * rate))
        }
        // Both runs heard the words up to the cut and the one after it alike.
        let agreed = DictationLive.agreement(fresh, session.previous)
        var end = DictationLive.lastSentenceEnd(fresh) { $0 + 1 < agreed && cut(after: $0) != nil }
        if end == nil, session.audio.count - session.start >= Self.longSentence, let previous = session.previous {
            end = DictationLive.lastAgreedPause(fresh, previous: previous) { cut(after: $0) != nil }
        }
        session.previous = fresh
        if let last = end, let at = cut(after: last) {
            let kept = Array(fresh[...last])
            let text = kept.map(\.word).joined(separator: " ")
            let heard = await checkNames(text, words: kept, audio: Array(window[..<at]), in: session)
            session.check(text)
            session.raw.append(session.continuing(text))
            session.heard.append(session.continuing(heard))
            let sentence = DictationLive.endsSentence(fresh[last].word)
            Self.log(String(format: "live cut %.2f s in, %.2f s before the next word (%@)", Double(session.context + at) / rate,
                            fresh[last + 1].start - Double(at) / rate, sentence ? "sentence" : "pause"))
            // The next runs start a little before the cut; the words that
            // start past the middle of the pause are new.
            let cutAt = session.context + at
            let middle = Double(at) / rate + (fresh[last + 1].start - Double(at) / rate) / 2
            session.start = cutAt
            let context = max(0, cutAt - Self.contextLength)
            session.boundary = middle - Double(context - session.context) / rate
            session.context = context
            session.previous = nil
            session.after = fresh[last + 1].word
        }
        session.runTime += (ContinuousClock.now - clock).milliseconds
        if live?.job == session.job { live = session }
    }

    /// The key is up: the sound after the last cut goes through Nano, with a
    /// little of what was kept before it, and joins the sentences kept.
    private func finish(_ request: DictationRequest) async throws -> DictationEvent {
        stopWarming()
        guard var session = live, session.job == request.job else { throw HelperError.lost }
        live = nil
        if let error = session.error { throw HelperError.failed(error) }
        guard case .metal(let engine)? = speech?.engine else { throw HelperError.lost }
        if let audio = request.audio { session.place(Self.samples(audio), at: request.at) }
        var timings: [String: Double] = ["runs": Double(session.runs), "runs time": session.runTime,
                                         "kept": Double(session.start) / Double(Self.rate) * 1000]
        var clock = ContinuousClock.now
        let checksNames = session.vocabulary != nil && !session.terms.isEmpty
        func hear(from start: Int, timed: Bool) throws -> (window: [Float], words: [DictationLive.Word], timed: Bool) {
            var window = Array(session.audio[start...])
            if window.count < Self.rate { window += [Float](repeating: 0, count: Self.rate - window.count) }
            let result = try engine.transcribe(window, mode: .clean, language: "auto", timestamps: timed)
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return (window, DictationText.timedWords(text, times: result.words.map { ($0.start, $0.end) }), !result.words.isEmpty)
        }
        // The rest, with the words before the last cut; without them when
        // the words' times are missing, which tell them apart.
        var (window, words, timed) = try hear(from: session.context, timed: session.context < session.start || checksNames)
        if session.context < session.start {
            if timed {
                words = Array(words[(words.firstIndex { $0.start >= session.boundary } ?? words.count)...])
            } else {
                (window, words, timed) = try hear(from: session.start, timed: checksNames)
            }
        }
        timings["speech"] = (ContinuousClock.now - clock).milliseconds
        clock = .now
        let last = words.map(\.word).joined(separator: " ")
        var lastHeard = last
        if checksNames, timed {
            lastHeard = await checkNames(last, words: words, audio: window, in: session)
            timings["vocabulary"] = (ContinuousClock.now - clock).milliseconds
        }
        session.check(last)
        let raw = DictationLive.join(session.raw + [session.continuing(last)])
        let joined = DictationLive.join(session.heard + [session.continuing(lastHeard)])
        let heard = DictationText.withoutStumbles(DictationText.withoutFillers(joined))
        timings["cuts"] = Double(session.raw.count)
        timings["mismatches"] = Double(session.mismatches)
        return DictationEvent(job: request.job, raw: raw, heard: heard, text: heard, tidy: "off", timings: timings, done: true)
    }

    /// `text` with the names it got wrong written as spelled, when the
    /// names pass is on: its words timed in `audio`.
    private func checkNames(_ text: String, words: [DictationLive.Word], audio: [Float], in session: Live) async -> String {
        guard let folder = session.vocabulary, !session.terms.isEmpty, !words.isEmpty,
              let names = try? await boostingSession(session.terms, folder: folder, confidenceGate: false)
        else { return text }
        var audio = audio
        if audio.count < Self.rate { audio += [Float](repeating: 0, count: Self.rate - audio.count) }
        let timings = words.map { TokenTiming(token: "▁" + $0.word, tokenId: 0, startTime: $0.start, endTime: $0.end, confidence: 0) }
        guard names.hasCTCRescoringCandidates(text: text, tokenTimings: timings),
              let rescored = await names.rescore(text: text, tokenTimings: timings, audioSamples: audio), rescored.wasModified
        else { return text }
        return rescored.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A line in Swiftr's dictation log: times and levels, never words.
    private static func log(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    private static func samples(_ audio: Data) -> [Float] {
        audio.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    /// Nano's words as the names pass reads a transcript: one token for
    /// each, timed by the engine's word timestamps.
    private static func tokenTimings(_ transcript: CohereMetal.Engine.Transcript) -> [TokenTiming] {
        DictationText.timedWords(transcript.text, times: transcript.words.map { ($0.start, $0.end) }).map {
            TokenTiming(token: "▁" + $0.word, tokenId: 0, startTime: $0.start, endTime: $0.end, confidence: 0)
        }
    }

    /// Whether `kind` says how sure it heard each word: Parakeet's TDT
    /// does, Cohere doesn't.
    private static func hasConfidences(_ kind: DictationSpeechModel) -> Bool {
        kind == .parakeetUltra
    }

    /// The vocabulary pass for `terms`, kept while they stay the same.
    /// `confidenceGate`: a word heard with confidence that isn't spelled
    /// close to a name keeps its place (FluidAudio's gate, set for TDT's
    /// confidences, off for models that give none).
    private func boostingSession(_ terms: [String], folder: String, confidenceGate: Bool) async throws -> VocabularyBoostingSession {
        if ctc?.folder != folder {
            ctc = (folder, try await CtcModels.loadDirect(from: URL(filePath: folder, directoryHint: .isDirectory)))
            boosting = nil
        }
        if let boosting, boosting.key == terms, boosting.gate == confidenceGate { return boosting.session }
        guard let models = ctc?.models else { throw HelperError.nothingToHear }
        // "Composer Field", "swifter": how the speech model writes them.
        let vocabulary = CustomVocabularyContext(terms: terms.map { term in
            let forms = DictationVocabulary.heardAs(term)
            return CustomVocabularyTerm(text: term, aliases: forms.isEmpty ? nil : forms)
        })
        // Only words written close to a name are checked (FluidAudio's
        // check by sound alone is off: Parakeet CTC knows only English, and
        // took French words for names). A word heard with confidence that
        // isn't spelled close gets no help: a word heard right changed costs
        // more than a name missed.
        let session = try await VocabularyBoostingSession(vocabulary: vocabulary, ctcModels: models,
                                                          config: VocabularyRescorer.Config(spotterRescueEnabled: false,
                                                                                            confidentWordBiasGate: confidenceGate),
                                                          thresholds: .init(minSimilarity: 0.7))
        boosting = (terms, confidenceGate, session)
        return session
    }

    private func tidyModel(_ folder: String) async throws -> DictationTidier {
        if let tidier, tidier.folder == folder { return tidier }
        tidier = nil
        let loaded = try await DictationTidier(folder: folder)
        tidier = loaded
        return loaded
    }

    /// Quits once nothing was asked for a while: the next dictation starts
    /// a helper again, and loads its models again.
    private func waitIdle() {
        idle?.cancel()
        idle = Task {
            guard (try? await Task.sleep(for: Self.idleLimit)) != nil else { return }
            exit(0)
        }
    }

    /// The error's own sentence when it has one, else what Swift prints.
    private static func describe(_ error: any Error) -> String {
        if let text = (error as? LocalizedError)?.errorDescription { return text }
        if let text = (error as NSError).userInfo[NSLocalizedDescriptionKey] as? String { return text }
        return String(describing: error)
    }

    enum HelperError: LocalizedError {
        case nothingToHear
        /// The dictation's model hears it all at the end only.
        case notLive
        /// The dictation heard while said is gone: the helper started again.
        case lost
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .nothingToHear: "Nothing came to transcribe."
            case .notLive: "This speech model hears a dictation once it ends."
            case .lost: "The dictation was lost on its way."
            case .failed(let message): message
            }
        }
    }
}

private extension Duration {
    nonisolated var milliseconds: Double {
        Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
    }
}
