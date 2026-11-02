import AVFoundation
import Foundation

struct AudioActivityReport {
    let duration: TimeInterval
    let activeDuration: TimeInterval
    let peakDBFS: Float

    var containsAudibleContent: Bool {
        activeDuration >= AudioActivityDetector.minimumActiveDuration
    }
}

struct AudioActivityDetector {
    static let silenceThresholdDBFS: Float = -55
    static let minimumActiveDuration: TimeInterval = 0.8

    private let analysisSampleRate = 48_000.0

    func analyze(url: URL) throws -> AudioActivityReport {
        let asset = AVURLAsset(url: url)
        let totalDuration = CMTimeGetSeconds(asset.duration)
        guard let track = asset.tracks(withMediaType: .audio).first else {
            return AudioActivityReport(duration: totalDuration.isFinite ? totalDuration : 0, activeDuration: 0, peakDBFS: -Float.infinity)
        }

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: analysisSampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
        )
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw LLMError.invalidResponse
        }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? LLMError.invalidResponse
        }

        let threshold = pow(10, Self.silenceThresholdDBFS / 20)
        var activeFrames: AVAudioFramePosition = 0
        var peakRMS: Float = 0

        while let sampleBuffer = output.copyNextSampleBuffer() {
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
                continue
            }
            let sampleCount = CMSampleBufferGetNumSamples(sampleBuffer)
            guard sampleCount > 0 else { continue }

            let rms = try rmsLevel(blockBuffer: blockBuffer, sampleCount: sampleCount)
            peakRMS = max(peakRMS, rms)
            if rms >= threshold {
                activeFrames += AVAudioFramePosition(sampleCount)
            }
        }

        if reader.status == .failed {
            throw reader.error ?? LLMError.invalidResponse
        }

        let activeDuration = Double(activeFrames) / analysisSampleRate
        let peakDBFS = peakRMS > 0 ? 20 * log10(peakRMS) : -Float.infinity
        return AudioActivityReport(
            duration: totalDuration.isFinite ? totalDuration : 0,
            activeDuration: activeDuration,
            peakDBFS: peakDBFS
        )
    }

    private func rmsLevel(blockBuffer: CMBlockBuffer, sampleCount: Int) throws -> Float {
        var lengthAtOffset = 0
        var totalLength = 0
        var rawPointer: UnsafeMutablePointer<Int8>?
        let status = CMBlockBufferGetDataPointer(
            blockBuffer,
            atOffset: 0,
            lengthAtOffsetOut: &lengthAtOffset,
            totalLengthOut: &totalLength,
            dataPointerOut: &rawPointer
        )
        guard status == kCMBlockBufferNoErr, let rawPointer else {
            throw LLMError.invalidResponse
        }

        let floatCount = min(sampleCount, totalLength / MemoryLayout<Float>.size)
        guard floatCount > 0 else { return 0 }
        let sumSquares = rawPointer.withMemoryRebound(to: Float.self, capacity: floatCount) { pointer -> Float in
            var sum: Float = 0
            for index in 0..<floatCount {
                let sample = pointer[index]
                sum += sample * sample
            }
            return sum
        }
        return sqrt(sumSquares / Float(floatCount))
    }
}
