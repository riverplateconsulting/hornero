import Foundation
import HorneroCore

/// Runs the name checker helper (names_helper.py with its own Python and model in
/// ~/Library/Application Support/Hornero/names) and talks to it over a pipe. No port, no files,
/// no audio on disk. If it is missing, still loading, slow or gone, Hornero just uses Whisper's text.
@MainActor
final class NameChecker {
    enum State: Equatable { case off, missing, loading, ready, failed }
    private(set) var state: State = .off { didSet { if state != oldValue { onState?() } } }
    var onState: (() -> Void)?

    private var proc: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var nextID = 0
    private var arrived: [Int: String] = [:]            // answers not yet collected
    private var waiting: [Int: (String?) -> Void] = [:]
    private var writing = false
    private var crashes: [Date] = []
    private var wanted = false
    private let io = DispatchQueue(label: "hornero.names.io", qos: .userInitiated)

    static let longest = 120.0            // seconds of audio; longer dictations are Whisper's alone
    static let wait = 0.7                 // the most Hornero waits for it after Whisper is done

    static var python: URL { AppPaths.names.appendingPathComponent("venv/bin/python3") }
    static var model: URL { AppPaths.names.appendingPathComponent("model", isDirectory: true) }
    static var script: URL? {
        var c: [URL] = []
        if let r = Bundle.main.resourceURL { c.append(r.appendingPathComponent("names_helper.py")) }
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        c.append(exe.appendingPathComponent("../../../names/helper.py").standardized)      // a run from .build
        return c.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static var installed: Bool {
        FileManager.default.isExecutableFile(atPath: python.path)
            && FileManager.default.fileExists(atPath: model.appendingPathComponent("model.safetensors").path)
            && script != nil
    }

    var statusText: String {
        switch state {
        case .off: return "Starts a few seconds after Hornero opens."
        case .missing: return "Not set up on this Mac (see README: Name checker). Hornero uses Whisper alone."
        case .loading: return "Starting up (a few seconds). Until then Hornero uses Whisper alone."
        case .ready: return "On. It only swaps in names from your word list."
        case .failed: return "Stopped working, so Hornero uses Whisper alone. Switch it off and on to retry."
        }
    }

    func start() {
        wanted = true
        guard proc == nil else { return }
        guard Self.installed, let script = Self.script else { state = .missing; return }
        let p = Process()
        p.executableURL = Self.python
        p.arguments = ["-I", "-B", script.path, Self.model.path]
        p.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8",
                         "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1",
                         "HF_HOME": AppPaths.names.appendingPathComponent("hf").path]
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }      // the helper closed its end
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(d, from: p) } }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.exited(proc) } }
        }
        do { try p.run() } catch { state = .failed; return }
        proc = p
        input = inPipe.fileHandleForWriting
        buffer = Data()
        writing = false
        state = .loading
    }

    func stop() {
        wanted = false
        let p = proc
        proc = nil
        try? input?.close()                  // the helper exits on its own when the pipe closes
        input = nil
        if let p, p.isRunning { DispatchQueue.global().asyncAfter(deadline: .now() + 1) { if p.isRunning { p.terminate() } } }
        failAll()
        state = .off
    }

    /// Sends a finished dictation's audio. Returns a ticket, or nil when it can't take it now.
    func request(_ samples: [Float], language: String, context: String) -> Int? {
        guard state == .ready, !writing, let input, samples.count >= Int(AudioUtil.rate * 0.3),
              Double(samples.count) <= Self.longest * AudioUtil.rate else { return nil }
        nextID += 1
        let id = nextID
        let head: [String: Any] = ["id": id, "lang": language, "context": context, "n": samples.count]
        guard var data = try? JSONSerialization.data(withJSONObject: head) else { return nil }
        data.append(0x0A)
        samples.withUnsafeBufferPointer { data.append(UnsafeBufferPointer(start: UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: UInt8.self), count: $0.count * 4)) }
        writing = true
        io.async { [weak self] in
            var ok = true
            do { try input.write(contentsOf: data) } catch { ok = false }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.writing = false; if !ok { self?.arrived[id] = nil } } }
        }
        return id
    }

    /// Hands back the helper's text for a ticket: right away if it is in, otherwise as soon as it
    /// arrives, or nil after `within` seconds.
    func collect(_ id: Int, within: TimeInterval, _ done: @escaping (String?) -> Void) {
        if let t = arrived.removeValue(forKey: id) { done(t); return }
        guard state == .ready || state == .loading else { done(nil); return }
        waiting[id] = done
        DispatchQueue.main.asyncAfter(deadline: .now() + within) { [weak self] in
            MainActor.assumeIsolated { self?.waiting.removeValue(forKey: id)?(nil) }
        }
    }

    /// Forget a ticket (the dictation was cancelled).
    func drop(_ id: Int) {
        arrived[id] = nil
        waiting[id] = nil
    }

    private func received(_ d: Data, from p: Process) {
        guard p === proc else { return }
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            if obj["ready"] as? Bool == true { state = .ready; continue }
            if obj["fatal"] != nil { state = .failed; continue }
            guard let id = obj["id"] as? Int else { continue }
            let text = obj["text"] as? String                 // nil for "skipped" or "error"
            if let w = waiting.removeValue(forKey: id) { w(text) }
            else if let text, id > nextID - 3 { arrived[id] = text }
            arrived = arrived.filter { $0.key > nextID - 3 }
        }
    }

    private func exited(_ p: Process) {
        guard p === proc else { return }
        proc = nil
        input = nil
        failAll()
        state = .failed
        // started again a little later, a few times at most
        crashes = crashes.filter { $0.timeIntervalSinceNow > -600 } + [Date()]
        guard wanted, crashes.count <= 3 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            MainActor.assumeIsolated { if let self, self.wanted, self.proc == nil { self.start() } }
        }
    }

    private func failAll() {
        let w = waiting
        waiting = [:]
        arrived = [:]
        for (_, f) in w { f(nil) }
    }
}
