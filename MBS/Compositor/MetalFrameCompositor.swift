import Foundation
import CoreVideo
import CoreMedia
import CoreImage
import Metal

/// Zero-copy passthrough + Metal-backed CIContext scaling compositor with static keepalive frame retention.
public final class MetalFrameCompositor: VideoFrameCompositor, @unchecked Sendable {
    private let lock = NSLock()
    private let poolManager = PixelBufferPoolManager()
    private let ciContext: CIContext?
    private var outputGeometry: VideoOutputGeometry?
    private var lastPixelBuffer: CVPixelBuffer?

    public init() {
        if let device = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: device, options: [
                .cacheIntermediates: false,
                .priorityRequestLow: false
            ])
        } else {
            self.ciContext = CIContext(options: [.useSoftwareRenderer: false])
        }
    }

    public func configure(outputGeometry: VideoOutputGeometry) throws {
        lock.lock()
        self.outputGeometry = outputGeometry
        self.lastPixelBuffer = nil
        lock.unlock()
        try poolManager.configure(geometry: outputGeometry)
    }

    public func processFrame(_ frame: VideoFramePacket) -> VideoFramePacket? {
        guard let sourcePB = frame.pixelBuffer else {
            return frame
        }

        lock.lock()
        let targetGeometry = outputGeometry
        lock.unlock()

        guard let geometry = targetGeometry else {
            lock.lock()
            lastPixelBuffer = sourcePB
            lock.unlock()
            return frame
        }

        let srcW = CVPixelBufferGetWidth(sourcePB)
        let srcH = CVPixelBufferGetHeight(sourcePB)
        let srcFmt = CVPixelBufferGetPixelFormatType(sourcePB)

        // Zero-copy fast path: ScreenCaptureKit already delivers exact NV12 dimensions matching VideoToolbox.
        if srcW == geometry.width && srcH == geometry.height && srcFmt == geometry.pixelFormat {
            lock.lock()
            lastPixelBuffer = sourcePB
            lock.unlock()
            return frame
        }

        // Fallback GPU scaling / color format conversion into pooled IOSurface-backed CVPixelBuffer.
        guard let destPB = poolManager.acquirePixelBuffer(), let ciContext else {
            return frame
        }

        let sourceImage = CIImage(cvPixelBuffer: sourcePB)
        let scaleX = CGFloat(geometry.width) / max(1, CGFloat(srcW))
        let scaleY = CGFloat(geometry.height) / max(1, CGFloat(srcH))
        let scaledImage = sourceImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        let bounds = CGRect(x: 0, y: 0, width: geometry.width, height: geometry.height)

        let colorSpace = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()
        ciContext.render(scaledImage, to: destPB, bounds: bounds, colorSpace: colorSpace)

        lock.lock()
        lastPixelBuffer = destPB
        lock.unlock()

        return VideoFramePacket(
            pixelBuffer: destPB,
            presentationTimeStamp: frame.presentationTimeStamp,
            duration: frame.duration,
            isDuplicateStaticFrame: frame.isDuplicateStaticFrame
        )
    }

    public func makeStaticKeepaliveFrame(at pts: CMTime) -> VideoFramePacket? {
        lock.lock()
        let pb = lastPixelBuffer
        lock.unlock()

        guard let pb else { return nil }
        return VideoFramePacket(
            pixelBuffer: pb,
            presentationTimeStamp: pts,
            duration: .invalid,
            isDuplicateStaticFrame: true
        )
    }

    public func reset() {
        lock.lock()
        lastPixelBuffer = nil
        outputGeometry = nil
        lock.unlock()
        poolManager.flush()
    }
}
