import XCTest
import CoreMedia
import CoreVideo
@testable import MBS

final class GeometryAndCompressionMathTests: XCTestCase {
    func testCappedSizeEnforcesEvenDimensionsAndCap() {
        let (w1, h1) = MediaGeometryUtils.cappedSize(width: 3025, height: 1963, maxHeight: 1080)
        XCTAssertEqual(h1, 1080)
        XCTAssertEqual(w1 % 2, 0)
        XCTAssertEqual(h1 % 2, 0)

        let (w2, h2) = MediaGeometryUtils.cappedSize(width: 17, height: 19, maxHeight: nil)
        XCTAssertEqual(w2, 64)
        XCTAssertEqual(h2, 64)
    }

    func testTargetBitrateComputationRespectsFloor() {
        let bps = VideoCompressor.targetBitrate(
            targetBytes: 48_000_000,
            durationSeconds: 120.0,
            audioBitrate: 128_000,
            outputHeight: 1080
        )
        XCTAssertGreaterThan(bps, 2_500_000)
        XCTAssertLessThan(bps, 3_500_000)

        let floorBps = VideoCompressor.targetBitrate(
            targetBytes: 1_000_000,
            durationSeconds: 600.0,
            audioBitrate: 128_000,
            outputHeight: 1080
        )
        XCTAssertEqual(floorBps, 850_000)
    }

    func testMakeVideoSampleBufferWrapsPixelBufferZeroCopy() {
        var pb: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            128,
            128,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
            &pb
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        guard let pixelBuffer = pb else {
            return XCTFail("Expected CVPixelBuffer")
        }

        let pts = CMTime(seconds: 2.5, preferredTimescale: 600)
        let sb = MediaGeometryUtils.makeVideoSampleBuffer(pixelBuffer: pixelBuffer, pts: pts)
        XCTAssertNotNil(sb)
        XCTAssertEqual(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb!)), 2.5, accuracy: 0.0001)
    }

    func testRecordingSettingsCodableRoundTrip() throws {
        var settings = RecordingSettings()
        settings.captureSourceType = .area
        settings.selectedArea = CodableRect(CGRect(x: 10, y: 20, width: 1280, height: 720))
        settings.audioTrackLayout = .separateTracks
        settings.autoCompressMode = .fitUnderLimit
        settings.autoCompressTargetMB = 48
        settings.cameraPreviewEnabled = true
        settings.selectedCameraUID = "cam-1"
        settings.mirrorCameraPreview = false
        settings.showFloatingCameraWindow = true
        settings.includeCameraInRecording = false

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(RecordingSettings.self, from: data)
        XCTAssertEqual(decoded, settings)
    }

    func testLegacySettingsJSONDecodesWithoutLosingPreferences() throws {
        let legacyJSON = """
        {
          "captureSourceType": "window",
          "autoCompressTargetMB": 25,
          "autoCompressMode": "fitUnderLimit"
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(RecordingSettings.self, from: legacyJSON)
        XCTAssertEqual(decoded.captureSourceType, .window)
        XCTAssertEqual(decoded.autoCompressMode, .fitUnderLimit)
        XCTAssertEqual(decoded.autoCompressTargetMB, 25)
        XCTAssertFalse(decoded.cameraPreviewEnabled)
        XCTAssertTrue(decoded.mirrorCameraPreview)
        XCTAssertFalse(decoded.showFloatingCameraWindow)
        XCTAssertTrue(decoded.includeCameraInRecording)
    }
}
