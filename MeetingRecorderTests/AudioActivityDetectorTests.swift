import AVFoundation
import XCTest
@testable import Meeting_Copilot

final class AudioActivityDetectorTests: XCTestCase {
    func testSilentAudioIsNotAudible() throws {
        let url = temporaryAudioURL(name: "silence")
        defer { try? FileManager.default.removeItem(at: url) }

        try writeTestAudio(to: url, duration: 1.2, amplitude: 0)

        let report = try AudioActivityDetector().analyze(url: url)
        XCTAssertFalse(report.containsAudibleContent)
        XCTAssertEqual(report.activeDuration, 0, accuracy: 0.1)
    }

    func testToneAudioIsAudible() throws {
        let url = temporaryAudioURL(name: "tone")
        defer { try? FileManager.default.removeItem(at: url) }

        try writeTestAudio(to: url, duration: 1.2, amplitude: 0.2)

        let report = try AudioActivityDetector().analyze(url: url)
        XCTAssertTrue(report.containsAudibleContent)
        XCTAssertGreaterThan(report.activeDuration, AudioActivityDetector.minimumActiveDuration)
    }

    private func temporaryAudioURL(name: String) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("im-meeting-\(name)-\(UUID().uuidString).caf")
    }

    private func writeTestAudio(to url: URL, duration: TimeInterval, amplitude: Float) throws {
        let sampleRate = 16_000.0
        let frameCount = AVAudioFrameCount(Int(duration * sampleRate))
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount

        if let samples = buffer.floatChannelData?[0] {
            for frame in 0..<Int(frameCount) {
                let phase = 2.0 * Double.pi * 440.0 * Double(frame) / sampleRate
                samples[frame] = amplitude * Float(sin(phase))
            }
        }

        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}
