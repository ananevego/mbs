import Foundation
import CoreMedia
import CoreVideo
import VideoToolbox

/// Hardware-accelerated real-time `VTCompressionSession` wrapper for zero-copy `CVPixelBuffer` encoding.
public final class HardwareVideoEncoder: @unchecked Sendable {
    public var onEncodedSampleBuffer: (@Sendable (CMSampleBuffer) -> Void)?

    private var session: VTCompressionSession?
    private let lock = NSLock()

    public init() {}

    public func configure(
        geometry: VideoOutputGeometry,
        codec: VideoCodecOption,
        averageBitrate: Int
    ) throws {
        invalidate()

        let cmCodec: CMVideoCodecType = codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        let encoderSpec: [String: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: true
        ]
        let sourcePixelAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: geometry.pixelFormat,
            kCVPixelBufferWidthKey as String: geometry.width,
            kCVPixelBufferHeightKey as String: geometry.height,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]

        var newSession: VTCompressionSession?
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: VTCompressionOutputCallback = { outputCallbackRefCon, _, status, _, sampleBuffer in
            guard status == noErr, let sampleBuffer, let refcon = outputCallbackRefCon else { return }
            let encoder = Unmanaged<HardwareVideoEncoder>.fromOpaque(refcon).takeUnretainedValue()
            encoder.onEncodedSampleBuffer?(sampleBuffer)
        }

        let createStatus = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(geometry.width),
            height: Int32(geometry.height),
            codecType: cmCodec,
            encoderSpecification: encoderSpec as CFDictionary,
            imageBufferAttributes: sourcePixelAttributes as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: callback,
            refcon: refcon,
            compressionSessionOut: &newSession
        )

        guard createStatus == noErr, let newSession else {
            throw NSError(
                domain: "com.mbs.encoder",
                code: Int(createStatus),
                userInfo: [NSLocalizedDescriptionKey: "Не удалось создать VideoToolbox сессию (код \(createStatus))."]
            )
        }

        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: geometry.frameRate))
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: averageBitrate))
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 2.0))
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanTrue)
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)

        VTCompressionSessionPrepareToEncodeFrames(newSession)

        lock.lock()
        self.session = newSession
        lock.unlock()
    }

    public func encode(pixelBuffer: CVPixelBuffer, pts: CMTime, duration: CMTime = .invalid) {
        lock.lock()
        let activeSession = session
        lock.unlock()

        guard let activeSession else { return }
        VTCompressionSessionEncodeFrame(
            activeSession,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: duration,
            frameProperties: nil,
            sourceFrameRefcon: nil,
            infoFlagsOut: nil
        )
    }

    public func flush() {
        lock.lock()
        let activeSession = session
        lock.unlock()
        guard let activeSession else { return }
        VTCompressionSessionCompleteFrames(activeSession, untilPresentationTimeStamp: .invalid)
    }

    public func invalidate() {
        lock.lock()
        let activeSession = session
        session = nil
        lock.unlock()
        if let activeSession {
            VTCompressionSessionCompleteFrames(activeSession, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(activeSession)
        }
    }

    deinit {
        invalidate()
    }
}
