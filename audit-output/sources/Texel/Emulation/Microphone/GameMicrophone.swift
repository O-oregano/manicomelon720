import AVFoundation
import Observation

/// The microphone for DS and 3DS games that listen (blowing, shouting, talking to a pet).
///
/// The core switches the microphone on through libretro's microphone interface (`TexelMicrophone.c`); only then does
/// Texel record, so iOS asks for permission the first time a game listens, never at launch. Recording stops as soon as
/// the game stops listening or closes. Sound goes from the iPhone's microphone to the core and nowhere else.
///
/// Like Delta's DS core: the input runs through an EQ that lifts low frequencies (a blow is mostly rumble) and cuts the
/// highs, then is converted to the core's rate as mono 16-bit. While recording, the audio session is
/// `.playAndRecord` (see `GameSound`), and output is kept on the speaker or the player's headphones.
@MainActor @Observable
final class GameMicrophone {
    static let shared = GameMicrophone()
    static let enabledKey = "microphoneEnabled"

    /// Whether the player lets the game being played hear the microphone (pause menu › Microphone).
    /// DS: one switch for every game, on by default. iOS asks the first time a game listens, and the DS engine only
    /// listens when the game reads the microphone.
    /// 3DS: a switch per game, off by default. The 3DS engine switches the microphone on whenever a game starts its
    /// microphone service, and many games do that without using it (Super Mario 3D Land, seen on the 18 Pro on
    /// 10 Dec 2026), so asking every time would be wrong. The player turns it on for a game that listens.
    var enabled: Bool {
        get {
            access(keyPath: \.enabled)
            if let gameKey { return UserDefaults.standard.bool(forKey: gameKey) }
            return UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        }
        set {
            withMutation(keyPath: \.enabled) { UserDefaults.standard.set(newValue, forKey: gameKey ?? Self.enabledKey) }
            update()
        }
    }

    /// The 3DS game being played, whose own switch `enabled` reads; nil for the DS's shared switch.
    @ObservationIgnored private var gameKey: String?

    /// Called when a game starts, before its core can ask for the microphone.
    func playing(_ game: Game) {
        withMutation(keyPath: \.enabled) { gameKey = game.system == .n3ds ? Self.gameKey(game.id) : nil }
        update()
    }

    static func gameKey(_ id: UUID) -> String { "microphoneEnabled.\(id.uuidString)" }

    static let blowKeyKey = "microphoneBlowKey"
    /// DS: a Blow key on the touch controls, under SELECT (pause menu › Blow button). Off by default, for players who
    /// can't or won't use the microphone; it sends melonDS's recorded breath (L2).
    var blowKey: Bool {
        get { access(keyPath: \.blowKey); return UserDefaults.standard.bool(forKey: Self.blowKeyKey) }
        set { withMutation(keyPath: \.blowKey) { UserDefaults.standard.set(newValue, forKey: Self.blowKeyKey) } }
    }

    /// The game has the microphone switched on.
    private(set) var gameListening = false
    /// Texel is recording for it right now.
    private(set) var recording = false
    /// The player said no in the iOS prompt (or in Settings).
    var permissionDenied: Bool { access(keyPath: \.permission); return permission == .denied }

    private var permission = AVAudioApplication.shared.recordPermission
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var testFeed: Timer?
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private var routeObserver: NSObjectProtocol?

    private init() {}

