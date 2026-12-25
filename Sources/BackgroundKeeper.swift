import AVFoundation

/// Keeps the process alive while an agent task is running and the app is in the
/// background. A zero-volume looping PCM stream is intentional: the audio session is
/// what tells iOS the app is still doing user-visible background work.
///
/// Driven by `NativeChatStore`: `start()` when a session becomes busy or a prompt is
/// sent, `stop()` when every session is idle again. An interruption (a call, Siri)
/// is followed by a restart while a task is still running.
final class BackgroundKeeper {
    static let shared = BackgroundKeeper()

    private let lock = NSLock()
    private var wanted = false
    private var activated = false
    private var player: AVAudioPlayer?
    private var observer: NSObjectProtocol?

    private init() {}

    /// A session is busy: keep running in the background.
    func start() {
        lock.lock()
        wanted = true
        lock.unlock()
        installObserver()
        activate()
    }

    /// No session is busy: release the audio session.
    func stop() {
        lock.lock()
        wanted = false
        lock.unlock()
        deactivate()
    }

    private func isWanted() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return wanted
    }

    private func installObserver() {
        lock.lock()
        defer { lock.unlock() }
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue ?? 0
            if type == AVAudioSession.InterruptionType.ended.rawValue {
                // Resumes only while a session is still busy.
                self?.activate()
            }
        }
    }

    private func activate() {
        guard isWanted() else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            NSLog("BackgroundKeeper: audio session activation failed: \(error)")
            return
        }
        lock.lock()
        activated = true
        if player == nil, let data = Self.silentWave() {
            do {
                let prepared = try AVAudioPlayer(data: data)
                prepared.numberOfLoops = -1
                prepared.volume = 0
                prepared.prepareToPlay()
                player = prepared
            } catch {
                NSLog("BackgroundKeeper: silent player failed: \(error)")
            }
        }
        let current = player
        lock.unlock()
        current?.play()
    }

    private func deactivate() {
        guard !isWanted() else { return }
        lock.lock()
        let wasActivated = activated
        activated = false
        player?.stop()
        player = nil
        lock.unlock()
        guard wasActivated else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            NSLog("BackgroundKeeper: audio session deactivation failed: \(error)")
        }
    }

    private static func silentWave() -> Data? {
        let sampleRate: UInt32 = 8_000
        let channels: UInt16 = 1
        let bits: UInt16 = 16
        let samples = Int(sampleRate)
        let byteRate = sampleRate * UInt32(channels) * UInt32(bits / 8)
        let blockAlign = channels * (bits / 8)
        let dataSize = UInt32(samples) * UInt32(blockAlign)
        var data = Data()
        func appendASCII(_ value: String) { data.append(value.data(using: .ascii)!) }
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        appendASCII("RIFF")
        appendLE(UInt32(36) + dataSize)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(channels)
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bits)
        appendASCII("data")
        appendLE(dataSize)
        data.append(Data(repeating: 0, count: Int(dataSize)))
        return data
    }
}
