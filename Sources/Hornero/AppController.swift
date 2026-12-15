import AppKit
import AVFoundation
import HorneroCore

/// The menu-bar app: key -> microphone -> live text in the pill -> final text at the cursor.
@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    let prefs = SettingsModel()
    var settings: HorneroSettings { prefs.value }
    private var vocab = Vocabulary()
    private var vocabDate: Date?
    private lazy var history = HistoryStore(url: AppPaths.history)

    private var statusItem: NSStatusItem!
    private lazy var hotkey = HotkeyMonitor(key: settings.key)
    private lazy var trigger = TriggerLogic(gesture: settings.handsFree)
    private let audio = AudioCapture()
    private let pill = PillController()
    private var model: WhisperModel?
    private var modelLoading = false

    private var session: DictationSession?
    private var pending: [Float] = []          // audio that arrived before the model was ready
    private var pendingWanted = false
    private var model_ = PillModel()
    private var lastPartial = ""
    private var startedAt = Date()
    private var recording = false
    private var heard = false        // sound has started to arrive from the microphone
    private static let longest: TimeInterval = 30 * 60      // hands-free left on by mistake: write it up and stop
    private var dictationID = 0      // bumps on every start and cancel; late callbacks check it
    private var processing = false
    private var showPillWork: DispatchWorkItem?
    private var animTimer: Timer?
    private var axPoll: Timer?
    private var lastText: String?
    private var windows = WindowsController()
    let names = NameChecker()
    let status = AppStatus()
    private var nameWords: [String: String] = [:]   // the word list's names, for the name checker
    private var busyPressAt: Date?                  // a middle click that came while Hornero was writing
    private var pendingClick: DispatchWorkItem?     // a quick middle click waiting to be handed back

    // MARK: launch

    func applicationDidFinishLaunching(_ note: Notification) {
        AppPaths.seedVocabularyIfNeeded()
        reloadVocabularyIfChanged()
        buildStatusItem()
        prefs.onChange = { [weak self] old, new in self?.settingsChanged(old, new) }
        loadModel()
        names.onState = { [weak self] in self?.refreshStatus() }
        refreshStatus()
        if settings.nameCheck {
            // a moment after Whisper, so the two don't load at once
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, self.settings.nameCheck else { return }
                self.names.start()
            }
        }
        wireHotkey()
        // A click or scroll while a Control key is held (or any key with "one press starts") is a shortcut
        // such as Ctrl+click or Ctrl+scroll, not dictation: cancel quietly. Only watched, never changed.
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .magnify]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.settings.key.isMouse, self.trigger.mode == .holding,
                      self.settings.key.isControl || self.settings.handsFree == .singlePress else { return }
                self.otherKey()
            }
        }
        if !AXIsProcessTrusted() || AudioCapture.authorization() != .authorized {
            windows.showOnboarding(controller: self)
        }
        startHotkeyWhenTrusted()
        audio.prepare(deviceUID: settings.microphoneUID)
        NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasConnectedNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; self.audio.prepare(deviceUID: self.settings.microphoneUID) }
        }
        // the microphone unplugged in the middle of a dictation: write what was said so far instead of listening to nothing
        NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main) { [weak self] n in
            let uid = (n.object as? AVCaptureDevice)?.uniqueID ?? ""
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.audio.disconnected(uid), self.recording { self.finish() } else { self.audio.prepare(deviceUID: self.settings.microphoneUID) }
            }
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        names.stop()
    }

    func refreshStatus() {
        status.names = settings.nameCheck ? names.statusText : "Off. Hornero uses Whisper alone."
        status.login = LoginItem.note
        status.loginOn = LoginItem.isOn
    }

    private func loadModel() {
        guard settings.engine == .whisper, model == nil, !modelLoading else { return }
        guard let url = WhisperModel.defaultModelURL() else { return }
        modelLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let m = WhisperModel(path: url.path)
            // warm the GPU kernels once so the first dictation is as quick as the rest
            if let m { _ = m.queue.sync { m.transcribe(ArraySlice((0..<16000).map { _ in Float.random(in: -0.02...0.02) }), language: "en", prompt: nil, fast: true) } }
            DispatchQueue.main.async {
                self.model = m
                self.modelLoading = false
                if self.pendingWanted, self.session == nil, self.recording || self.processing { self.attachSessionIfReady() }
            }
        }
    }

    private func wireHotkey() {
        hotkey.isActive = { [weak self] in
            MainActor.assumeIsolated { (self?.recording ?? false) || (self?.processing ?? false) }
        }
        hotkey.onDown = { [weak self] in MainActor.assumeIsolated { self?.keyDown() } }
        hotkey.onUp = { [weak self] in MainActor.assumeIsolated { self?.keyUp() } }
        hotkey.onOtherKey = { [weak self] in MainActor.assumeIsolated { self?.otherKey() } }
        hotkey.onTyped = { Inserter.keyTyped() }
        hotkey.onEscape = { [weak self] in MainActor.assumeIsolated { self?.cancel(quiet: false) } }
        hotkey.onSpace = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.recording, self.trigger.space() == .lock else { return false }
                self.model_.locked = true
                self.showPillNow()
                return true
            }
        }
        pill.view.onCancel = { [weak self] in self?.cancel(quiet: false) }
        pill.view.onFinish = { [weak self] in self?.finish() }
    }

    func startHotkeyWhenTrusted() {
        if AXIsProcessTrusted() {
            _ = hotkey.start()
            axPoll?.invalidate(); axPoll = nil
            updateMenu()
            return
        }
        axPoll?.invalidate()
        axPoll = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, AXIsProcessTrusted() else { return }
                _ = self.hotkey.start()
                self.axPoll?.invalidate(); self.axPoll = nil
                self.updateMenu()
                self.windows.refreshOnboarding()
            }
        }
    }

    private func settingsChanged(_ old: HorneroSettings, _ new: HorneroSettings) {
        audio.prepare(deviceUID: new.microphoneUID)
        if old.key != new.key { hotkey.key = new.key; updateMenu() }
        if old.handsFree != new.handsFree { trigger.gesture = new.handsFree; updateMenu() }
        if new.engine == .whisper { loadModel() }
        if old.nameCheck != new.nameCheck { if new.nameCheck { names.start() } else { names.stop() } }
        refreshStatus()
        if !new.history { /* keep what is there; the History window has Clear */ }
    }

    private func reloadVocabularyIfChanged() {
        let attrs = try? FileManager.default.attributesOfItem(atPath: AppPaths.vocabulary.path)
        let d = attrs?[.modificationDate] as? Date
        if d != vocabDate {
            vocabDate = d
            vocab = Vocabulary.load(from: AppPaths.vocabulary)
            nameWords = NameCheck.names(in: vocab, isOrdinary: EverydayWords.isOrdinary)
        }
    }

    // MARK: key events

    private func keyDown() {
        if settings.key.isMouse {
            pendingClick?.cancel(); pendingClick = nil     // a second click: hands-free, not two clicks
            if processing { busyPressAt = Date(); return }
        }
        guard !processing else { return }
        let a = trigger.down(at: ProcessInfo.processInfo.systemUptime)
        if a == .startRecording { begin() }
    }

    private func keyUp() {
        if settings.key.isMouse, let t = busyPressAt {
            busyPressAt = nil
            if Date().timeIntervalSince(t) < TriggerLogic.tapMax,
               ClickPassThrough.onRelease(.none, gesture: settings.handsFree, wasBusy: true) == .replayNow {
                HotkeyMonitor.replayMiddleClick()
            }
            return
        }
        let wasShort = recording && Date().timeIntervalSince(startedAt) < 0.3     // finish() drops these
        let a = trigger.up(at: ProcessInfo.processInfo.systemUptime)
        if settings.key.isMouse { passOnClick(a == .finish && wasShort ? .cancelQuiet : a) }
        switch a {
        case .finish: finish()
        case .cancelQuiet: cancel(quiet: true)
        case .lock:
            model_.locked = true
            showPillNow()
        default: break
        }
    }

    /// Hands a quick middle click back to the app under the pointer.
    private func passOnClick(_ a: TriggerLogic.Action) {
        switch ClickPassThrough.onRelease(a, gesture: settings.handsFree, wasBusy: false) {
        case .keep: break
        case .replayNow: HotkeyMonitor.replayMiddleClick()
        case .replayAfter(let wait):
            let w = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pendingClick = nil
                    HotkeyMonitor.replayMiddleClick()
                }
            }
            pendingClick = w
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
        }
    }

    private func otherKey() {
        if trigger.otherKey() == .cancelQuiet { cancel(quiet: true) }
    }

    // MARK: dictation

    private func begin() {
        if Inserter.secureInputOn {
            trigger.reset()
            showMessage(.error, "A password field or secure typing is on. Hornero doesn't listen there.")
            return
        }
        switch AudioCapture.authorization() {
        case .notDetermined:
            trigger.reset()
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async {
                    self.showMessage(ok ? .notice : .error, ok ? "Microphone allowed. Hold \(self.settings.key.short) again to talk."
                                                            : "Microphone is off for Hornero. Allow it in System Settings › Privacy › Microphone.")
                }
            }
            return
        case .denied, .restricted:
            trigger.reset()
            showMessage(.error, "Microphone is off for Hornero. Allow it in System Settings › Privacy › Microphone.")
            return
        default: break
        }
        reloadVocabularyIfChanged()
        dictationID += 1
        recording = true
        startedAt = Date()
        pending = []
        lastPartial = ""
        heard = false
        model_ = PillModel(phase: .appear, keyName: settings.key.short)
        attachSessionIfReady()
        audio.onSamples = { [weak self] s in
            DispatchQueue.main.async { self?.feed(s) }
        }
        audio.onLevel = { [weak self] lv in
            MainActor.assumeIsolated {
                guard let self, self.recording else { return }
                self.model_.level = lv
            }
        }
        do {
            try audio.start(deviceUID: settings.microphoneUID)
        } catch {
            recording = false
            trigger.reset()
            showMessage(.error, "Couldn't open the microphone. \(error.localizedDescription)")
            return
        }
        // short taps (and ⌥-shortcuts) never flash the pill
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.recording else { return }
                self.showPillNow()
            }
        }
        showPillWork = w
        // Control is in shortcuts all day: wait longer before showing anything, so Ctrl+C stays silent
        DispatchQueue.main.asyncAfter(deadline: .now() + (settings.key.isControl ? 0.4 : 0.15), execute: w)
    }

    private func attachSessionIfReady() {
        guard session == nil else { return }
        let lang = settings.language.rawValue
        let hints = vocab.hintTerms
        if settings.engine == .apple {
            pendingWanted = true
            Task { @MainActor in
                do {
                    let s = try await AppleSession.make(language: lang == "auto" ? "en" : lang, hints: hints)
                    guard self.recording || self.processing else { s.cancel(); return }
                    self.install(s)
                } catch {
                    self.cancel(quiet: true)
                    self.showMessage(.error, error.localizedDescription)
                }
            }
            return
        }
        guard let m = model else {
            pendingWanted = true
            loadModel()
            return
        }
        let prompt = hints.isEmpty ? nil : hints.joined(separator: ", ") + "."
        install(WhisperSession(model: m, language: lang, prompt: prompt))
    }

    private func install(_ s: DictationSession) {
        pendingWanted = false
        s.onPartial = { [weak self] text in
            MainActor.assumeIsolated { self?.partial(text) }
        }
        if !pending.isEmpty { s.append(pending); pending = [] }
        session = s
        if processing { completeFinish() }
    }

    private func feed(_ s: [Float]) {
        guard recording || processing else { return }
        if !heard {                                  // the microphone is live from this moment: now show it and sound it
            heard = true
            if pill.isVisible, settings.sound { NSSound(named: "Tink")?.playQuietly(0.18) }
        }
        if recording, Date().timeIntervalSince(startedAt) > Self.longest { finish(); return }
        if let session { session.append(s) } else { pending.append(contentsOf: s) }
    }

    private func partial(_ text: String) {
        guard recording else { return }
        let t = text.trimmingCharacters(in: .whitespaces)
        let (settled, fresh) = LiveText.split(previous: lastPartial, current: t)
        lastPartial = t
        model_.settled = settled
        model_.fresh = fresh
        if pill.isVisible { pill.update(model_) }
    }

    private func showPillNow() {
        if !pill.isVisible {
            model_.tick = 0
            model_.phase = .appear
            pill.show(model_)
            if settings.sound, heard { NSSound(named: "Tink")?.playQuietly(0.18) }
        } else {
            pill.update(model_)
        }
        startAnimating()
    }

    private func startAnimating() {
        guard animTimer == nil else { return }
        animTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.model_.tick += 1
                if self.model_.phase == .appear, self.model_.tick >= 3, self.heard { self.model_.phase = .listening }
                if !self.recording, !self.processing { self.model_.level = 0 }
                self.pill.update(self.model_)
            }
        }
    }

    private func stopAnimating() {
        animTimer?.invalidate(); animTimer = nil
    }

    func finish() {
        guard recording else { return }
        showPillWork?.cancel()
        trigger.reset()
        let held = Date().timeIntervalSince(startedAt)
        if held < 0.3 { cancel(quiet: true); return }
        recording = false
        processing = true
        model_.phase = .thinking
        model_.level = 0
        model_.settled = [model_.settled, model_.fresh].filter { !$0.isEmpty }.joined(separator: " ")
        model_.fresh = ""
        if !pill.isVisible { showPillNow() } else { pill.update(model_) }
        // keep the microphone 150 ms longer so the last syllable is not cut
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.audio.stop()
                if self.session != nil { self.completeFinish() }
                // otherwise completeFinish runs from install() once the model is ready
            }
        }
    }

    private func completeFinish() {
        guard processing, let s = session, !audio.running else { return }
        let lang = settings.language.rawValue
        let id = dictationID
        // the name checker hears the same audio while Whisper writes it up
        var ticket: Int? = nil
        if settings.nameCheck, !nameWords.isEmpty, let ws = s as? WhisperSession {
            ticket = names.request(ws.audioSoFar(), language: lang, context: NameCheck.context(vocab))
        }
        s.finish { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, self.processing, id == self.dictationID else { // cancelled meanwhile
                    if let ticket { self?.names.drop(ticket) }
                    return
                }
                self.session = nil
                let raw: String
                switch result {
                case .success(let t): raw = t
                case .failure(let e):
                    self.processing = false
                    self.showMessage(.error, "Couldn't turn that into text. \(e.localizedDescription)")
                    return
                }
                let detected = (s as? WhisperSession)?.detectedLanguage ?? lang
                let text = TextCleanup.process(raw, vocabulary: self.vocab, options: .init(cleanup: self.settings.cleanup, language: detected))
                guard let ticket, !text.isEmpty else { self.deliver(text, language: detected); return }
                // waits at most 0.7 s more; without an answer by then, Whisper's text goes in as it is
                let words = self.nameWords
                self.names.collect(ticket, within: NameChecker.wait) { [weak self] heard in
                    guard let self, self.processing, id == self.dictationID else { return }
                    let merged = heard.map { NameCheck.merge(whisper: text, qwen: $0, names: words).text } ?? text
                    self.deliver(merged, language: detected)
                }
            }
        }
    }

    private func deliver(_ text: String, language: String) {
        guard !text.isEmpty else {
            processing = false
            let quiet = audio.received == 0 || audio.peak < 0.0008        // about -62 dB: the microphone sent silence
            showMessage(.error, quiet ? "No sound came from \(audio.deviceName). Pick another microphone in Settings."
                                      : "Didn't catch any words. Try again a little closer to the mic.")
            return
        }
        let words = TextCleanup.wordCount(text)
        let seconds = Date().timeIntervalSince(startedAt)
        Inserter.insert(text) { [weak self] outcome in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.processing = false
                var app: String? = nil
                switch outcome {
                case .pasted(let a), .typed(let a):
                    app = a
                    self.model_ = PillModel(phase: .done, message: a.map { "Typed into \($0)" } ?? "Typed it in", words: words, keyName: self.settings.key.short)
                    self.showCompact(hideAfter: 1.4)
                    if self.settings.sound { NSSound(named: "Pop")?.playQuietly(0.18) }
                case .clipboard:
                    self.model_ = PillModel(phase: .notice, message: "No text box in front, so it's on your clipboard. Press ⌘V to paste.", words: words, keyName: self.settings.key.short)
                    self.showCompact(hideAfter: 3.5)
                case .refusedSecure:
                    self.showMessage(.error, "That's a password field. Hornero doesn't type there.")
                    return // not saved anywhere
                }
                self.lastText = text
                if self.settings.history {
                    self.history.add(HistoryEntry(text: text, words: words, app: app, seconds: seconds, language: language))
                    self.windows.refreshHistory()
                }
                self.updateMenu()
            }
        }
    }

    func cancel(quiet: Bool) {
        dictationID += 1
        showPillWork?.cancel()
        trigger.reset()
        recording = false
        processing = false
        audio.stop()
        session?.cancel()
        session = nil
        pending = []
        pendingWanted = false
        stopAnimating()
        pill.hide(after: 0, fade: quiet ? 0.08 : 0.2)
    }

    private func showMessage(_ phase: PillPhase, _ msg: String) {
        model_ = PillModel(phase: phase, message: msg, keyName: settings.key.short)
        showCompact(hideAfter: phase == .error ? 4 : 3)
    }

    private func showCompact(hideAfter: TimeInterval) {
        model_.tick = 0
        pill.show(model_)
        startAnimating()
        let g = model_
        DispatchQueue.main.asyncAfter(deadline: .now() + hideAfter) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.recording, !self.processing, self.model_.phase == g.phase else { return }
                self.stopAnimating()
                self.pill.hide()
            }
        }
    }

    // MARK: menu bar

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = SpriteRenderer.shared.templateIcon(pointSize: 17)
        statusItem.button?.toolTip = "Hornero dictation"
        updateMenu()
    }

    func updateMenu() {
        let m = NSMenu()
        let k = settings.key.short
        let head = NSMenuItem(title: "Hold \(k) to talk, let go to type", action: nil, keyEquivalent: "")
        head.isEnabled = false
        m.addItem(head)
        let hf: String
        switch settings.handsFree {
        case .doubleTap: hf = "Double-tap \(k)"
        case .keyPlusSpace: hf = "Hold \(k) + tap Space"
        case .singlePress: hf = "Press \(k) once"
        }
        let sub = NSMenuItem(title: "\(hf) for hands-free · Esc cancels", action: nil, keyEquivalent: "")
        sub.isEnabled = false
        m.addItem(sub)
        if !AXIsProcessTrusted() {
            let warn = NSMenuItem(title: "Needs Accessibility to hear the key…", action: #selector(openOnboarding), keyEquivalent: "")
            warn.target = self
            m.addItem(warn)
        }
        m.addItem(.separator())
        let copy = NSMenuItem(title: "Copy Last Dictation", action: #selector(copyLast), keyEquivalent: "")
        copy.target = self
        copy.isEnabled = lastText != nil || !(history.entries.isEmpty)
        m.addItem(copy)
        for (t, s) in [("History…", #selector(openHistory)), ("Fix a Word…", #selector(openFixWord)), ("Edit Word List…", #selector(editWords)),
                       ("Settings…", #selector(openSettings)), ("Permissions…", #selector(openOnboarding))] {
            let i = NSMenuItem(title: t, action: s, keyEquivalent: "")
            i.target = self
            m.addItem(i)
        }
        m.addItem(.separator())
        let q = NSMenuItem(title: "Quit Hornero", action: #selector(quit), keyEquivalent: "q")
        q.target = self
        m.addItem(q)
        statusItem?.menu = m
    }

    @objc private func copyLast() {
        guard let t = lastText ?? history.entries.first?.text else { return }
        ClipboardSwap.leave(t, on: .general)
    }

    @objc private func openHistory() { windows.showHistory(store: history) }
    @objc private func openSettings() { refreshStatus(); windows.showSettings(prefs: prefs, status: status) }
    @objc private func openFixWord() { windows.showFixWord(last: lastText ?? history.entries.first?.text) }
    @objc func openOnboarding() { windows.showOnboarding(controller: self) }
    @objc private func editWords() {
        AppPaths.seedVocabularyIfNeeded()
        NSWorkspace.shared.open(AppPaths.vocabulary)
    }
    @objc private func quit() { NSApp.terminate(nil) }
}

extension NSSound {
    func playQuietly(_ volume: Float) {
        self.volume = volume
        play()
    }
}
