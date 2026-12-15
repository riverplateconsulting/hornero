import AppKit
import Foundation
import HorneroCore
import whisper

/// Command-line test modes. None of them touch the microphone, the clipboard, the keyboard,
/// or ask for any permission.
enum TestModes {
    static func arg(_ name: String, _ args: [String]) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    // MARK: transcribe

    /// Hornero --transcribe <audio> [--lang en|es|auto] [--engine whisper|apple] [--no-cleanup]
    ///          [--vocab <file>|--no-vocab] [--live]
    /// --live feeds the audio in 100 ms chunks at real-time pace, as the microphone would,
    /// and reports how long the final text takes after the "key release" at the end.
    static func transcribe(_ args: [String]) async -> Int32 {
        guard let path = arg("--transcribe", args) else { print("usage: Hornero --transcribe <audio>"); return 2 }
        let lang = arg("--lang", args) ?? "en"
        let engine = arg("--engine", args) ?? "whisper"
        let cleanup = !args.contains("--no-cleanup")
        let live = args.contains("--live")
        var vocab = Vocabulary.parse(DefaultVocabulary.text)
        if args.contains("--no-vocab") { vocab = Vocabulary() }
        if let v = arg("--vocab", args) { vocab = Vocabulary.load(from: URL(fileURLWithPath: v)) }
        let samples: [Float]
        do { samples = try AudioUtil.load(URL(fileURLWithPath: path)) } catch { print("cannot read audio: \(error)"); return 1 }
        let dur = Double(samples.count) / AudioUtil.rate
        print(String(format: "audio: %@  %.2f s  lang=%@  engine=%@  cleanup=%@  vocab terms=%d", (path as NSString).lastPathComponent, dur, lang, engine, cleanup ? "on" : "off", vocab.hintTerms.count))
        let prompt = vocab.hintTerms.isEmpty ? nil : vocab.hintTerms.joined(separator: ", ") + "."

        var raw = ""
        var t = Date()
        var partials = 0
        var firstPartial: Double? = nil
        var finalLatency = 0.0

        func runSession(_ session: DictationSession) async -> String {
            let start = Date()
            session.onPartial = { _ in
                partials += 1
                if firstPartial == nil { firstPartial = Date().timeIntervalSince(start) }
            }
            let chunk = Int(AudioUtil.rate * 0.1)
            var i = 0
            while i < samples.count {
                let j = min(samples.count, i + chunk)
                session.append(Array(samples[i..<j]))
                i = j
                if live {
                    let target = start.addingTimeInterval(Double(i) / AudioUtil.rate)
                    let w = target.timeIntervalSinceNow
                    if w > 0 { try? await Task.sleep(nanoseconds: UInt64(w * 1e9)) }
                }
            }
            let released = Date()
            let text: String = await withCheckedContinuation { c in
                session.finish { r in
                    c.resume(returning: (try? r.get()) ?? "")
                }
            }
            finalLatency = Date().timeIntervalSince(released)
            return text
        }

        if engine == "apple" {
            do {
                let s = try await AppleSession.make(language: lang, hints: vocab.hintTerms)
                print(String(format: "setup: %.3f s", Date().timeIntervalSince(t)))
                t = Date()
                raw = await runSession(s)
            } catch { print("apple engine: \(error.localizedDescription)"); return 1 }
        } else {
            guard let url = WhisperModel.defaultModelURL(), let model = WhisperModel(path: url.path) else {
                print("whisper model not found"); return 1
            }
            print(String(format: "model load: %.3f s (%@)", model.loadSeconds, url.lastPathComponent))
            // warm-up on one second of silence plus noise, as the app does at launch
            _ = model.queue.sync { model.transcribe(ArraySlice((0..<16000).map { _ in Float.random(in: -0.02...0.02) }), language: "en", prompt: nil, fast: true) }
            t = Date()
            let s = WhisperSession(model: model, language: lang, prompt: prompt, partials: live)
            raw = await runSession(s)
        }
        let total = Date().timeIntervalSince(t)
        let c0 = Date()
        let clean = TextCleanup.process(raw, vocabulary: vocab, options: .init(cleanup: cleanup, language: lang))
        let cleanTime = Date().timeIntervalSince(c0)
        if live {
            print(String(format: "live: %d partial updates, first after %.2f s; release -> final text %.3f s; clean-up %.4f s", partials, firstPartial ?? -1, finalLatency, cleanTime))
        } else {
            print(String(format: "transcribe: %.3f s for %.2f s of audio (%.0fx real time); clean-up %.4f s", total, dur, dur / max(total, 0.001), cleanTime))
        }
        print("RAW:   \(raw)")
        print("CLEAN: \(clean)")
        print("WORDS: \(TextCleanup.wordCount(clean))")
        return 0
    }

