import XCTest
import CoreMedia
import CoreVideo
@testable import MBS

final class PauseTimeMapperTests: XCTestCase {
    func testInitialMapSetsZeroOrigin() {
        let mapper = PauseTimeMapper()
        let start = CMTime(seconds: 100.0, preferredTimescale: 600)
        let first = mapper.mapVideoPTS(start)
        XCTAssertNotNil(first)
        XCTAssertEqual(CMTimeGetSeconds(first!), 0.0, accuracy: 0.0001)

        let plusFive = CMTime(seconds: 105.0, preferredTimescale: 600)
        let mappedFive = mapper.mapVideoPTS(plusFive)
        XCTAssertNotNil(mappedFive)
        XCTAssertEqual(CMTimeGetSeconds(mappedFive!), 5.0, accuracy: 0.0001)
    }

    func testPauseAndResumeSubtractsExactPausedInterval() {
        let mapper = PauseTimeMapper()
        _ = mapper.mapVideoPTS(CMTime(seconds: 10.0, preferredTimescale: 600))
        _ = mapper.mapVideoPTS(CMTime(seconds: 15.0, preferredTimescale: 600))

        mapper.pause(at: CMTime(seconds: 15.0, preferredTimescale: 600))
        XCTAssertTrue(mapper.isPaused)
        XCTAssertNil(mapper.mapVideoPTS(CMTime(seconds: 20.0, preferredTimescale: 600)))

        mapper.resume(at: CMTime(seconds: 25.0, preferredTimescale: 600))
        XCTAssertFalse(mapper.isPaused)

        let afterResume = mapper.mapVideoPTS(CMTime(seconds: 30.0, preferredTimescale: 600))
        XCTAssertNotNil(afterResume)
        // 30s - 10s start - 10s paused = 10s
        XCTAssertEqual(CMTimeGetSeconds(afterResume!), 10.0, accuracy: 0.0001)
        XCTAssertEqual(mapper.currentElapsedSeconds(at: CMTime(seconds: 30.0, preferredTimescale: 600)), 10.0, accuracy: 0.0001)
    }
}
