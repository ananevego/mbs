import XCTest
import AVFoundation
import CoreMedia
@testable import MBS

private final class PacketCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AudioTrackPacket] = []

    func append(_ packet: AudioTrackPacket) {
        lock.lock()
        items.append(packet)
        lock.unlock()
    }

    func snapshot() -> [AudioTrackPacket] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

final class AudioPipelineTests: XCTestCase {
    func testRingBufferWriteReadWrapAndSilencePadding() {
        let ring = StereoAudioRingBuffer(capacityFrames: 100)
        var input = [Float](repeating: 0, count: 60 * 2)
        for i in 0..<(60 * 2) {
            input[i] = Float(i + 1) * 0.01
        }
        input.withUnsafeBufferPointer { ptr in
            ring.write(frames: ptr.baseAddress!, frameCount: 60)
        }
        XCTAssertEqual(ring.availableFrames, 60)

        var output = [Float](repeating: -1, count: 80 * 2)
        let readCount = output.withUnsafeMutableBufferPointer { ptr in
            ring.read(into: ptr.baseAddress!, frameCount: 80)
        }
        XCTAssertEqual(readCount, 60)
        XCTAssertEqual(ring.availableFrames, 0)
        XCTAssertEqual(output[0], 0.01, accuracy: 1e-5)
        XCTAssertEqual(output[59 * 2], Float(59 * 2 + 1) * 0.01, accuracy: 1e-5)
        for i in (60 * 2)..<(80 * 2) {
            XCTAssertEqual(output[i], 0.0, accuracy: 1e-6)
        }
    }

    func testResamplerDynamicRateSwitching44100To24000() throws {
        let resampler = AudioResampler()

        let fmt44 = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 1, interleaved: false)!
        let buf44 = AVAudioPCMBuffer(pcmFormat: fmt44, frameCapacity: 441)!
        buf44.frameLength = 441
        let ch44 = buf44.floatChannelData![0]
        for i in 0..<441 { ch44[i] = sinf(Float(i) * 0.1) * 0.5 }

        let out1 = resampler.convert(pcmBuffer: buf44)
        XCTAssertNotNil(out1)
        XCTAssertGreaterThan(out1!.count, 800)

        let fmt24 = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
        let buf24 = AVAudioPCMBuffer(pcmFormat: fmt24, frameCapacity: 480)!
        buf24.frameLength = 480
        let ch24 = buf24.floatChannelData![0]
        for i in 0..<480 { ch24[i] = cosf(Float(i) * 0.1) * 0.4 }

        let out2 = resampler.convert(pcmBuffer: buf24)
        XCTAssertNotNil(out2)
        XCTAssertGreaterThan(out2!.count, 1500)
    }

    func testCoordinatorHeartbeatEmitsContinuousChunksWithoutInput() {
        let coordinator = AudioPipelineCoordinator()
        coordinator.configure(
            captureSystemAudio: true,
            captureMicrophone: true,
            systemGain: 1.0,
            micGain: 1.0,
            micMuted: false,
            separateTracks: true
        )

        let collector = PacketCollector()
        coordinator.onPacketReady = { packet in
            collector.append(packet)
        }

        coordinator.start()
        coordinator.emitSingleTickForTesting()
        coordinator.emitSingleTickForTesting()
        coordinator.emitSingleTickForTesting()
        coordinator.stop()

        let emittedPackets = collector.snapshot()
        XCTAssertGreaterThanOrEqual(emittedPackets.count, 3)
        var prevPTS = CMTime.invalid
        for packet in emittedPackets {
            if case .separated(let sys, let mic) = packet {
                XCTAssertEqual(CMSampleBufferGetNumSamples(sys), MBSStandardAudioFormat.chunkFrames)
                XCTAssertEqual(CMSampleBufferGetNumSamples(mic), MBSStandardAudioFormat.chunkFrames)
                let pts = CMSampleBufferGetPresentationTimeStamp(sys)
                if prevPTS.isValid {
                    XCTAssertGreaterThan(CMTimeCompare(pts, prevPTS), 0)
                }
                prevPTS = pts
            } else {
                XCTFail("Expected separated tracks packet")
            }
        }
    }
}
