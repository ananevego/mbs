import Foundation
import CoreVideo

/// Manages a Metal-compatible, IOSurface-backed `CVPixelBufferPool` for zero-copy frame allocation and scaling.
public final class PixelBufferPoolManager: @unchecked Sendable {
    private let lock = NSLock()
    private var pool: CVPixelBufferPool?
    private var configuredGeometry: VideoOutputGeometry?

    public init() {}

    public func configure(geometry: VideoOutputGeometry) throws {
        lock.lock()
        defer { lock.unlock() }

        if configuredGeometry == geometry, pool != nil {
            return
        }

        let poolAttributes: [String: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey as String: 6
        ]
        let pixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: geometry.pixelFormat,
            kCVPixelBufferWidthKey as String: geometry.width,
            kCVPixelBufferHeightKey as String: geometry.height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ]

        var newPool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(
            kCFAllocatorDefault,
            poolAttributes as CFDictionary,
            pixelBufferAttributes as CFDictionary,
            &newPool
        )
        guard status == kCVReturnSuccess, let newPool else {
            throw NSError(
                domain: "com.mbs.compositor",
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "Не удалось создать CVPixelBufferPool (код \(status))."]
            )
        }

        self.pool = newPool
        self.configuredGeometry = geometry
    }

    public func acquirePixelBuffer() -> CVPixelBuffer? {
        lock.lock()
        let activePool = pool
        lock.unlock()

        guard let activePool else { return nil }
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, activePool, &pixelBuffer)
        return status == kCVReturnSuccess ? pixelBuffer : nil
    }

    public func flush() {
        lock.lock()
        if let activePool = pool {
            CVPixelBufferPoolFlush(activePool, [])
        }
        pool = nil
        configuredGeometry = nil
        lock.unlock()
    }
}
