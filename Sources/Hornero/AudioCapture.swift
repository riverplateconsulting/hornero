@preconcurrency import AVFoundation
import CoreAudio
import Foundation

/// Microphone capture, only between key down and key up. Converts to 16 kHz mono Float32,
/// hands chunks to the session, and reports a 0...1 level for the bird. Nothing is saved.
final class AudioCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    // AVCaptureSession, not AVAudioEngine (15 Dec 2026): the engine kept the old device's format after the
    // microphone changed, which left AirPods and other Bluetooth microphones silent.
    private var session: AVCaptureSession?
    private let queue = DispatchQueue(label: "hornero.microphone", qos: .userInteractive)
    private let control = DispatchQueue(label: "hornero.microphone.control", qos: .userInteractive)
    var onSamples: (([Float]) -> Void)?
    var onLevel: ((Float) -> Void)?
    private(set) var running = false
    private(set) var deviceName = ""
    private let lock = NSLock()
    private var _received = 0, _peak: Float = 0
    /// samples received and the loudest level so far, for the "no sound" message
    var received: Int { lock.withLock { _received } }
    var peak: Float { lock.withLock { _peak } }

    struct Device: Hashable { var uid: String; var name: String }

    static func authorization() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    private static func isBluetooth(_ d: AVCaptureDevice) -> Bool {
        let t = UInt32(bitPattern: d.transportType)
        return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
    }

    /// The chosen microphone. With no choice made: the system's input, unless that is Bluetooth, because a Bluetooth
    /// microphone needs about a second to wake and would lose the first words. Then a wired or built-in one.
    static func pick(_ uid: String?) -> AVCaptureDevice? {
        if let uid, let d = AVCaptureDevice(uniqueID: uid) { return d }
        let def = AVCaptureDevice.default(for: .audio)
        guard let def, isBluetooth(def) else { return def }
        let all = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
        let usb = all.first { UInt32(bitPattern: $0.transportType) == kAudioDeviceTransportTypeUSB }
        let builtIn = all.first { UInt32(bitPattern: $0.transportType) == kAudioDeviceTransportTypeBuiltIn }
        return usb ?? builtIn ?? def
    }

    /// Lists input devices (CoreAudio). Read-only.
    static func inputDevices() -> [Device] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        var out: [Device] = []
        for id in ids {
            var sAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var bsize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &sAddr, 0, nil, &bsize) == noErr, bsize > 0 else { continue }
            let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(bsize), alignment: 16)
            defer { raw.deallocate() }
            guard AudioObjectGetPropertyData(id, &sAddr, 0, nil, &bsize, raw) == noErr else { continue }
            let abl = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
            let channels = abl.reduce(0) { $0 + Int($1.mNumberChannels) }
            guard channels > 0 else { continue }
            out.append(Device(uid: string(id, kAudioDevicePropertyDeviceUID) ?? "", name: string(id, kAudioObjectPropertyName) ?? "Microphone"))
        }
        return out.filter { !$0.uid.isEmpty }
    }

    private static func string(_ id: AudioDeviceID, _ sel: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var cf: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &cf) == noErr, let s = cf?.takeRetainedValue() else { return nil }
        return s as String
    }

    private var ready: (uid: String, session: AVCaptureSession)?
    private(set) var deviceUID = ""

    /// A microphone was unplugged: forget its prepared session. True if it is the one recording now.
    func disconnected(_ uid: String) -> Bool {
        if ready?.uid == uid { ready = nil }
        return running && deviceUID == uid
    }

    /// Builds the session ahead of time (it is not running, so the microphone stays off): starting is then much quicker.
    func prepare(deviceUID: String?) {
        guard !running, Self.authorization() == .authorized, let dev = Self.pick(deviceUID), ready?.uid != dev.uniqueID else { return }
        ready = try? (dev.uniqueID, build(dev))
    }

    private func build(_ dev: AVCaptureDevice) throws -> AVCaptureSession {
        let input = try AVCaptureDeviceInput(device: dev)
        let out = AVCaptureAudioDataOutput()
        out.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: AudioUtil.rate, AVNumberOfChannelsKey: 1,
                             AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
                             AVLinearPCMIsNonInterleaved: false]
        out.setSampleBufferDelegate(self, queue: queue)
        let s = AVCaptureSession()
        guard s.canAddInput(input), s.canAddOutput(out) else { throw EngineError(message: "\(dev.localizedName) can't be used.") }
        s.beginConfiguration(); s.addInput(input); s.addOutput(out); s.commitConfiguration()
        return s
    }

    func start(deviceUID: String?) throws {
        guard !running else { return }
        guard let dev = Self.pick(deviceUID) else { throw EngineError(message: "No microphone found.") }
        let s = ready?.uid == dev.uniqueID ? ready!.session : try build(dev)
        ready = (dev.uniqueID, s)
        lock.withLock { _received = 0; _peak = 0 }
        session = s; running = true; deviceName = dev.localizedName; self.deviceUID = dev.uniqueID
        control.async { s.startRunning() }        // can take a moment: never on the main thread
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let bytes = CMBlockBufferGetDataLength(block), n = bytes / MemoryLayout<Float>.size
        guard n > 0 else { return }
        var s = [Float](repeating: 0, count: n)
        let st = s.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n * MemoryLayout<Float>.size, destination: $0.baseAddress!) }
        guard st == kCMBlockBufferNoErr else { return }
        var acc: Float = 0
        for v in s { acc += v * v }
        let rms = (acc / Float(n)).squareRoot()
        lock.withLock { _received += n; _peak = max(_peak, rms) }
        // map roughly -55 dB...-15 dB to 0...1
        let level = max(0, min(1, (20 * log10(max(rms, 1e-6)) + 55) / 40))
        onSamples?(s)
        DispatchQueue.main.async { self.onLevel?(level) }
    }

    func stop() {
        guard running, let s = session else { return }
        running = false; session = nil
        control.async { s.stopRunning() }
    }
}