    // MARK: render

    static let shortText = "Can you send Sam the new garden plan before Friday?"
    static let longText = """
    Okay, for the garden club newsletter, I want the opening to stay short. Thank Sam for the seedlings, confirm the plant swap on Thursday at two, and link the sign-up page so people can see what's on offer before they come.

    Then update the volunteer list and mark the hall booking as done. After that, pull last month's numbers from the shared sheet, compare them with the month before, and tell me where the show rate dropped so we can fix it before the weekend.
    """

    struct Shot { var name: String; var model: PillModel }

    static func shots() -> [Shot] {
        var out: [Shot] = []
        func m(_ phase: PillPhase, settled: String = "", fresh: String = "", level: Float = 0, locked: Bool = false, message: String? = nil, words: Int = 0, tick: Int = 0) -> PillModel {
            PillModel(phase: phase, settled: settled, fresh: fresh, level: level, locked: locked, message: message, words: words, tick: tick, keyName: ProcessInfo.processInfo.environment["HORNERO_RENDER_KEY"] ?? "right ⌥")
        }
        let cut = longText.range(of: " me where the show")!.lowerBound
        let longSettled = String(longText[..<cut])
        let longFresh = String(longText[cut...]).trimmingCharacters(in: .whitespaces)
        out.append(Shot(name: "01-appear", model: m(.appear, tick: 2)))
        out.append(Shot(name: "02-listening-empty", model: m(.listening, level: 0.05)))
        out.append(Shot(name: "03-listening-short", model: m(.listening, settled: "Can you send Sam the new", fresh: "garden plan before", level: 0.7, tick: 1)))
        out.append(Shot(name: "04-listening-long", model: m(.listening, settled: longSettled, fresh: longFresh, level: 0.35, tick: 2)))
        out.append(Shot(name: "05-handsfree-long", model: m(.listening, settled: longSettled, fresh: longFresh, level: 0.5, locked: true, tick: 0)))
        out.append(Shot(name: "05b-listening-overflow", model: m(.listening, settled: longText + "\n\n" + longSettled, fresh: longFresh, level: 0.2, tick: 4)))
        out.append(Shot(name: "06-thinking-short", model: m(.thinking, settled: shortText, tick: 3)))
        out.append(Shot(name: "07-thinking-long", model: m(.thinking, settled: longText, tick: 7)))
        out.append(Shot(name: "08-done", model: m(.done, message: "Typed into Mail", words: 11, tick: 6)))
        out.append(Shot(name: "09-done-long", model: m(.done, message: "Typed into Notes", words: 98, tick: 3)))
        out.append(Shot(name: "10-notice-clipboard", model: m(.notice, message: "No text box in front, so it's on your clipboard. Press ⌘V to paste.", words: 11)))
        out.append(Shot(name: "11-error-password", model: m(.error, message: "That's a password field. Hornero doesn't listen or type there.")))
        out.append(Shot(name: "12-error-mic", model: m(.error, message: "Microphone is off for Hornero. Allow it in System Settings › Privacy › Microphone.", tick: 9)))
        out.append(Shot(name: "13-error-nothing", model: m(.error, message: "Didn't catch any words. Try again a little closer to the mic.")))
        return out
    }

