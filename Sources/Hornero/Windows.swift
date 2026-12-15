import AppKit
import AVFoundation
import HorneroCore
import ServiceManagement
import SwiftUI

/// Settings that save as soon as they change.
@MainActor
final class SettingsModel: ObservableObject {
    @Published var value: HorneroSettings {
        didSet {
            guard value != oldValue else { return }
            value.save()
            onChange?(oldValue, value)
        }
    }
    var onChange: ((HorneroSettings, HorneroSettings) -> Void)?

    init() { value = HorneroSettings.load() }
    /// For pictures of the window: shows these settings and never saves.
    init(preview: HorneroSettings) { value = preview }
}

/// What Settings shows about the name checker and open-at-login.
@MainActor
final class AppStatus: ObservableObject {
    @Published var names = ""
    @Published var login = ""
    @Published var loginOn = false
}

struct SettingsView: View {
    @ObservedObject var prefs: SettingsModel
    @ObservedObject var status: AppStatus
    @State private var mics: [AudioCapture.Device] = AudioCapture.inputDevices()

    var body: some View {
        Form {
            Picker("Dictation key", selection: $prefs.value.key) {
                ForEach(DictationKey.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Hands-free", selection: $prefs.value.handsFree) {
                ForEach(HandsFreeGesture.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Text(keyNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("Language", selection: $prefs.value.language) {
                ForEach(LanguageSetting.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Speech model", selection: $prefs.value.engine) {
                ForEach(EngineSetting.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if NameChecker.installed { VStack(alignment: .leading, spacing: 4) {
                Toggle("Name checker (a second model on this Mac listens for the names on your word list)", isOn: $prefs.value.nameCheck)
                Text(status.names).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } }
            Toggle("Clean up (capitals, punctuation, drop um/uh and repeats, “new line”)", isOn: $prefs.value.cleanup)
            Toggle("Keep history (last 200, text only, on this Mac)", isOn: $prefs.value.history)
            Toggle("Sounds", isOn: $prefs.value.sound)
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Open at login", isOn: Binding(get: { status.loginOn }, set: { on in
                    loginError = LoginItem.set(on)
                    status.loginOn = LoginItem.isOn
                    status.login = LoginItem.note
                }))
                HStack(alignment: .firstTextBaseline) {
                    Text(loginError.map { "Couldn't change it: \($0)" } ?? status.login)
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if LoginItem.status == .requiresApproval {
                        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }.controlSize(.small)
                    }
                }
            }
            Picker("Microphone", selection: Binding(get: { prefs.value.microphoneUID ?? "" },
                                                    set: { prefs.value.microphoneUID = $0.isEmpty ? nil : $0 })) {
                Text("Automatic (skips Bluetooth)").tag("")
                ForEach(mics, id: \.uid) { Text($0.name).tag($0.uid) }
            }
            HStack {
                Button("Edit word list…") {
                    AppPaths.seedVocabularyIfNeeded()
                    NSWorkspace.shared.open(AppPaths.vocabulary)
                }
                Spacer()
                Text("Everything runs on this Mac. No audio is saved.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding(.vertical, 8)
    }

    @State private var loginError: String?

    var keyNote: String {
        let v = prefs.value
        if v.key == .middleMouse && v.handsFree == .singlePress {
            return "Click the middle button once to start, and once more to finish. Or hold it while you talk and let go to type. Plain middle clicks belong to Hornero in this mode. A middle click with ⌘, ⌥, ⌃ or ⇧ held goes to the app untouched. To open a link in a new tab, ⌘-click it; to close a tab, press ⌘W."
        }
        if v.handsFree == .singlePress {
            return "Press the key once to start and once more to finish, or hold it while you talk and let go. Pressing another key or clicking while you hold it still counts as a shortcut, not dictation. Esc cancels."
        }
        if v.key.isControl {
            let hf = v.handsFree == .doubleTap ? "Double-tap it for hands-free, tap again to finish." : "For hands-free, hold it and tap Space; tap it again to finish."
            return "Hold to talk, let go to type. \(hf) Control shortcuts still work as usual: another key, a click or a scroll while it's held goes to your app and Hornero stays quiet. Esc cancels."
        }
        if v.key == .middleMouse {
            let hf = v.handsFree == .doubleTap ? "Double-click it for hands-free, click again to finish." : "For hands-free, hold it and tap Space; click again to finish."
            let late = v.handsFree == .doubleTap ? " With double-click hands-free it arrives about half a second late, while Hornero waits to see if a second click follows." : ""
            return "Hold the middle mouse button to talk, let go to type. \(hf) Middle clicks are Hornero's while this is on; a quick click still reaches the app as a normal middle click.\(late) ⌘, ⌥, ⌃ or ⇧ with a middle click is left alone."
        }
        if v.handsFree == .doubleTap && v.key == .rightOption {
            return "Heads-up: some apps use a double-tap of Option for their own shortcut. If one opens when you start talking, change that app's shortcut or use “Hold the key and tap Space”."
        }
        return "Hold to talk, let go to type. For hands-free, switch as above; tap the key again to finish. Esc cancels."
    }
}

/// Fix a Word: what it heard, what it should be. Adds to the end of the word list, nothing else.
struct FixWordView: View {
    let last: String?
    @State private var heard = ""
    @State private var written = ""
    @State private var message = ""
    @State private var ok = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let last, !last.isEmpty {
                Text("Your last dictation").font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    Text(last).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
                .padding(8)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("It heard")
                    TextField("what it wrote", text: $heard).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("It should be")
                    TextField("the right spelling", text: $written).textFieldStyle(.roundedBorder)
                        .onSubmit(add)
                }
            }
            HStack {
                Button("Add to Word List", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(written.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Open Word List") {
                    AppPaths.seedVocabularyIfNeeded()
                    NSWorkspace.shared.open(AppPaths.vocabulary)
                }
                Spacer()
            }
            if !message.isEmpty {
                Label(message, systemImage: ok ? "checkmark.circle.fill" : "info.circle")
                    .foregroundStyle(ok ? Color.primary : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("This only adds lines to the end of your word list. Nothing already in it is changed or moved.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 480)
    }

    func add() {
        guard !written.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        AppPaths.seedVocabularyIfNeeded()
        let existing = (try? String(contentsOf: AppPaths.vocabulary, encoding: .utf8)) ?? ""
        let p = WordFix.plan(heard: heard, written: written, existing: existing, isOrdinary: EverydayWords.isOrdinary)
        do { try WordFix.append(p.lines, to: AppPaths.vocabulary) } catch {
            message = "Couldn't add it to the word list: \(error.localizedDescription)"
            ok = false
            return
        }
        message = p.message
        ok = p.ok
        if p.ok { heard = ""; written = "" }
    }
}

struct HistoryView: View {
    let store: HistoryStore
    @State private var entries: [HistoryEntry] = []
    @State private var query = ""
    @State private var copied: UUID?
    var refresh: Int

    var filtered: [HistoryEntry] {
        query.isEmpty ? entries : entries.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search", text: $query).textFieldStyle(.roundedBorder)
                Button("Clear History…") {
                    let a = NSAlert()
                    a.messageText = "Clear all \(entries.count) dictations?"
                    a.informativeText = "This removes the history file on this Mac."
                    a.addButton(withTitle: "Clear")
                    a.addButton(withTitle: "Cancel")
                    if a.runModal() == .alertFirstButtonReturn { store.clear(); entries = [] }
                }
            }
            .padding(10)
            List(filtered) { e in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(e.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        if let app = e.app { Text("· \(app)").font(.caption).foregroundStyle(.secondary) }
                        Text("· \(e.words) words").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(copied == e.id ? "Copied" : "Copy") {
                            ClipboardSwap.leave(e.text, on: .general)
                            copied = e.id
                        }
                        .controlSize(.small)
                    }
                    Text(e.text).textSelection(.enabled).lineLimit(6)
                }
                .padding(.vertical, 4)
            }
        }
        .frame(minWidth: 560, minHeight: 420)
        .onAppear { store.load(); entries = store.entries }
        .onChange(of: refresh) { store.load(); entries = store.entries }
    }
}

struct OnboardingView: View {
    @State private var mic = AudioCapture.authorization()
    @State private var ax = AXIsProcessTrusted()
    let keyName: String
    let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Hornero needs two permissions").font(.title2).bold()
            Text("Everything stays on this Mac: the speech model runs here and no audio is saved.")
                .foregroundStyle(.secondary)
            row(done: mic == .authorized, title: "1. Microphone",
                detail: "So it can hear you while you hold \(keyName).",
                button: mic == .notDetermined ? "Allow Microphone" : "Open Microphone Settings") {
                if mic == .notDetermined {
                    AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { mic = AudioCapture.authorization() } }
                } else {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                }
            }
            row(done: ax, title: "2. Accessibility",
                detail: "So it can notice \(keyName) and paste the text where your cursor is. Turn Hornero on in the list that opens.",
                button: "Open Accessibility Settings") {
                let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(opts)
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            }
            if mic == .authorized && ax {
                Text("All set. Hold \(keyName), talk, and let go.").bold()
            }
        }
        .padding(22)
        .frame(width: 480)
        .onReceive(timer) { _ in mic = AudioCapture.authorization(); ax = AXIsProcessTrusted() }
    }

    func row(done: Bool, title: String, detail: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle").foregroundStyle(done ? .green : .secondary).font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).bold()
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !done { Button(button, action: action).padding(.top, 2) }
            }
        }
    }
}

