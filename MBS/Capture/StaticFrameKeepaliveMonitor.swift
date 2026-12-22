import Foundation
import CoreMedia
import CoreVideo

/// Monitors screen video frame flow and periodically emits duplicate keepalive frames
/// when ScreenCaptureKit goes idle on static screens. This prevents large PTS gaps
/// and keeps audio/video synchronization tight in AVAssetWriter and Compositor pipelines.
public final class StaticFrameKeepaliveMonitor: @unchecked Sendable {
    public var onKeepaliveFrame: (@Sendable (VideoFramePacket) -> Void)?

    private let queue: DispatchQueue
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()

    private var lastPacket: VideoFramePacket?
    private var lastFrameHostTime: CMTime = .invalid
    private var isRunning: Bool = false
    private let maxIdleInterval: TimeInterval
    private let keepaliveInterval: TimeInterval

    /// Initializes monitor with an idle threshold after which keepalives start firing.
    /// - Parameters:
    ///   - maxIdleInterval: Time without new frames before emitting a duplicate (default: 0.25s = 4 fps floor).
    ///   - keepaliveInterval: Timer checking interval (default: 0.2s).
    ///   - queue: Dispatch queue for the keepalive timer.
    public init(
        maxIdleInterval: TimeInterval = 0.25,
        keepaliveInterval: TimeInterval = 0.2,
        queue: DispatchQueue = DispatchQueue(label: "com.mbs.capture.keepalive", qos: .userInteractive)
    ) {
        self.maxIdleInterval = maxIdleInterval
        self.keepaliveInterval = keepaliveInterval
        self.queue = queue
    }

    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !isRunning else { return }
        isRunning = true

        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + keepaliveInterval, repeating: keepaliveInterval)
        t.setEventHandler { [weak self] in
            self?.checkIdleAndEmit()
        }
        t.resume()
        self.timer = t
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard isRunning else { return }
        isRunning = false
        timer?.cancel()
        timer = nil
        lastPacket = nil
        lastFrameHostTime = .invalid
    }

    /// Feeds each fresh real frame from ScreenCaptureKit into the monitor.
    public func recordFrame(_ packet: VideoFramePacket) {
        lock.lock()
        lastPacket = packet
        lastFrameHostTime = CMClockGetTime(CMClockGetHostTimeClock())
        lock.unlock()
    }

    private func checkIdleAndEmit() {
        lock.lock()
        guard isRunning, let last = lastPacket, lastFrameHostTime.isValid else {
            lock.unlock()
            return
        }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let delta = CMTimeGetSeconds(CMTimeSubtract(now, lastFrameHostTime))
        guard delta >= maxIdleInterval else {
            lock.unlock()
            return
        }

        // Calculate synthetic PTS for the duplicate frame based on elapsed host clock delta
        let ptsOffset = CMTimeSubtract(now, lastFrameHostTime)
        let syntheticPTS = CMTimeAdd(last.presentationTimeStamp, ptsOffset)

        let duplicate: VideoFramePacket
        if let sb = last.sampleBuffer, let retimed = MediaGeometryUtils.retimeSampleBuffer(sb, newPTS: syntheticPTS) {
            duplicate = VideoFramePacket(
                sampleBuffer: retimed,
                presentationTimeStamp: syntheticPTS,
                duration: last.duration,
                isDuplicateStaticFrame: true
            )
        } else if let pb = last.pixelBuffer {
            duplicate = VideoFramePacket(
                pixelBuffer: pb,
                presentationTimeStamp: syntheticPTS,
                duration: last.duration,
                isDuplicateStaticFrame: true
            )
        } else {
            lock.unlock()
            return
        }
        lock.unlock()

        onKeepaliveFrame?(duplicate)
    }
}