    /// Fake app windows behind the pill, light and dark, so contrast can be judged.
    static func drawBackdrop(_ r: CGRect, dark: Bool) {
        (dark ? NSColor(hex: 0x1E1F22) : NSColor(hex: 0xFFFFFF)).setFill()
        r.fill()
        let line = dark ? NSColor(white: 1, alpha: 0.10) : NSColor(white: 0, alpha: 0.07)
        line.setFill()
        var y = r.maxY - 40
        var i = 0
        while y > r.minY + 10 {
            let w = r.width * (i % 3 == 2 ? 0.45 : 0.8)
            NSBezierPath(roundedRect: CGRect(x: r.minX + 30, y: y, width: w, height: 10), xRadius: 5, yRadius: 5).fill()
            y -= 26; i += 1
        }
    }

    static func png(size: CGSize, scale: CGFloat = 2, _ draw: (CGRect) -> Void) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = ctx
        ctx.cgContext.interpolationQuality = .none
        draw(CGRect(origin: .zero, size: size))
        ctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    /// Hornero --render <dir>: every state, light and dark, plus one sheet with all of them.
    static func render(_ args: [String]) -> Int32 {
        guard let dir = arg("--render", args) else { print("usage: Hornero --render <dir>"); return 2 }
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        Theme.registerFonts()
        let shots = shots()
        let cell = CGSize(width: PillLayout.wide + 2 * PillLayout.side + 40, height: 0)
        var heights: [CGFloat] = []
        for s in shots {
            let ws = PillLayout.windowSize(s.model)
            let size = CGSize(width: cell.width, height: ws.height + 30)
            heights.append(size.height)
            for dark in [false, true] {
                let data = png(size: size) { r in
                    drawBackdrop(r, dark: dark)
                    PillDrawing.draw(s.model, in: CGRect(x: r.midX - ws.width / 2, y: r.minY + 8, width: ws.width, height: ws.height))
                }
                let name = "\(s.name)-\(dark ? "dark" : "light").png"
                try? data?.write(to: out.appendingPathComponent(name))
            }
        }
        // contact sheet: light column and dark column, one row per state
        let labelW: CGFloat = 0
        let gap: CGFloat = 0
        let sheet = CGSize(width: labelW + 2 * cell.width + gap, height: heights.reduce(0, +) + 60)
        let data = png(size: sheet, scale: 1.5) { r in
            Theme.paper.setFill(); r.fill()
            let title = NSAttributedString(string: "Hornero · every state, over a light and a dark app", attributes: [.font: Theme.fraunces(22, .semibold), .foregroundColor: Theme.ink])
            title.draw(at: CGPoint(x: 24, y: r.maxY - 42))
            var y = r.maxY - 60
            for (i, s) in shots.enumerated() {
                let h = heights[i]
                y -= h
                for (col, dark) in [false, true].enumerated() {
                    let cr = CGRect(x: labelW + CGFloat(col) * (cell.width + gap), y: y, width: cell.width, height: h)
                    drawBackdrop(cr, dark: dark)
                    let ws = PillLayout.windowSize(s.model)
                    PillDrawing.draw(s.model, in: CGRect(x: cr.midX - ws.width / 2, y: cr.minY + 8, width: ws.width, height: ws.height))
                    let lab = NSAttributedString(string: s.name, attributes: [.font: Theme.inter(11, .semibold), .foregroundColor: dark ? NSColor(white: 1, alpha: 0.6) : NSColor(white: 0, alpha: 0.45)])
                    lab.draw(at: CGPoint(x: cr.minX + 10, y: cr.maxY - 18))
                }
            }
        }
        try? data?.write(to: out.appendingPathComponent("00-all-states-sheet.png"))
        // sprite sheet at 8x
        let states = SpriteState.allCases
        let px: CGFloat = 8
        let fw = CGFloat(SpriteSheet.width) * px, fh = CGFloat(SpriteSheet.height) * px
        let cols = states.map { SpriteRenderer.shared.frameCount($0) }.max() ?? 1
        let sp = png(size: CGSize(width: 140 + CGFloat(cols) * (fw + 16), height: CGFloat(states.count) * (fh + 16) + 16), scale: 1) { r in
            Theme.paper.setFill(); r.fill()
            for (si, st) in states.enumerated() {
                let y = r.maxY - CGFloat(si + 1) * (fh + 16)
                NSAttributedString(string: st.rawValue, attributes: [.font: Theme.fraunces(22), .foregroundColor: Theme.ink]).draw(at: CGPoint(x: 16, y: y + fh / 2 - 12))
                for f in 0..<SpriteRenderer.shared.frameCount(st) {
                    let ctx = NSGraphicsContext.current!.cgContext
                    ctx.interpolationQuality = .none
                    if let img = SpriteRenderer.shared.image(st, f) {
                        ctx.draw(img, in: CGRect(x: 140 + CGFloat(f) * (fw + 16), y: y, width: fw, height: fh))
                    }
                }
            }
        }
        try? sp?.write(to: out.appendingPathComponent("00-sprite-sheet.png"))
        // listening animation strip: 12 ticks at 10 fps with a rising and falling voice
        let levels: [Float] = [0.05, 0.1, 0.3, 0.55, 0.8, 0.7, 0.4, 0.2, 0.6, 0.9, 0.3, 0.05]
        let one = PillModel(phase: .listening, settled: "Can you send Sam", fresh: "the new", level: 0, tick: 0)
        let ws = PillLayout.windowSize(one)
        let strip = png(size: CGSize(width: 4 * (ws.width * 0.5), height: 3 * (ws.height * 0.5 + 10)), scale: 2) { r in
            Theme.paper.setFill(); r.fill()
            for (i, lv) in levels.enumerated() {
                var m = one; m.level = lv; m.tick = i
                let cx = CGFloat(i % 4) * ws.width * 0.5, cy = r.maxY - CGFloat(i / 4 + 1) * (ws.height * 0.5 + 10)
                let ctx = NSGraphicsContext.current!.cgContext
                ctx.saveGState(); ctx.translateBy(x: cx, y: cy); ctx.scaleBy(x: 0.5, y: 0.5)
                PillDrawing.draw(m, in: CGRect(origin: .zero, size: ws))
                ctx.restoreGState()
            }
        }
        try? strip?.write(to: out.appendingPathComponent("00-listening-animation-12f.png"))
        // menu bar icon (template): drawn black on a light bar and white on a dark bar, as macOS does
        let icon = SpriteRenderer.shared.templateIcon(pointSize: 17)
        let mb = png(size: CGSize(width: 220, height: 56), scale: 3) { r in
            for (i, dark) in [false, true].enumerated() {
                let bar = CGRect(x: 0, y: CGFloat(i) * 28, width: r.width, height: 28)
                (dark ? NSColor(hex: 0x2A2A2C) : NSColor(hex: 0xECECEC)).setFill(); bar.fill()
                let tinted = NSImage(size: icon.size, flipped: false) { rr in
                    icon.draw(in: rr)
                    (dark ? NSColor.white : NSColor.black).set()
                    rr.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(in: CGRect(x: 150, y: bar.minY + 5.5, width: icon.size.width, height: 17))
                NSAttributedString(string: dark ? "dark bar" : "light bar", attributes: [.font: Theme.inter(11), .foregroundColor: dark ? NSColor.white : NSColor.black]).draw(at: CGPoint(x: 10, y: bar.minY + 7))
            }
        }
        try? mb?.write(to: out.appendingPathComponent("00-menubar-icon.png"))
        print("rendered \(shots.count * 2) state PNGs + sheets into \(out.path)")
        return 0
    }

    /// Hornero --icon <dir.iconset>: the app icon, the bird on a paper tile.
    static func icon(_ args: [String]) -> Int32 {
        guard let dir = arg("--icon", args) else { return 2 }
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let sizes: [(String, CGFloat)] = [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                                          ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)]
        for (name, s) in sizes {
            let data = png(size: CGSize(width: s, height: s), scale: 1) { r in
                let tile = r.insetBy(dx: s * 0.09, dy: s * 0.09)
                let p = NSBezierPath(roundedRect: tile, xRadius: s * 0.2, yRadius: s * 0.2)
                Theme.paper.setFill(); p.fill()
                Theme.hairline.setStroke(); p.lineWidth = max(1, s / 256); p.stroke()
                let ctx = NSGraphicsContext.current!.cgContext
                ctx.interpolationQuality = .none
                if let img = SpriteRenderer.shared.image(.listening, 0) {
                    let w = tile.width * 0.92, h = w * CGFloat(SpriteSheet.height) / CGFloat(SpriteSheet.width)
                    ctx.draw(img, in: CGRect(x: tile.midX - w / 2 - tile.width * 0.04, y: tile.minY + tile.height * 0.12, width: w, height: h))
                }
            }
            try? data?.write(to: out.appendingPathComponent("icon_\(name).png"))
        }
        return 0
    }
}

