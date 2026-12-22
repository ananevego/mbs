import XCTest
import CoreMedia
import CoreVideo
@testable import MBS

final class CompositorTests: XCTestCase {
    func testZeroCopyPassthroughAndStaticKeepalive() throws {
        let compositor = MetalFrameCompositor()
        let geometry = VideoOutputGeometry(width: 256, height: 144, frameRate: 60)
        try compositor.configure(outputGeometry: geometry)

        var pb: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            256,
            144,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary,
            &pb
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let inputPB = try XCTUnwrap(pb)

        let pts1 = CMTime(seconds: 1.0, preferredTimescale: 600)
        let inputPacket = VideoFramePacket(pixelBuffer: inputPB, presentationTimeStamp: pts1)
        let outputPacket = try XCTUnwrap(compositor.processFrame(inputPacket))
        XCTAssertTrue(outputPacket.pixelBuffer === inputPB, "Matching NV12 buffer should pass through zero-copy")

        let keepalivePTS = CMTime(seconds: 2.2, preferredTimescale: 600)
        let keepalive = try XCTUnwrap(compositor.makeStaticKeepaliveFrame(at: keepalivePTS))
        XCTAssertTrue(keepalive.isDuplicateStaticFrame)
        XCTAssertTrue(keepalive.pixelBuffer === inputPB)
        XCTAssertEqual(CMTimeGetSeconds(keepalive.presentationTimeStamp), 2.2, accuracy: 0.0001)
    }

    func testScalingResizesMismatchedPixelBufferIntoPool() throws {
        let compositor = MetalFrameCompositor()
        let geometry = VideoOutputGeometry(width: 128, height: 128, frameRate: 30)
        try compositor.configure(outputGeometry: geometry)

        var pb: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            320,
            240,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary,
            &pb
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let inputPB = try XCTUnwrap(pb)

        let pts = CMTime(seconds: 0.5, preferredTimescale: 600)
        let outputPacket = try XCTUnwrap(compositor.processFrame(VideoFramePacket(pixelBuffer: inputPB, presentationTimeStamp: pts)))
        let outPB = try XCTUnwrap(outputPacket.pixelBuffer)
        XCTAssertEqual(CVPixelBufferGetWidth(outPB), 128)
        XCTAssertEqual(CVPixelBufferGetHeight(outPB), 128)
    }
}
