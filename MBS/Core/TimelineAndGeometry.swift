import Foundation
import CoreMedia
import VideoToolbox

/// Shared timestamp synchronization and geometry utilities used across Capture, Compositor, Encoder, and Output.
public final class PauseTimeMapper: TimelineSyncControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var sessionStartPTS: CMTime?
    private var pauseStartPTS: CMTime?
    private var totalPausedDuration: CMTime = .zero
    private(set) public var isPaused: Bool = false

    public var hasStarted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return sessionStartPTS != nil
    }

    public init() {}

    public func reset() {
        lock.lock()
        sessionStartPTS = nil
        pauseStartPTS = nil
        totalPausedDuration = .zero
        isPaused = false
        lock.unlock()
    }

    public func pause(at hostPTS: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
        lock.lock()
        defer { lock.unlock() }
        guard !isPaused else { return }
        isPaused = true
        pauseStartPTS = hostPTS
    }

    public func resume(at hostPTS: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
        lock.lock()
        defer { lock.unlock() }
        guard isPaused else { return }
        if let start = pauseStartPTS {
            let delta = CMTimeSubtract(hostPTS, start)
            if CMTimeCompare(delta, .zero) > 0 {
                totalPausedDuration = CMTimeAdd(totalPausedDuration, delta)
            }
        }
        pauseStartPTS = nil
        isPaused = false
    }

    public func mapVideoPTS(_ sourcePTS: CMTime) -> CMTime? {
        lock.lock()
        defer { lock.unlock() }

        guard !isPaused else { return nil }
        if sessionStartPTS == nil {
            sessionStartPTS = sourcePTS
        }
        guard let start = sessionStartPTS else { return nil }
        let elapsed = CMTimeSubtract(sourcePTS, start)
        let adjusted = CMTimeSubtract(elapsed, totalPausedDuration)
        return CMTimeCompare(adjusted, .zero) >= 0 ? adjusted : .zero
    }

    public func currentElapsedSeconds(at hostPTS: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        guard let start = sessionStartPTS else { return 0 }
        let effectiveEnd = isPaused ? (pauseStartPTS ?? hostPTS) : hostPTS
        let elapsed = CMTimeSubtract(effectiveEnd, start)
        let adjusted = CMTimeSubtract(elapsed, totalPausedDuration)
        return max(0, CMTimeGetSeconds(adjusted))
    }
}

public enum MediaGeometryUtils {
    public static func cappedSize(width: Int, height: Int, maxHeight: Int?) -> (Int, Int) {
        var w = max(64, width)
        var h = max(64, height)
        if let maxH = maxHeight, h > maxH {
            let ratio = Double(maxH) / Double(h)
            h = maxH
            w = Int(round(Double(w) * ratio))
        }
        w = (w / 2) * 2
        h = (h / 2) * 2
        return (max(64, w), max(64, h))
    }

    public static func retimeSampleBuffer(_ sampleBuffer: CMSampleBuffer, newPTS: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard count > 0 else { return nil }

        var timingInfo = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &timingInfo, entriesNeededOut: &count)

        for i in 0..<timingInfo.count {
            timingInfo[i].presentationTimeStamp = newPTS
            timingInfo[i].decodeTimeStamp = .invalid
        }

        var copyOut: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: count,
            sampleTimingArray: &timingInfo,
            sampleBufferOut: &copyOut
        )
        return status == noErr ? copyOut : nil
    }

    /// Creates a `CMSampleBuffer` wrapping a `CVPixelBuffer` (zero-copy) at `pts`.
    public static func makeVideoSampleBuffer(
        pixelBuffer: CVPixelBuffer,
        pts: CMTime,
        duration: CMTime = .invalid
    ) -> CMSampleBuffer? {
        var formatDesc: CMVideoFormatDescription?
        let fmtStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDesc
        )
        guard fmtStatus == noErr, let formatDesc else { return nil }

        var timing = CMSampleTimingInfo(
            duration: duration,
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDesc,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        return sbStatus == noErr ? sampleBuffer : nil
    }
}
