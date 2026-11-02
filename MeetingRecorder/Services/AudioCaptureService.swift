import Foundation
import ScreenCaptureKit
import AVFoundation
import CoreMedia
import os.log

private let audioLogger = Logger(subsystem: "com.meetingrecorder", category: "AudioCapture")

/// Records both system audio (via ScreenCaptureKit) AND microphone audio (via AVAudioEngine).
/// Each 5-minute window is mixed into a single AAC chunk and announced via `onChunkReady`.
/// On stop, the full meeting is mixed into a single replayable file at the original outputURL.
@Observable
final class AudioCaptureService: NSObject {
    private(set) var isRecording = false
    private(set) var recordingDuration: TimeInterval = 0

    /// Called when a chunk file is finalized (and mixed) — ready for transcription.
    /// Parameters: (chunk file URL, chunk index, isLast)
    var onChunkReady: ((URL, Int, Bool) -> Void)?

    /// Called when the system audio stream (SCStream) dies unexpectedly mid-recording.
    /// Typical causes: display sleep, display unplugged, Mission Control switch.
    /// The caller (MenuBarViewModel) should treat this as an implicit stop and run
    /// the full finalization flow — otherwise the in-memory transcripts get lost.
    var onUnexpectedStop: ((Error) -> Void)?

    /// Duration of each rolling chunk in seconds (5 minutes).
    private let chunkDuration: TimeInterval = 5 * 60

    /// Linear gain multiplier applied to mic samples before AAC encoding.
    /// Boosts distant in-room voices that the built-in MacBook mic captures at low SPL.
    /// 6.0× ≈ +15.5 dB; combined with soft clipping this avoids harsh distortion when
    /// the speaker is close to the mic. Tuned for in-person conference room scenarios.
    private let micGain: Float = 6.0

    /// Compute a safe AAC bitrate for a given sample rate. AAC encoder rejects high
    /// bitrates at low sample rates (e.g. 192k @ 16kHz mono → encoder init fails with
    /// error 560226676). Bluetooth headphones in HFP/SCO mode force the mic input to
    /// 16kHz, so without scaling, our `micAACBitrate = 192_000` was making mic recording
    /// fail entirely whenever BT headphones were active.
    private static func aacBitrate(forSampleRate sr: Double) -> Int {
        if sr <= 8_000 { return 32_000 }
        if sr <= 16_000 { return 64_000 }
        if sr <= 24_000 { return 96_000 }
        if sr <= 44_100 { return 128_000 }
        return 192_000  // 48kHz and up — full quality for built-in mic / line-in
    }

    /// How often (in mic buffer callbacks) to log the RMS level. ~10 buffers ≈ every 1s
    /// at 4096-frame buffers @ 48 kHz. Used to verify the mic is actually picking up audio.
    private let micRMSLogInterval = 10
    private var micRMSCounter = 0
    /// Total mic buffers received since recording started — for the first-buffer log.
    private var micBufferCount = 0

    // MARK: - System audio (ScreenCaptureKit)
    private var stream: SCStream?
    private var sysMainWriter: AVAssetWriter?
    private var sysMainInput: AVAssetWriterInput?
    private var sysMainURL: URL?
    private var isSysMainStarted = false

    private var sysChunkWriter: AVAssetWriter?
    private var sysChunkInput: AVAssetWriterInput?
    private var sysChunkURL: URL?
    private var sysChunkStartPTS: CMTime?

    // MARK: - Microphone audio (AVAudioEngine)
    private var micEngine: AVAudioEngine?
    private var micFormat: AVAudioFormat?
    private var micMainFile: AVAudioFile?
    private var micMainURL: URL?
    private var micChunkFile: AVAudioFile?
    private var micChunkURL: URL?
    /// Serial queue protecting concurrent access to mic file objects from the input tap.
    private let micFileQueue = DispatchQueue(label: "com.meetingrecorder.micfile")

    // MARK: - Common
    private var chunkIndex = 0
    private var chunksDirectory: URL?
    private var outputURL: URL?
    private var startTime: Date?
    private var durationTimer: Timer?
    private var systemBufferCount = 0
    private var hasMic = false

    // MARK: - Public API

