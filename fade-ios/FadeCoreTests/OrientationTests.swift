import XCTest
@testable import FadeCore

final class OrientationTests: XCTestCase {
    func testRoundTripAllOrientations() {
        let pts = [Point2(0, 0), Point2(1, 0), Point2(0.25, 0.75), Point2(0.9, 0.1)]
        for exif in 1...8 {
            for p in pts {
                let raw = OrientationMap.rawPoint(fromOriented: p, exif: exif)
                let back = OrientationMap.orientedPoint(fromRaw: raw, exif: exif)
                XCTAssertEqual(back.x, p.x, accuracy: 1e-12, "exif \(exif)")
                XCTAssertEqual(back.y, p.y, accuracy: 1e-12, "exif \(exif)")
            }
        }
    }

    func testRightRotationPutsFirstRowOnTheRight() {
        // EXIF 6: the raw image's top-left corner is shown at the top-right.
        let o = OrientationMap.orientedPoint(fromRaw: Point2(0, 0), exif: 6)
        XCTAssertEqual(o, Point2(1, 0))
        XCTAssertTrue(OrientationMap.swapsAxes(6))
        XCTAssertFalse(OrientationMap.swapsAxes(1))
    }

    func testAspectFill() {
        let p = OrientationMap.aspectFill(Point2(0.5, 0.5), imageWidth: 720, imageHeight: 1280, viewWidth: 390, viewHeight: 844)
        XCTAssertEqual(p.x, 195, accuracy: 1e-9)
        XCTAssertEqual(p.y, 422, accuracy: 1e-9)
        let corner = OrientationMap.aspectFill(Point2(0, 0), imageWidth: 720, imageHeight: 1280, viewWidth: 390, viewHeight: 844)
        XCTAssertLessThanOrEqual(corner.x, 0)
    }
}
