import AVFoundation
import Foundation
import HorneroCore
import Speech
import whisper

/// One dictation: audio goes in while he talks, partial text comes out, final text at the end.
protocol DictationSession: AnyObject {
    var onPartial: ((String) -> Void)? { get set }
    func append(_ samples: [Float])
    func finish(_ done: @escaping (Result<String, Error>) -> Void)
    func cancel()
}

struct EngineError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

// MARK: - Audio helpers

enum AudioUtil {
    static let rate: Double = 16000

    /// Any audio file -> 16 kHz mono Float32 samples.
    static func load(_ url: URL) throws -> [Float] {
        let f = try AVAudioFile(forReading: url)
        let inFmt = f.processingFormat
        let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        guard let conv = AVAudioConverter(from: inFmt, to: outFmt) else { throw EngineError(message: "cannot convert audio") }
        let inBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: AVAudioFrameCount(f.length))!
        try f.read(into: inBuf)
        let cap = AVAudioFrameCount(Double(inBuf.frameLength) * rate / inFmt.sampleRate) + 1024
        let outBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: cap)!
        var fed = false
        var err: NSError?
        conv.convert(to: outBuf, error: &err) { _, st in
            if fed { st.pointee = .endOfStream; return nil }
            fed = true; st.pointee = .haveData; return inBuf
        }
        if let err { throw err }
        return Array(UnsafeBufferPointer(start: outBuf.floatChannelData![0], count: Int(outBuf.frameLength)))
    }

    /// RMS per 30 ms frame.
    static func frameRMS(_ s: ArraySlice<Float>, frame: Int = 480) -> [Float] {
        var out: [Float] = []
        var i = s.startIndex
        while i + frame <= s.endIndex {
            var acc: Float = 0
            for j in i..<(i + frame) { acc += s[j] * s[j] }
            out.append((acc / Float(frame)).squareRoot())
            i += frame
        }
        return out
    }

    /// True when there is enough voice to be worth transcribing (guards against
    /// the model inventing "Thank you." out of silence).
    static func hasSpeech(_ s: ArraySlice<Float>) -> Bool {
        let rms = frameRMS(s)
        guard rms.count >= 8 else { return false }
        let sorted = rms.sorted()
        let floor = sorted[sorted.count / 10]
        let thr = max(0.006, floor * 3)
        return rms.filter { $0 > thr }.count >= 8
    }

    /// Index of the quietest 250 ms inside [from, to), to cut long dictations between words.
    static func quietestCut(_ s: [Float], from: Int, to: Int) -> Int {
        let win = 4000
        var best = from, bestE = Float.greatestFiniteMagnitude
        var i = from
        while i + win <= min(to, s.count) {
            var e: Float = 0
            var j = i
            while j < i + win { e += abs(s[j]); j += 4 }
            if e < bestE { bestE = e; best = i + win / 2 }
            i += 800
        }
        return best
    }
}

// MARK: - whisper.cpp

final class AbortFlag: @unchecked Sendable {
    var value = false
}

/// whisper.cpp with the large-v3-turbo model on the Metal GPU. Loaded once, kept warm.
final class WhisperModel: @unchecked Sendable {
    let ctx: OpaquePointer
    let queue = DispatchQueue(label: "hornero.whisper", qos: .userInitiated)
    let loadSeconds: Double

    static func defaultModelURL() -> URL? {
        let name = "ggml-large-v3-turbo-q5_0.bin"
        var candidates: [URL] = []
        if let r = Bundle.main.resourceURL { candidates.append(r.appendingPathComponent("models/\(name)")) }
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        candidates.append(exe.appendingPathComponent("../../../models/\(name)").standardized)
        candidates.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("models/\(name)"))
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    init?(path: String, quiet: Bool = true) {
        if quiet {
            whisper_log_set({ _, _, _ in }, nil)
        }
        let t0 = Date()
        var cp = whisper_context_default_params()
        cp.use_gpu = true
        cp.flash_attn = true
        guard let c = whisper_init_from_file_with_params(path, cp) else { return nil }
        ctx = c
        loadSeconds = Date().timeIntervalSince(t0)
    }

    deinit { whisper_free(ctx) }