// MARK: bench (name checker)

extension TestModes {
    /// Hornero --bench <list.tsv> --out <result.json> [--vocab <file>] [--wait 0.7]
    /// Each line of the list: id <tab> audio file <tab> en|es. For every file, Whisper alone, then
    /// Whisper with the name checker started at the same moment, as the app does at key release.
    /// Writes texts and timings to the JSON file; prints only counts and timings.
    @MainActor
    static func bench(_ args: [String]) async -> Int32 {
        guard let list = arg("--bench", args), let outPath = arg("--out", args) else { print("usage: Hornero --bench list.tsv --out out.json"); return 2 }
        let vocab = arg("--vocab", args).map { Vocabulary.load(from: URL(fileURLWithPath: $0)) } ?? Vocabulary.parse(DefaultVocabulary.text)
        let wait = Double(arg("--wait", args) ?? "") ?? NameChecker.wait
        let prompt = vocab.hintTerms.isEmpty ? nil : vocab.hintTerms.joined(separator: ", ") + "."
        let words = NameCheck.names(in: vocab, isOrdinary: EverydayWords.isOrdinary)
        print("name words:", words.values.sorted().joined(separator: ", "))
        guard let url = WhisperModel.defaultModelURL(), let model = WhisperModel(path: url.path) else { print("whisper model not found"); return 1 }
        _ = model.queue.sync { model.transcribe(ArraySlice((0..<16000).map { _ in Float.random(in: -0.02...0.02) }), language: "en", prompt: nil, fast: true) }
        let names = NameChecker()
        let t0 = Date()
        names.start()
        while names.state == .loading { try? await Task.sleep(nanoseconds: 50_000_000) }
        print(String(format: "name checker: %@ after %.1f s", "\(names.state)", Date().timeIntervalSince(t0)))
        guard names.state == .ready else { return 1 }

        func whisper(_ x: [Float], _ lang: String, onStart: () -> Void) async -> (String, Double) {
            let s = WhisperSession(model: model, language: lang, prompt: prompt, partials: false)
            s.append(x)
            let start = Date()
            onStart()
            let raw: String = await withCheckedContinuation { c in s.finish { c.resume(returning: (try? $0.get()) ?? "") } }
            return (TextCleanup.process(raw, vocabulary: vocab, options: .init(cleanup: true, language: lang)), Date().timeIntervalSince(start))
        }

        var out: [[String: Any]] = []
        let lines = ((try? String(contentsOfFile: list, encoding: .utf8)) ?? "").split(separator: "\n")
        for line in lines {
            let f = line.split(separator: "\t").map(String.init)
            guard f.count >= 3, let x = try? AudioUtil.load(URL(fileURLWithPath: f[1])) else { continue }
            let lang = f[2]
            let (alone, tAlone) = await whisper(x, lang) {}
            var ticket: Int?
            var sent = Date()
            let (text, tW) = await whisper(x, lang) {
                sent = Date()
                ticket = names.request(x, language: lang, context: NameCheck.context(vocab))
            }
            // what the app does: wait at most `wait` after Whisper
            var heard: String? = nil
            if let ticket {
                heard = await withCheckedContinuation { c in names.collect(ticket, within: wait) { c.resume(returning: $0) } }
            }
            let tFinal = Date().timeIntervalSince(sent)
            let merged = heard.map { NameCheck.merge(whisper: text, qwen: $0, names: words) } ?? (text: text, swaps: [])
            // for the record only: Qwen's full answer even when it came too late, or the
            // recording is longer than the app sends (then in pieces of up to 100 s)
            var late: String? = nil
            if heard == nil {
                var parts: [String] = [], at = 0
                while at < x.count {
                    let cut = x.count - at <= Int(AudioUtil.rate * 100) ? x.count : AudioUtil.quietestCut(x, from: at + Int(AudioUtil.rate * 60), to: at + Int(AudioUtil.rate * 100))
                    if let id2 = names.request(Array(x[at..<cut]), language: lang, context: NameCheck.context(vocab)),
                       let t = await withCheckedContinuation({ c in names.collect(id2, within: 60) { c.resume(returning: $0) } }) { parts.append(t) }
                    at = cut
                }
                late = parts.joined(separator: " ")
            }
            let lateMerge = late.map { NameCheck.merge(whisper: text, qwen: $0, names: words) }
            out.append(["id": f[0], "alone": alone, "t_alone": tAlone, "whisper": text, "t_whisper": tW, "t_final": tFinal,
                        "qwen": heard ?? NSNull(), "qwen_late": late ?? NSNull(), "final": merged.text, "final_late": lateMerge?.text ?? NSNull(), "sent": ticket != nil,
                        "swaps": merged.swaps.map { ["heard": $0.heard, "name": $0.name] },
                        "late_swaps": (lateMerge?.swaps ?? []).map { ["heard": $0.heard, "name": $0.name] }])
            print(String(format: "%@ %.2f s audio: alone %.3f, with checker %.3f (whisper %.3f) %@ swaps %d", f[0], Double(x.count) / AudioUtil.rate, tAlone, tFinal, tW, heard == nil ? "NO ANSWER" : "", merged.swaps.count))
        }
        names.stop()
        let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted])
        try? d?.write(to: URL(fileURLWithPath: outPath))
        return 0
    }
}