    /// Connects the cores' microphone to this recorder. Called once at launch.
    func install() {
        texel_mic_set_state_handler { listening in
            Task { @MainActor in GameMicrophone.shared.gameListening = listening; GameMicrophone.shared.update() }
        }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            MainActor.assumeIsolated {
                // A call takes the microphone; start again when it ends.
                if type == .began { GameMicrophone.shared.stop() } else { GameMicrophone.shared.update() }
            }
        }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard GameMicrophone.shared.recording else { return }
                // Switching between speaker and AirPods changes whether echo cancellation (.videoChat) is used.
                GameSound.apply()
            }
        }
    }

    /// Records exactly while a game listens and the player allows it.
    func update() {
        permission = AVAudioApplication.shared.recordPermission
        let wanted = gameListening && enabled
        #if DEBUG
        NSLog("texel-mic game listening=%d enabled=%d recording=%d rate=%u", gameListening ? 1 : 0, enabled ? 1 : 0,
              recording ? 1 : 0, texel_mic_rate())
        #endif
        guard wanted != recording else { return }
        if !wanted { stop(); return }
        #if DEBUG
        if let file = Self.testFile { startTestFeed(file); return }
        #endif
        switch permission {
        case .granted: start()
        case .denied: break
        default:
            AVAudioApplication.requestRecordPermission { granted in
                Task { @MainActor in
                    let microphone = GameMicrophone.shared
                    microphone.permission = granted ? .granted : .denied
                    if granted { microphone.update() }
                }
            }
        }
    }

    private func start() {
        let is3DS = gameKey != nil
        GameSound.setRecording(true, cancelsEcho: is3DS)
        let session = AVAudioSession.sharedInstance()
        try? session.setPreferredIOBufferDuration(0.010)
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.inputFormat(forBus: 0)
        let rate = Double(texel_mic_rate())
        // A sample rate of 0 means another app holds the microphone.
        guard inputFormat.sampleRate > 0, rate > 0 else {
            GameSound.setRecording(false)
            return
        }
        #if DEBUG
        let inputs = session.currentRoute.inputs.map { "\($0.portType.rawValue)(\($0.portName))" }.joined(separator: ",")
        let outputs = session.currentRoute.outputs.map { "\($0.portType.rawValue)(\($0.portName))" }.joined(separator: ",")
        NSLog("texel-mic start is3DS=%d inRate=%.0f outRate=%.0f ch=%u fmt=%lu mode=%@ ioBuf=%.4f in=[%@] out=[%@]",
              is3DS ? 1 : 0, inputFormat.sampleRate, rate, inputFormat.channelCount,
              inputFormat.commonFormat.rawValue, session.mode.rawValue, session.ioBufferDuration, inputs, outputs)
        #endif
        let resampler = StreamingResampler(inputRate: inputFormat.sampleRate, outputRate: rate, voiceBandFilter: is3DS)
        let sink = AVAudioSinkNode { _, frameCount, audioBufferList -> OSStatus in
            resampler.process(frameCount: Int(frameCount), bufferList: audioBufferList)
            return noErr
        }
        engine.attach(sink)
        if is3DS {
            // 3DS speech games (Nintendogs + Cats) need clean, undistorted voice rather than the DS blow EQ.
            engine.connect(input, to: sink, format: inputFormat)
        } else {
            let eq = AVAudioUnitEQ(numberOfBands: 2)
            eq.bands[0].filterType = .lowShelf
            eq.bands[0].frequency = 100
            eq.bands[0].gain = 20
            eq.bands[0].bypass = false
            eq.bands[1].filterType = .highShelf
            eq.bands[1].frequency = 10_000
            eq.bands[1].gain = -30
            eq.bands[1].bypass = false
            eq.globalGain = 3
            engine.attach(eq)
            engine.connect(input, to: eq, format: inputFormat)
            engine.connect(eq, to: sink, format: inputFormat)
        }
        do {
            try engine.start()
        } catch {
            #if DEBUG
            NSLog("texel-mic engine.start failed: %@", error.localizedDescription)
            #endif
            GameSound.setRecording(false)
            return
        }
        self.engine = engine
        recording = true
    }

    private func stop() {
        testFeed?.invalidate()
        testFeed = nil
        if let engine {
            engine.stop()
            // Let go of the engine so the orange microphone dot goes away.
            self.engine = nil
        }
        texel_mic_clear()
        if recording { GameSound.setRecording(false) }
        recording = false
    }

    /// Real-time-safe Float32 mono-to-Int16 converter, 3DS anti-aliasing voice filter, and streaming linear resampler
    /// for `AVAudioSinkNode`. Delivers low-latency (~10 ms) callbacks directly from CoreAudio instead of 100 ms
    /// `installTap` bursts.
    final class StreamingResampler: @unchecked Sendable {
        private struct Biquad {
            let b0, b1, b2, a1, a2: Double
            var z1 = 0.0, z2 = 0.0

            mutating func process(_ x: Double) -> Double {
                let y = b0 * x + z1
                z1 = b1 * x - a1 * y + z2
                z2 = b2 * x - a2 * y
                return y
            }

            static func highPass(cutoff: Double, sampleRate: Double, q: Double) -> Biquad {
                let w0 = 2 * Double.pi * cutoff / sampleRate
                let alpha = sin(w0) / (2 * q)
                let c = cos(w0)
                let a0 = 1 + alpha
                return Biquad(b0: (1 + c) / (2 * a0), b1: -(1 + c) / a0, b2: (1 + c) / (2 * a0),
                              a1: (-2 * c) / a0, a2: (1 - alpha) / a0)
            }

            static func lowPass(cutoff: Double, sampleRate: Double, q: Double) -> Biquad {
                let w0 = 2 * Double.pi * cutoff / sampleRate
                let alpha = sin(w0) / (2 * q)
                let c = cos(w0)
                let a0 = 1 + alpha
                return Biquad(b0: (1 - c) / (2 * a0), b1: (1 - c) / a0, b2: (1 - c) / (2 * a0),
                              a1: (-2 * c) / a0, a2: (1 - alpha) / a0)
            }
        }

        private let step: Double
        private let filterVoice: Bool
        // 100 Hz high-pass (removes DC/handling rumble) + 4th-order Butterworth 3.6 kHz low-pass (prevents aliasing
        // when the 3DS core decimates 48 kHz down to 8,182 Hz for speech recognition in Nintendogs + Cats).
        private var hp: Biquad
        private var lp1: Biquad
        private var lp2: Biquad
        private var pos: Double = 0
        private var lastSample: Float = 0
        private var scratch: [Float]
        private var out: [Int16]

        init(inputRate: Double, outputRate: Double, voiceBandFilter: Bool = false) {
            self.step = inputRate / outputRate
            self.filterVoice = voiceBandFilter && inputRate > 8_000
            self.hp = Biquad.highPass(cutoff: 100, sampleRate: inputRate, q: 0.70710678)
            self.lp1 = Biquad.lowPass(cutoff: 3_600, sampleRate: inputRate, q: 0.54119610)
            self.lp2 = Biquad.lowPass(cutoff: 3_600, sampleRate: inputRate, q: 1.30656296)
            self.scratch = [Float](repeating: 0, count: 8192)
            self.out = [Int16](repeating: 0, count: 8192)
        }

        func process(frameCount: Int, bufferList: UnsafePointer<AudioBufferList>) {
            guard frameCount > 0 else { return }
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferList))
            guard let mData = buffers[0].mData else { return }
            let src = mData.assumingMemoryBound(to: Float.self)
            let count = convert(src, count: frameCount)
            if count > 0 {
                out.withUnsafeBufferPointer { texel_mic_write($0.baseAddress, count) }
            }
        }

        /// Converts `count` Float32 mono samples into `out`, returning the number of Int16 samples produced.
        func convert(_ src: UnsafePointer<Float>, count frameCount: Int) -> Int {
            guard frameCount > 0 else { return 0 }
            guard filterVoice else { return resample(src, count: frameCount) }
            if scratch.count < frameCount { scratch = [Float](repeating: 0, count: frameCount) }
            for i in 0..<frameCount {
                var v = Double(src[i])
                v = hp.process(v)
                v = lp1.process(v)
                v = lp2.process(v)
                scratch[i] = Float(v)
            }
            // The filtered samples are read inside the buffer's access, never through a pointer kept after it.
            let filtered = scratch
            return filtered.withUnsafeBufferPointer { resample($0.baseAddress!, count: frameCount) }
        }

        /// Linear resampling of `frameCount` samples into `out`, carrying the position and last sample across calls.
        private func resample(_ input: UnsafePointer<Float>, count frameCount: Int) -> Int {
            var written = 0
            if abs(step - 1.0) < 1e-6 {
                if out.count < frameCount { out = [Int16](repeating: 0, count: frameCount) }
                for i in 0..<frameCount {
                    let clamped = max(-1.0, min(1.0, input[i]))
                    out[i] = Int16(clamped * 32767.0)
                }
                written = frameCount
            } else {
                let needed = Int(ceil(Double(frameCount) / step)) + 4
                if out.count < needed { out = [Int16](repeating: 0, count: needed) }
                var p = pos
                while p < Double(frameCount) {
                    let idx = Int(p)
                    let frac = Float(p - Double(idx))
                    let s0 = idx == 0 ? lastSample : input[idx - 1]
                    let s1 = input[idx]
                    let v = max(-1.0, min(1.0, s0 + (s1 - s0) * frac))
                    out[written] = Int16(v * 32767.0)
                    written += 1
                    p += step
                }
                pos = p - Double(frameCount)
                lastSample = input[frameCount - 1]
            }
            return written
        }

        var outputSamples: [Int16] { out }
    }

    #if DEBUG
    /// Test hook: `-micTestFile <path>` plays a sound file into the game instead of the microphone, with no permission
    /// prompt, so automated runs stay repeatable (and muted).
    private static let testFile: URL? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: "-micTestFile"), at + 1 < arguments.count else { return nil }
        return URL(fileURLWithPath: arguments[at + 1])
    }()

    private func startTestFeed(_ url: URL) {
        let rate = Double(texel_mic_rate())
        guard rate > 0, let file = try? AVAudioFile(forReading: url),
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: file.processingFormat, to: format),
              let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: source)) != nil else { NSLog("texel-mic test file unreadable: %@", url.path); return }
        let frames = AVAudioFrameCount(Double(source.frameLength) * rate / file.processingFormat.sampleRate) + 64
        // Convert once, then feed it in real time, looping.
        guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
        texel_mic_clear()
        var supplied = false
        _ = converter.convert(to: converted, error: nil) { _, status in
            if supplied { status.pointee = .endOfStream; return nil }
            supplied = true
            status.pointee = .haveData
            return source
        }
        let total = Int(converted.frameLength)
        guard total > 0, let samples = converted.int16ChannelData?[0] else { return }
        let all = Array(UnsafeBufferPointer(start: samples, count: total))
        var position = 0
        let chunk = Int(rate / 50)
        recording = true
        NSLog("texel-mic test feed: %d samples at %.0f Hz", total, rate)
        testFeed = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
            var piece = [Int16]()
            piece.reserveCapacity(chunk)
            for _ in 0..<chunk { piece.append(all[position]); position = (position + 1) % total }
            piece.withUnsafeBufferPointer { texel_mic_write($0.baseAddress, $0.count) }
        }
    }
    #endif
}

extension GameSystem {
    /// Consoles whose games can listen to a microphone (the DS and 3DS have one built in).
    var supportsMicrophone: Bool { self == .nds || self == .n3ds }
}