    /// Picks English or Spanish from the first seconds of audio. Call on `queue`.
    func detectEnglishOrSpanish(_ s: ArraySlice<Float>) -> String {
        let n = min(s.count, Int(AudioUtil.rate * 8))
        let arr = Array(s.prefix(n))
        guard whisper_pcm_to_mel(ctx, arr, Int32(arr.count), 4) == 0 else { return "en" }
        var probs = [Float](repeating: 0, count: Int(whisper_lang_max_id()) + 1)
        _ = whisper_lang_auto_detect(ctx, 0, 4, &probs)
        let en = probs[Int(whisper_lang_id("en"))], es = probs[Int(whisper_lang_id("es"))]
        return es > en ? "es" : "en"
    }

    static let beamSize = Int(ProcessInfo.processInfo.environment["HORNERO_BEAM"] ?? "") ?? 5

    /// The text that gets typed. Long speech is read in pieces of up to 28 s, cut at quiet points, so a slip in one
    /// piece can't take the next one with it. Each piece is read twice, quickly and carefully, and the careful reading
    /// is used only when it agrees with the quick one in length and isn't stuck. (15 Dec 2026: the careful reading alone
    /// lost half of a 53 s recording.) Call on `queue`.
    func transcribeFinal(_ s: ArraySlice<Float>, language: String, prompt: String?) -> String {
        let all = Array(s), longest = Int(AudioUtil.rate * 28)
        var at = 0, out = ""
        while at < all.count {
            let cut = all.count - at <= longest ? all.count
                : AudioUtil.quietestCut(all, from: at + Int(AudioUtil.rate * 16), to: at + longest)
            out = WhisperSession.join(out, piece(all[at..<cut], language: language, prompt: prompt))
            at = cut
        }
        return Loops.collapse(out)
    }

    private func piece(_ s: ArraySlice<Float>, language: String, prompt: String?) -> String {
        var quick = transcribe(s, language: language, prompt: prompt, fast: false, beam: 1) ?? ""
        if Loops.isStuck(quick) || quick.isEmpty {
            let plain = transcribe(s, language: language, prompt: nil, fast: false, beam: 1) ?? ""
            if !plain.isEmpty, quick.isEmpty || !Loops.isStuck(plain) { quick = plain }
        }
        guard Self.beamSize > 1, !quick.isEmpty,
              let careful = transcribe(s, language: language, prompt: prompt, fast: false, beam: Self.beamSize) else { return quick }
        return Loops.prefer(careful, over: quick) ? careful : quick
    }

    /// Transcribes samples (16 kHz mono). Call on `queue`. Returns nil if aborted.
    func transcribe(_ s: ArraySlice<Float>, language: String, prompt: String?, fast: Bool, beam: Int = 1, abort: AbortFlag? = nil) -> String? {
        guard AudioUtil.hasSpeech(s) else { return "" }
        var p = whisper_full_default_params(beam > 1 ? WHISPER_SAMPLING_BEAM_SEARCH : WHISPER_SAMPLING_GREEDY)
        if beam > 1 { p.beam_search.beam_size = Int32(beam) }
        p.n_threads = 4
        // Over 30 s the model needs its timestamps to step from one 30 s window to the next;
        // without them it can skip a sentence at the seam.
        p.no_timestamps = s.count <= Int(AudioUtil.rate * 29)
        p.print_progress = false
        p.print_realtime = false
        p.print_timestamps = false
        p.print_special = false
        p.suppress_blank = true
        p.no_context = true
        if fast { p.temperature_inc = 0 }
        var abortBox: Unmanaged<AbortFlag>? = nil
        if let abort {
            abortBox = Unmanaged.passRetained(abort)
            p.abort_callback = { ud in
                guard let ud else { return false }
                return Unmanaged<AbortFlag>.fromOpaque(ud).takeUnretainedValue().value
            }
            p.abort_callback_user_data = abortBox!.toOpaque()
        }
        defer { abortBox?.release() }
        let arr = Array(s)
        let rc: Int32 = language.withCString { lang in
            p.language = lang
            if let prompt, !prompt.isEmpty {
                return prompt.withCString { pr in
                    p.initial_prompt = pr
                    return whisper_full(ctx, p, arr, Int32(arr.count))
                }
            }
            return whisper_full(ctx, p, arr, Int32(arr.count))
        }
        if abort?.value == true { return nil }
        guard rc == 0 else { return nil }
        var text = ""
        for i in 0..<whisper_full_n_segments(ctx) {
            if let c = whisper_full_get_segment_text(ctx, i) { text += String(cString: c) }
        }
        return Self.scrub(text)
    }