// MARK: everyday words

extension TestModes {
    /// Hornero --everyday <file>: writes the everyday-word list (Resources/everyday-words.txt): every
    /// lowercase word that is a single token in Whisper's vocabulary, so common in the text Whisper
    /// learned from. Used to keep ordinary words ("pets", "school") from becoming name swaps.
    static func everyday(_ args: [String]) -> Int32 {
        guard let out = arg("--everyday", args), let url = WhisperModel.defaultModelURL(), let m = WhisperModel(path: url.path) else { return 2 }
        var words = Set<String>()
        for id in 0..<whisper_n_vocab(m.ctx) {
            guard let c = whisper_token_to_str(m.ctx, id) else { continue }
            let t = String(cString: c)
            guard t.hasPrefix(" ") else { continue }
            let w = String(t.dropFirst())
            guard w.count >= 2, w == w.lowercased(), w.allSatisfy({ $0.isLetter }) else { continue }
            words.insert(w)
        }
        let text = "# Lowercase words that are one token in Whisper's vocabulary (made by Hornero --everyday).\n" + words.sorted().joined(separator: "\n") + "\n"
        try? text.write(toFile: out, atomically: true, encoding: .utf8)
        print("\(words.count) words")
        return 0
    }
}

import SwiftUI

extension TestModes {
    /// Hornero --render-windows <dir>: the Settings and Fix a Word windows as PNG (nothing is saved or changed).
    @MainActor
    static func renderWindows(_ args: [String]) -> Int32 {
        guard let dir = arg("--render-windows", args) else { return 2 }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let status = AppStatus()
        status.names = NameChecker().statusText
        status.login = LoginItem.note
        func settings(_ k: DictationKey, _ g: HandsFreeGesture) -> AnyView {
            var shown = HorneroSettings()
            shown.key = k
            shown.handsFree = g
            return AnyView(SettingsView(prefs: SettingsModel(preview: shown), status: status))
        }
        let views: [(String, AnyView)] = [
            ("settings-middle-one-press", settings(.middleMouse, .singlePress)),
            ("settings-left-control-double-tap", settings(.leftControl, .doubleTap)),
            ("fix-a-word", AnyView(FixWordView(last: "Okay, let's meet at the bakery on Thursday at ten."))),
        ]
        for (name, v) in views {
            let h = NSHostingView(rootView: v)
            h.frame = CGRect(origin: .zero, size: h.fittingSize)
            h.layoutSubtreeIfNeeded()
            guard let rep = h.bitmapImageRepForCachingDisplay(in: h.bounds) else { continue }
            h.cacheDisplay(in: h.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/\(name).png"))
        }
        return 0
    }
}