    /// Start capturing system audio + mic. Each 5-min chunk is mixed and emitted via onChunkReady.
    /// On stop, returns the URL of the mixed full-meeting AAC file.
    func startCapture(outputURL: URL) async throws {
        audioLogger.info("startCapture: entered")
        guard !isRecording else {
            audioLogger.info("startCapture: already recording, bailing")
            return
        }
        self.outputURL = outputURL
        systemBufferCount = 0
        micBufferCount = 0
        micRMSCounter = 0
        isSysMainStarted = false
        chunkIndex = 0
        sysChunkStartPTS = nil
        hasMic = false

        // Layout:
        //   outputURL                       → mixed final file (created on stop)
        //   <name>.system.m4a               → temp system-only main file
        //   <name>.mic.m4a                  → temp mic-only main file
        //   chunks_<name>/sys_N.m4a         → temp system chunk
        //   chunks_<name>/mic_N.m4a         → temp mic chunk
        //   chunks_<name>/chunk_N.m4a       → mixed chunk (sent to LLM)
        let baseName = outputURL.deletingPathExtension().lastPathComponent
        let parent = outputURL.deletingLastPathComponent()

        sysMainURL = parent.appendingPathComponent("\(baseName).system.m4a")
        micMainURL = parent.appendingPathComponent("\(baseName).mic.m4a")

        let chunksDir = parent.appendingPathComponent("chunks_\(baseName)")
        try? FileManager.default.removeItem(at: chunksDir)
        try FileManager.default.createDirectory(at: chunksDir, withIntermediateDirectories: true)
        self.chunksDirectory = chunksDir
        audioLogger.info("startCapture: dirs ready, setting up system main writer")

        // System audio writers (main + first chunk)
        try setupSystemMainWriter()
        audioLogger.info("startCapture: system main writer ready, setting up first chunk writer")
        try setupSystemChunkWriter()
        audioLogger.info("startCapture: chunk writer ready, setting up mic engine (may block briefly on AVAudioEngine init)")

        // Microphone engine + files (main + first chunk)
        // If mic setup fails, we still record system audio
        do {
            try setupMicEngine()
            hasMic = true
            audioLogger.info("startCapture: mic engine ok")
        } catch {
            audioLogger.error("Mic setup failed, continuing with system audio only: \(error.localizedDescription)")
        }

        // ScreenCaptureKit setup — SCShareableContent.current may block waiting for
        // the screen-recording permission prompt response (or hang if TCC is wedged).
        audioLogger.info("startCapture: about to call SCShareableContent.current")
        let content = try await SCShareableContent.current
        audioLogger.info("startCapture: SCShareableContent returned, displays=\(content.displays.count)")
        guard let display = content.displays.first else {
            throw CaptureError.noDisplay
        }

        let filter = SCContentFilter(
            display: display,
            including: content.applications,
            exceptingWindows: []
        )

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = Int(Constants.Audio.sampleRate)
        config.channelCount = Int(Constants.Audio.channelCount)
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        audioLogger.info("startCapture: creating SCStream")
        stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream?.addStreamOutput(self, type: .audio, sampleHandlerQueue: .global(qos: .userInitiated))
        try stream?.addStreamOutput(self, type: .screen, sampleHandlerQueue: .global(qos: .background))

        audioLogger.info("startCapture: calling stream.startCapture (may block)")
        try await stream?.startCapture()
        audioLogger.info("startCapture: stream started OK, starting duration timer")
        await startTimer()
        audioLogger.info("startCapture: done, recording is now live")
    }

    func stopCapture() async -> URL? {
        // Used to early-return when !isRecording — but that lost data when SCStream
        // died unexpectedly (delegate flipped the flag mid-recording). Now we always
        // attempt to flush whatever's still in flight. The `guard sysMainWriter != nil`
        // (and similar) on each stage protects against being called when truly nothing
        // was set up.
        guard sysMainWriter != nil || micEngine != nil || stream != nil else {
            return nil
        }

        // 1. Stop system audio capture (no-op if stream already died)
        try? await stream?.stopCapture()
        stream = nil

        sysMainInput?.markAsFinished()
        await sysMainWriter?.finishWriting()
        let finalSysMainURL = sysMainURL
        sysMainWriter = nil
        sysMainInput = nil

        // 2. Stop microphone engine, then close files (atomic via micFileQueue)
        if let engine = micEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            micEngine = nil
        }
        var finalMicMainURL: URL?
        var finalMicChunkURL: URL?
        micFileQueue.sync {
            finalMicMainURL = micMainURL
            finalMicChunkURL = micChunkURL
            micMainFile = nil   // releases file handle, flushes encoder
            micChunkFile = nil
        }