    /// Removes non-speech tags the model sometimes prints.
    static func scrub(_ t: String) -> String {
        var s = t.replacingOccurrences(of: "\\[[A-Z_ ]+\\]", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\((?i:music|applause|silence|laughs|inaudible)\\)", with: "", options: .regularExpression)
        return s.replacingOccurrences(of: "[ ]{2,}", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Live session on whisper.cpp: re-reads the newest audio about every 0.6 s for the pill,
/// commits long stretches at quiet points, and does one full pass over the rest at the end.
final class WhisperSession: DictationSession, @unchecked Sendable {
    var onPartial: ((String) -> Void)?
    private let model: WhisperModel
    private var language: String
    private let prompt: String?
    private let lock = NSLock()
    private var samples: [Float] = []
    private var lastPartialAt = 0
    private var busy = false
    private var finished = false
    private let abort = AbortFlag()
    private var committed = ""      // only touched on model.queue
    private var commitAt = 0        // only touched on model.queue
    private var timer: DispatchSourceTimer?
    private let partialsEnabled: Bool

    static let commitAfter = Int(AudioUtil.rate * 24)
    /// Up to two minutes, the final text comes from one pass over the whole recording.
    static let singlePassMax = Int(AudioUtil.rate * 120)

    init(model: WhisperModel, language: String, prompt: String?, partials: Bool = true) {
        self.model = model
        self.language = language
        self.prompt = prompt
        self.partialsEnabled = partials
        if partials {
            let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
            t.schedule(deadline: .now() + 0.7, repeating: 0.6)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    func append(_ s: [Float]) {
        lock.lock(); samples.append(contentsOf: s); lock.unlock()
    }

    private func snapshot() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        return samples
    }

    /// All the audio so far (for the name checker).
    func audioSoFar() -> [Float] { snapshot() }

    private func tick() {
        lock.lock()
        let n = samples.count
        let go = !busy && !finished && n >= Int(AudioUtil.rate * 0.8) && n - lastPartialAt >= Int(AudioUtil.rate * 0.3)
        if go { busy = true; lastPartialAt = n }
        lock.unlock()
        guard go else { return }
        model.queue.async { [weak self] in
            guard let self else { return }
            defer { self.lock.lock(); self.busy = false; self.lock.unlock() }
            if self.abort.value { return }
            let all = self.snapshot()
            if self.language == "auto" { self.language = self.model.detectEnglishOrSpanish(all[...]) }
            self.commitIfLong(all)
            guard let tail = self.model.transcribe(all[self.commitAt...], language: self.language, prompt: self.prompt, fast: true, abort: self.abort) else { return }
            let text = Self.join(self.committed, tail)
            DispatchQueue.main.async { if !self.finished { self.onPartial?(text) } }
        }
    }

    /// Runs on model.queue.
    private func commitIfLong(_ all: [Float]) {
        while all.count - commitAt > Self.commitAfter {
            let cut = AudioUtil.quietestCut(all, from: commitAt + Int(AudioUtil.rate * 14), to: commitAt + Int(AudioUtil.rate * 23))
            committed = Self.join(committed, model.transcribeFinal(all[commitAt..<cut], language: language, prompt: prompt))
            commitAt = cut
        }
    }

    static func join(_ a: String, _ b: String) -> String {
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        return a + " " + b
    }

    func finish(_ done: @escaping (Result<String, Error>) -> Void) {
        lock.lock(); finished = true; lock.unlock()
        timer?.cancel(); timer = nil
        abort.value = true // stop an in-flight partial right away
        model.queue.async { [self] in
            abort.value = false
            let all = snapshot()
            if language == "auto" { language = model.detectEnglishOrSpanish(all[...]) }
            let text: String
            if all.count <= Self.singlePassMax {
                // one pass over everything: best accuracy, about 0.3 s per 30 s of speech here
                text = model.transcribeFinal(all[...], language: language, prompt: prompt)
            } else {
                commitIfLong(all)
                let tail = model.transcribeFinal(all[commitAt...], language: language, prompt: prompt)
                text = Self.join(committed, tail)
            }
            DispatchQueue.main.async { done(.success(text)) }
        }
    }

    func cancel() {
        lock.lock(); finished = true; lock.unlock()
        timer?.cancel(); timer = nil
        abort.value = true
    }

    var detectedLanguage: String { language }
}

// MARK: - Apple SpeechAnalyzer (optional, lighter)

/// Apple's on-device SpeechTranscriber (macOS 26). No download in Hornero; uses the
/// language assets already on the Mac (English is installed here, Spanish is not).
final class AppleSession: DictationSession, @unchecked Sendable {
    var onPartial: ((String) -> Void)?
    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let format: AVAudioFormat
    private let converter: AVAudioConverter
    private let cont: AsyncStream<AnalyzerInput>.Continuation
    private let stream: AsyncStream<AnalyzerInput>
    private var finals = ""
    private var volatile = ""
    private var reader: Task<Void, Error>?
    private let inFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioUtil.rate, channels: 1, interleaved: false)!

    static func make(language: String, hints: [String]) async throws -> AppleSession {
        let id = language == "es" ? "es-US" : "en-US"
        let locale = Locale(identifier: id)
        let installed = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }
        guard installed.contains(id) else {
            throw EngineError(message: "Apple speech for \(language == "es" ? "Spanish" : "English") is not on this Mac. Use the Whisper engine.")
        }
        let t = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        guard let fmt = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else {
            throw EngineError(message: "Apple speech is not available.")
        }
        let a = SpeechAnalyzer(modules: [t], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        if !hints.isEmpty {
            let c = AnalysisContext()
            c.contextualStrings[.general] = hints
            try? await a.setContext(c)
        }
        try await a.prepareToAnalyze(in: fmt)
        let s = AppleSession(transcriber: t, analyzer: a, format: fmt)
        try await a.start(inputSequence: s.stream)
        s.startReading()
        return s
    }

    private init(transcriber: SpeechTranscriber, analyzer: SpeechAnalyzer, format: AVAudioFormat) {
        self.transcriber = transcriber
        self.analyzer = analyzer
        self.format = format
        self.converter = AVAudioConverter(from: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioUtil.rate, channels: 1, interleaved: false)!, to: format)!
        (stream, cont) = AsyncStream.makeStream(of: AnalyzerInput.self)
    }

    private func startReading() {
        reader = Task { [weak self] in
            guard let self else { return }
            for try await r in self.transcriber.results {
                let s = String(r.text.characters)
                if r.isFinal { self.finals += s; self.volatile = "" } else { self.volatile = s }
                let text = (self.finals + self.volatile).trimmingCharacters(in: .whitespaces)
                await MainActor.run { self.onPartial?(text) }
            }
        }
    }

    func append(_ s: [Float]) {
        guard !s.isEmpty, let b = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: AVAudioFrameCount(s.count)) else { return }
        b.frameLength = AVAudioFrameCount(s.count)
        s.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: s.count) }
        let cap = AVAudioFrameCount(Double(s.count) * format.sampleRate / AudioUtil.rate) + 64
        guard let ob = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: cap) else { return }
        var fed = false
        var err: NSError?
        converter.convert(to: ob, error: &err) { _, st in
            if fed { st.pointee = .noDataNow; return nil }
            fed = true; st.pointee = .haveData; return b
        }
        if ob.frameLength > 0 { cont.yield(AnalyzerInput(buffer: ob)) }
    }

    func finish(_ done: @escaping (Result<String, Error>) -> Void) {
        cont.finish()
        Task {
            do {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                _ = try await reader?.value
                let text = finals.trimmingCharacters(in: .whitespaces)
                await MainActor.run { done(.success(text)) }
            } catch {
                await MainActor.run { done(.failure(error)) }
            }
        }
    }

    func cancel() {
        cont.finish()
        Task { await analyzer.cancelAndFinishNow() }
    }
}
