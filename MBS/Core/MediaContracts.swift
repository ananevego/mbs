import Foundation
import CoreMedia
import CoreVideo
import CoreGraphics

// MARK: - Canonical Media Formats & Buffer Contracts

/// Standard internal uncompressed audio format used across Capture, Audio, Encoder, and Output layers.
public enum MBSStandardAudioFormat {
    public static let sampleRate: Double = 48_000
    public static let channelCount: UInt32 = 2
    public static let bitsPerChannel: UInt32 = 32
    public static let bytesPerFrame: UInt32 = 8
    public static let chunkDurationMs: Int = 20
    public static let chunkFrames: Int = 960
}

/// Zero-copy video frame wrapper preserving retained `CVPixelBuffer` or `CMSampleBuffer` and monotonic `CMTime`.
public struct VideoFramePacket: @unchecked Sendable {
    public let sampleBuffer: CMSampleBuffer?
    public let pixelBuffer: CVPixelBuffer?
    public let presentationTimeStamp: CMTime
    public let duration: CMTime
    public let isDuplicateStaticFrame: Bool

    public init(
        sampleBuffer: CMSampleBuffer,
        presentationTimeStamp: CMTime,
        duration: CMTime = .invalid,
        isDuplicateStaticFrame: Bool = false
    ) {
        self.sampleBuffer = sampleBuffer
        self.pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
        self.presentationTimeStamp = presentationTimeStamp
        self.duration = duration
        self.isDuplicateStaticFrame = isDuplicateStaticFrame
    }

    public init(
        pixelBuffer: CVPixelBuffer,
        presentationTimeStamp: CMTime,
        duration: CMTime = .invalid,
        isDuplicateStaticFrame: Bool = false
    ) {
        self.sampleBuffer = nil
        self.pixelBuffer = pixelBuffer
        self.presentationTimeStamp = presentationTimeStamp
        self.duration = duration
        self.isDuplicateStaticFrame = isDuplicateStaticFrame
    }
}

/// Audio buffer emitted on the continuous 20ms grid or routed into the encoder/writer.
public enum AudioTrackPacket: @unchecked Sendable {
    case mixed(CMSampleBuffer)
    case separated(system: CMSampleBuffer, mic: CMSampleBuffer)

    public var presentationTimeStamp: CMTime {
        switch self {
        case .mixed(let sb):
            return CMSampleBufferGetPresentationTimeStamp(sb)
        case .separated(let sys, _):
            return CMSampleBufferGetPresentationTimeStamp(sys)
        }
    }
}

/// Live audio levels snapshot emitted at ~15–20 Hz for HUD and Popover VU meters.
public struct AudioMeterSnapshot: Equatable, Sendable {
    public let systemLevel: Float
    public let systemClipping: Bool
    public let micLevel: Float
    public let micClipping: Bool

    public static let silent = AudioMeterSnapshot(
        systemLevel: 0,
        systemClipping: false,
        micLevel: 0,
        micClipping: false
    )

    public init(systemLevel: Float, systemClipping: Bool, micLevel: Float, micClipping: Bool) {
        self.systemLevel = systemLevel
        self.systemClipping = systemClipping
        self.micLevel = micLevel
        self.micClipping = micClipping
    }
}

// MARK: - Shared Compositor & Encoder Configuration Contracts

public struct VideoOutputGeometry: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let frameRate: Int
    public let pixelFormat: OSType

    public init(
        width: Int,
        height: Int,
        frameRate: Int,
        pixelFormat: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    ) {
        self.width = max(64, (width / 2) * 2)
        self.height = max(64, (height / 2) * 2)
        self.frameRate = max(15, frameRate)
        self.pixelFormat = pixelFormat
    }
}

public struct EncoderConfiguration: Sendable {
    public let outputURL: URL
    public let containerFormat: ContainerFormat
    public let geometry: VideoOutputGeometry
    public let videoCodec: VideoCodecOption
    public let videoBitrate: Int
    public let separateAudioTracks: Bool
    public let fragmentIntervalSeconds: Double

    public init(
        outputURL: URL,
        containerFormat: ContainerFormat,
        geometry: VideoOutputGeometry,
        videoCodec: VideoCodecOption,
        videoBitrate: Int,
        separateAudioTracks: Bool,
        fragmentIntervalSeconds: Double = 5.0
    ) {
        self.outputURL = outputURL
        self.containerFormat = containerFormat
        self.geometry = geometry
        self.videoCodec = videoCodec
        self.videoBitrate = videoBitrate
        self.separateAudioTracks = separateAudioTracks
        self.fragmentIntervalSeconds = fragmentIntervalSeconds
    }
}

// MARK: - Module Protocols

/// Protocol for zero-copy Metal / CVPixelBufferPool video frame processing (optional scaling, color pass, or duplicate keepalive frames).
public protocol VideoFrameCompositor: AnyObject, Sendable {
    func configure(outputGeometry: VideoOutputGeometry) throws
    func processFrame(_ frame: VideoFramePacket) -> VideoFramePacket?
    func makeStaticKeepaliveFrame(at pts: CMTime) -> VideoFramePacket?
    func reset()
}

/// Protocol for real-time media muxing/writing into `.mp4` / `.mov`.
public protocol MediaMuxingOutput: AnyObject, Sendable {
    var outputURL: URL { get }
    func appendVideoFrame(_ frame: VideoFramePacket)
    func appendAudioPacket(_ packet: AudioTrackPacket)
    func currentEstimatedFileSizeBytes() -> Int64
    func finish() async throws
    func cancel() async
}

/// Protocol for post-recording or drag-and-drop hardware compression.
public protocol MediaCompressing: AnyObject, Sendable {
    func compress(
        sourceURL: URL,
        preset: CompressionPreset,
        targetLimitMB: Int?,
        trashOriginal: Bool,
        onProgress: @escaping @Sendable (Double) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> CompressionJobResult
}

public struct CompressionJobResult: Sendable {
    public let outputURL: URL
    public let originalBytes: Int64
    public let compressedBytes: Int64
    public let skippedBecauseOptimal: Bool

    public init(
        outputURL: URL,
        originalBytes: Int64,
        compressedBytes: Int64,
        skippedBecauseOptimal: Bool
    ) {
        self.outputURL = outputURL
        self.originalBytes = originalBytes
        self.compressedBytes = compressedBytes
        self.skippedBecauseOptimal = skippedBecauseOptimal
    }
}

/// Protocol for timestamp synchronization across video, system audio, and microphone streams.
public protocol TimelineSyncControlling: AnyObject, Sendable {
    var isPaused: Bool { get }
    func reset()
    func pause(at hostPTS: CMTime)
    func resume(at hostPTS: CMTime)
    func mapVideoPTS(_ sourcePTS: CMTime) -> CMTime?
    func currentElapsedSeconds(at hostPTS: CMTime) -> TimeInterval
}