        // 3. Finalize last system chunk
        let lastIdx = chunkIndex
        sysChunkInput?.markAsFinished()
        let lastSysChunkURL = sysChunkURL
        await sysChunkWriter?.finishWriting()
        sysChunkWriter = nil
        sysChunkInput = nil
        sysChunkURL = nil

        // 4. Mix last chunk and fire callback
        if let mixedLastChunkURL = await mixChunk(
            systemURL: lastSysChunkURL,
            micURL: finalMicChunkURL,
            chunkIndex: lastIdx
        ) {
            audioLogger.info("Last chunk \(lastIdx) mixed → \(mixedLastChunkURL.lastPathComponent)")
            onChunkReady?(mixedLastChunkURL, lastIdx, true)
        } else if let lastSysChunkURL {
            audioLogger.warning("Last chunk mix failed, using system-only fallback")
            onChunkReady?(lastSysChunkURL, lastIdx, true)
        }

        // 5. Mix the main files into the final replay file at outputURL
        let mixedMainURL: URL?
        if let outputURL {
            mixedMainURL = await mixToFinalOutput(
                systemURL: finalSysMainURL,
                micURL: finalMicMainURL,
                outputURL: outputURL
            )
        } else {
            mixedMainURL = finalSysMainURL
        }

        await MainActor.run {
            isRecording = false
            durationTimer?.invalidate()
            durationTimer = nil
        }

