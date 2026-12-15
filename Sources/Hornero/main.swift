import AppKit
import AVFoundation
import Foundation

// Hornero: hold a key, speak, and the text lands at the cursor. Runs entirely on this Mac.
//
// Test modes (no microphone, no clipboard, no keyboard, no permission prompts):
//   Hornero --transcribe <audio> [--lang en|es|auto] [--engine whisper|apple] [--no-cleanup] [--live]
//   Hornero --render <dir>          every pill state over light and dark, as PNG
//   Hornero --icon <dir.iconset>    the app icon images (used by build.sh)
//   Hornero --version

let args = CommandLine.arguments
// the name checker talks over a pipe; if it dies mid-write, that is an error to handle, not a crash
signal(SIGPIPE, SIG_IGN)

if args.contains("--version") {
    print("Hornero \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")")
    exit(0)
}
if args.contains("--transcribe") {
    let code = await TestModes.transcribe(args)
    exit(code)
}
if args.contains("--bench") {
    let code = await TestModes.bench(args)
    exit(code)
}
if args.contains("--render-windows") {
    exit(TestModes.renderWindows(args))
}
if args.contains("--everyday") {
    exit(TestModes.everyday(args))
}
if args.contains("--render") {
    exit(TestModes.render(args))
}
if args.contains("--icon") {
    exit(TestModes.icon(args))
}

if args.contains("--mic-check") {
    // sound levels only, nothing kept: opens the automatic choice and the system default for 2 s each
    var out = ["authorised: \(AudioCapture.authorization() == .authorized)"]
    for (label, uid) in [("automatic", nil), ("system default", AVCaptureDevice.default(for: .audio)?.uniqueID)] as [(String, String?)] {
        let a = AudioCapture()
        let p0 = Date(); a.prepare(deviceUID: uid); let prep = Date().timeIntervalSince(p0)
        try? await Task.sleep(nanoseconds: 500_000_000)
        do {
            try a.start(deviceUID: uid)
            var first: Double? = nil; let t0 = Date()
            while Date().timeIntervalSince(t0) < 2.5 { try? await Task.sleep(nanoseconds: 20_000_000); if first == nil, a.received > 0 { first = Date().timeIntervalSince(t0) } }
            a.stop()
            out.append("\(label): \(a.deviceName) | samples \(a.received) | prepared in \(String(format: "%.2f s", prep)) | first after \(first.map { String(format: "%.2f s", $0) } ?? "never") | loudest \(String(format: "%.1f dB", 20 * log10(max(a.peak, 1e-6))))")
        } catch { out.append("\(label): \(error)") }
    }
    let f = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Hornero/mic-check.txt")
    try? out.joined(separator: "\n").write(to: f, atomically: true, encoding: .utf8)
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
let controller = AppController()
app.delegate = controller
app.run()