@MainActor
final class WindowsController {
    private var settings: NSWindow?
    private var history: NSWindow?
    private var onboarding: NSWindow?
    private var historyTick = 0
    private weak var historyStore: HistoryStore?

    private func window(_ title: String, _ view: some View) -> NSWindow {
        let w = NSWindow(contentViewController: NSHostingController(rootView: view))
        w.title = title
        w.isReleasedWhenClosed = false
        w.center()
        return w
    }

    private func present(_ w: NSWindow) {
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }

    func showSettings(prefs: SettingsModel, status: AppStatus) {
        if settings == nil { settings = window("Hornero Settings", SettingsView(prefs: prefs, status: status)) }
        present(settings!)
    }

    private var fixWord: NSWindow?

    func showFixWord(last: String?) {
        fixWord?.close()
        fixWord = window("Fix a Word", FixWordView(last: last))
        present(fixWord!)
    }

    func showHistory(store: HistoryStore) {
        historyStore = store
        historyTick += 1
        history = window("Hornero History", HistoryView(store: store, refresh: historyTick))
        present(history!)
    }

    func refreshHistory() {
        guard let h = history, h.isVisible, let s = historyStore else { return }
        historyTick += 1
        h.contentViewController = NSHostingController(rootView: HistoryView(store: s, refresh: historyTick))
    }

    func showOnboarding(controller: AppController) {
        if onboarding == nil { onboarding = window("Welcome to Hornero", OnboardingView(keyName: controller.settings.key.short)) }
        present(onboarding!)
    }

    func refreshOnboarding() {}
}