        audioLogger.info("Capture stopped. Buffers: \(self.systemBufferCount), chunks: \(self.chunkIndex + 1), hasMic: \(self.hasMic)")
        return mixedMainURL
    }

    // MARK: - Setup helpers

    private func aacSettings(sampleRate: Double = Constants.Audio.sampleRate, channels: Int = Constants.Audio.channelCount, bitrate: Int = 128_000) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: bitrate
        ]
    }

    private func setupSystemMainWriter() throws {
        guard let url = sysMainURL else { return }
        try? FileManager.default.removeItem(at: url)

        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings())
        input.expectsMediaDataInRealTime = true
        if writer.canAdd(input) { writer.add(input) }

        sysMainWriter = writer
        sysMainInput = input
        audioLogger.info("System main writer ready at \(url.lastPathComponent)")
    }

    private func setupSystemChunkWriter() throws {
        guard let chunksDir = chunksDirectory else { return }
        let url = chunksDir.appendingPathComponent("sys_\(chunkIndex).m4a")
        try? FileManager.default.removeItem(at: url)

        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings())
        input.expectsMediaDataInRealTime = true
        if writer.canAdd(input) { writer.add(input) }

        sysChunkWriter = writer
        sysChunkInput = input
        sysChunkURL = url
        sysChunkStartPTS = nil
    }

    private func setupMicEngine() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode

        // Honor the user's preferred input device if they picked one in Settings.
        // Falls back to system default if the preferred device isn't currently attached
        // (e.g. they unplugged the USB mic) or no preference was set.
        let preferredUID = UserDefaults.standard.string(forKey: Constants.Defaults.micInputDeviceUID) ?? ""
        if let preferred = AudioInputDeviceManager.resolveDevice(forUID: preferredUID),
           let audioUnit = input.audioUnit {
            var deviceID = preferred.id
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &deviceID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            if status == noErr {
                audioLogger.info("Mic engine: bound to preferred device '\(preferred.name)'")
            } else {
                audioLogger.warning("Mic engine: failed to bind '\(preferred.name)' (OSStatus=\(status)); falling back to system default")
            }
        }

        let format = input.outputFormat(forBus: 0)

        // Sanity-check the input format — some virtual devices report 0 channels
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw CaptureError.audioEngineFailure
        }
        self.micFormat = format

        // Set up main mic file
        guard let micURL = micMainURL else {
            throw CaptureError.audioEngineFailure
        }
        try? FileManager.default.removeItem(at: micURL)
        let bitrate = Self.aacBitrate(forSampleRate: format.sampleRate)
        let micSettings = aacSettings(sampleRate: format.sampleRate, channels: Int(format.channelCount), bitrate: bitrate)
        let mainFile = try AVAudioFile(
            forWriting: micURL,
            settings: micSettings,
            commonFormat: format.commonFormat,
            interleaved: format.isInterleaved
        )
        self.micMainFile = mainFile

        // Set up first mic chunk file
        try setupMicChunkFile()

        // Install input tap → apply gain → write to both main + current chunk
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.micBufferCount += 1
            // First-buffer log: tells us whether the tap is firing AT ALL
            if self.micBufferCount == 1 {
                audioLogger.info("Mic tap: first buffer received (frames=\(buffer.frameLength))")
            }
            self.amplifyAndSoftClip(buffer, gain: self.micGain)
            self.micFileQueue.sync {
                try? self.micMainFile?.write(from: buffer)
                try? self.micChunkFile?.write(from: buffer)
            }
            self.logMicLevelIfNeeded(buffer)
        }

        engine.prepare()
        try engine.start()
        self.micEngine = engine

        // Log which physical input device is actually being used so we can tell when
        // the OS is routing mic from BT vs built-in vs something else.
        let deviceName = currentInputDeviceName() ?? "(unknown)"
        audioLogger.info("Mic engine started: \(format.sampleRate)Hz \(format.channelCount)ch, common=\(format.commonFormat.rawValue), gain=\(self.micGain)x, device=\(deviceName)")
    }

    /// Query Core Audio for the current default input device's name. Lets us see
    /// in the log whether the mic input is BT, built-in, or some virtual device.
    private func currentInputDeviceName() -> String? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                                 &address, 0, nil, &size, &deviceID)
        guard status == noErr else { return nil }

        var nameRef: CFString = "" as CFString
        var nameSize = UInt32(MemoryLayout<CFString>.size)
        var nameAddress = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let nameStatus = AudioObjectGetPropertyData(deviceID, &nameAddress, 0, nil,
                                                     &nameSize, &nameRef)
        guard nameStatus == noErr else { return nil }
        return nameRef as String
    }

    // MARK: - Mic gain + level monitoring

    /// Multiply each Float32 sample by `gain`, then soft-clip to ±1.0.
    /// Soft clipping avoids the harsh artifacts of hard clipping while still keeping
    /// the encoder happy. Operates in-place on the buffer.
    private func amplifyAndSoftClip(_ buffer: AVAudioPCMBuffer, gain: Float) {
        guard gain != 1.0, let channelData = buffer.floatChannelData else { return }
        let frameLength = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)

        for ch in 0..<channelCount {
            let samples = channelData[ch]
            for i in 0..<frameLength {
                let amplified = samples[i] * gain
                samples[i] = softClip(amplified)
            }
        }
    }

    /// Soft clipping curve: linear in [-1, 1], then asymptotes toward ±1.
    /// Preserves dynamics of normal-level audio while gracefully limiting peaks.
    @inline(__always)
    private func softClip(_ x: Float) -> Float {
        if x > 1.0 { return 1.0 - 1.0 / (1.0 + (x - 1.0) * 4.0) }
        if x < -1.0 { return -1.0 + 1.0 / (1.0 + (-1.0 - x) * 4.0) }
        return x
    }

    /// Periodically log the mic input level so we can tell at a glance whether the
    /// engine is receiving any audio (helps diagnose silent-mic scenarios).
    private func logMicLevelIfNeeded(_ buffer: AVAudioPCMBuffer) {
        micRMSCounter += 1
        guard micRMSCounter % micRMSLogInterval == 0,
              let channelData = buffer.floatChannelData else { return }

        let frameLength = Int(buffer.frameLength)
        let samples = channelData[0]
        var sumSquares: Float = 0
        for i in 0..<frameLength {
            sumSquares += samples[i] * samples[i]
        }
        let rms = sqrt(sumSquares / Float(frameLength))
        let db = 20 * log10(max(rms, 0.0001))
        audioLogger.info("Mic RMS: \(String(format: "%.4f", rms)) (~\(String(format: "%.1f", db)) dBFS)")
    }

    private func setupMicChunkFile() throws {
        guard let chunksDir = chunksDirectory, let format = micFormat else { return }
        let url = chunksDir.appendingPathComponent("mic_\(chunkIndex).m4a")
        try? FileManager.default.removeItem(at: url)

        let bitrate = Self.aacBitrate(forSampleRate: format.sampleRate)
        let micSettings = aacSettings(sampleRate: format.sampleRate, channels: Int(format.channelCount), bitrate: bitrate)
        let file = try AVAudioFile(
            forWriting: url,
            settings: micSettings,
            commonFormat: format.commonFormat,
            interleaved: format.isInterleaved
        )
        // Atomic swap so the input tap never sees a half-set file
        micFileQueue.sync {
            micChunkFile = file
            micChunkURL = url
        }
    }

    /// Rotate both the system writer and mic file for the next chunk.
    /// Detaches finalize + mix to a Task so the audio sample handler doesn't block.
    private func rotateChunkAsync() {
        // Snapshot current chunk state for system audio
        let oldSysWriter = sysChunkWriter
        let oldSysInput = sysChunkInput
        let oldSysURL = sysChunkURL
        let idx = chunkIndex

        sysChunkWriter = nil
        sysChunkInput = nil
        sysChunkURL = nil
        sysChunkStartPTS = nil

        oldSysInput?.markAsFinished()

        // Snapshot + clear current mic chunk file (atomic)
        var oldMicURL: URL?
        micFileQueue.sync {
            oldMicURL = micChunkURL
            micChunkFile = nil  // closes file
            micChunkURL = nil
        }

        // Asynchronously: finalize system writer, mix with mic chunk, fire callback
        Task { [weak self] in
            await oldSysWriter?.finishWriting()
            guard let self else { return }

            if let mixedURL = await self.mixChunk(systemURL: oldSysURL, micURL: oldMicURL, chunkIndex: idx) {
                audioLogger.info("Chunk \(idx) mixed → \(mixedURL.lastPathComponent)")
                self.onChunkReady?(mixedURL, idx, false)
            } else if let oldSysURL {
                audioLogger.warning("Chunk \(idx) mix failed; using system-only fallback")
                self.onChunkReady?(oldSysURL, idx, false)
            }
        }
    }

    // MARK: - Mixing

    /// Mix system + mic chunk files into a single AAC chunk file (deletes sources on success).
    private func mixChunk(systemURL: URL?, micURL: URL?, chunkIndex idx: Int) async -> URL? {
        guard let chunksDir = chunksDirectory else { return nil }
        let mixedURL = chunksDir.appendingPathComponent("chunk_\(idx).m4a")
        try? FileManager.default.removeItem(at: mixedURL)
        return await mixSources(systemURL: systemURL, micURL: micURL, outputURL: mixedURL, deleteSources: true)
    }

    /// Mix the main system + main mic into the final output URL. Sources are deleted on success.
    private func mixToFinalOutput(systemURL: URL?, micURL: URL?, outputURL: URL) async -> URL? {
        try? FileManager.default.removeItem(at: outputURL)
        return await mixSources(systemURL: systemURL, micURL: micURL, outputURL: outputURL, deleteSources: true)
    }

    /// Combine two audio AAC files into one mixed file via AVMutableComposition.
    /// Both tracks playing simultaneously = mixed audio. If one source is missing/empty, the other is used.
    private func mixSources(systemURL: URL?, micURL: URL?, outputURL: URL, deleteSources: Bool) async -> URL? {
        let validSystem = systemURL.flatMap { fileHasAudio($0) ? $0 : nil }
        let validMic = micURL.flatMap { fileHasAudio($0) ? $0 : nil }

        // Edge cases: only one source available → just copy that one
        if validSystem == nil && validMic == nil {
            audioLogger.error("mixSources: neither source has audio")
            return nil
        }
        if validSystem == nil, let validMic {
            try? FileManager.default.copyItem(at: validMic, to: outputURL)
            if deleteSources { cleanupSources(systemURL: systemURL, micURL: micURL) }
            return outputURL
        }
        if validMic == nil, let validSystem {
            try? FileManager.default.copyItem(at: validSystem, to: outputURL)
            if deleteSources { cleanupSources(systemURL: systemURL, micURL: micURL) }
            return outputURL
        }

        // Both valid — mix via AVMutableComposition
        let composition = AVMutableComposition()
        do {
            for source in [validSystem!, validMic!] {
                let asset = AVURLAsset(url: source)
                let assetTracks = try await asset.loadTracks(withMediaType: .audio)
                guard let assetTrack = assetTracks.first else { continue }
                let duration = try await asset.load(.duration)
                guard let track = composition.addMutableTrack(
                    withMediaType: .audio,
                    preferredTrackID: kCMPersistentTrackID_Invalid
                ) else { continue }
                try track.insertTimeRange(
                    CMTimeRange(start: .zero, duration: duration),
                    of: assetTrack,
                    at: .zero
                )
            }

            guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
                audioLogger.error("mixSources: cannot create exporter")
                return nil
            }
            exporter.outputURL = outputURL
            exporter.outputFileType = .m4a
            await exporter.export()

            if exporter.status == .completed {
                if deleteSources { cleanupSources(systemURL: systemURL, micURL: micURL) }
                return outputURL
            } else {
                audioLogger.error("mixSources export failed: \(exporter.error?.localizedDescription ?? "unknown")")
                // Fallback: at least use system audio so transcription has something
                if let validSystem {
                    try? FileManager.default.copyItem(at: validSystem, to: outputURL)
                    if deleteSources { cleanupSources(systemURL: systemURL, micURL: micURL) }
                    return outputURL
                }
                return nil
            }
        } catch {
            audioLogger.error("mixSources composition error: \(error.localizedDescription)")
            return nil
        }
    }

    private func cleanupSources(systemURL: URL?, micURL: URL?) {
        if let systemURL { try? FileManager.default.removeItem(at: systemURL) }
        if let micURL { try? FileManager.default.removeItem(at: micURL) }
    }

    /// Quickly check whether a file exists and has non-zero size.
    private func fileHasAudio(_ url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        return size > 1024  // a valid AAC file has at least a few KB of header + frames
    }

    @MainActor
    private func startTimer() {
        isRecording = true
        startTime = Date()
        recordingDuration = 0
        durationTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, let startTime = self.startTime else { return }
            self.recordingDuration = Date().timeIntervalSince(startTime)
        }
    }
}

// MARK: - SCStreamDelegate
extension AudioCaptureService: SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        audioLogger.error("SCStream error: \(error.localizedDescription)")
        // DON'T flip isRecording here — that would make stopCapture() bail early
        // (the `guard isRecording else { return nil }`) and lose all the in-memory
        // transcripts + the mic file we've been writing to. Instead, hand off to
        // the upper layer which will run the full stop flow gracefully.
        if let cb = onUnexpectedStop {
            cb(error)
        } else {
            // Fallback if no caller wired up — preserve legacy behavior so we don't
            // leave a phantom "still recording" state forever.
            Task { @MainActor in
                self.isRecording = false
                self.durationTimer?.invalidate()
            }
        }
    }
}

// MARK: - SCStreamOutput
extension AudioCaptureService: SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }

        systemBufferCount += 1
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        // Start system main writer on first audio buffer
        if !isSysMainStarted {
            sysMainWriter?.startWriting()
            sysMainWriter?.startSession(atSourceTime: pts)
            isSysMainStarted = true
            audioLogger.info("System main writer started @ \(pts.seconds)s")
        }
        if sysMainInput?.isReadyForMoreMediaData == true {
            sysMainInput?.append(sampleBuffer)
        }

        // System chunk writer — lazy-start on first sample of each chunk
        if sysChunkStartPTS == nil {
            sysChunkWriter?.startWriting()
            sysChunkWriter?.startSession(atSourceTime: pts)
            sysChunkStartPTS = pts
        }
        if sysChunkInput?.isReadyForMoreMediaData == true {
            sysChunkInput?.append(sampleBuffer)
        }

        // Rotate when chunk fills up
        if let start = sysChunkStartPTS {
            let elapsed = CMTimeGetSeconds(CMTimeSubtract(pts, start))
            if elapsed >= chunkDuration {
                rotateChunkAsync()
                chunkIndex += 1
                do {
                    try setupSystemChunkWriter()
                    if hasMic {
                        try setupMicChunkFile()
                    }
                } catch {
                    audioLogger.error("Failed to set up chunk \(self.chunkIndex): \(error.localizedDescription)")
                }
            }
        }

        if systemBufferCount % 1000 == 0 {
            audioLogger.info("Audio buffer #\(self.systemBufferCount), current chunk: \(self.chunkIndex)")
        }
    }
}

// MARK: - Errors
enum CaptureError: LocalizedError {
    case appNotFound
    case noDisplay
    case audioEngineFailure
    case permissionDenied

    var errorDescription: String? {
        switch self {
        case .appNotFound: return "Meeting app not found in running applications"
        case .noDisplay: return "No display available for content capture"
        case .audioEngineFailure: return "Failed to initialize audio engine"
        case .permissionDenied: return "Screen recording permission not granted"
        }
    }
}
