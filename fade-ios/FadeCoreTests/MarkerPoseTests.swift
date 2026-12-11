import XCTest
@testable import FadeCore

final class MarkerPoseTests: XCTestCase {
    let k = CameraIntrinsics(fx: 1100, fy: 1100, cx: 640, cy: 360, width: 1280, height: 720)

    func project(_ pose: Pose, size: Double) -> [Point2] {
        MarkerPose.corners(size: size).map { c in k.project(pose.apply(Vec3(c.x, c.y, 0)))! }
    }

    func testRecoversKnownPose() throws {
        let truth = Pose(rotation: Mat3.rotationY(0.35) * Mat3.rotationX(-0.2) * Mat3.rotationZ(0.1),
                         translation: Vec3(0.05, -0.03, 0.55))
        let est = try XCTUnwrap(MarkerPose.pose(imageCorners: project(truth, size: 0.03), size: 0.03, intrinsics: k))
        XCTAssertLessThan(est.translation.distance(to: truth.translation), 0.001)
        XCTAssertLessThan(Mat3.angleBetween(est.rotation, truth.rotation) * 180 / .pi, 0.5)
    }

    func testDepthScalesWithMarkerSize() throws {
        let truth = Pose(rotation: .identity, translation: Vec3(0, 0, 0.5))
        let corners = project(truth, size: 0.03)
        let wrong = try XCTUnwrap(MarkerPose.pose(imageCorners: corners, size: 0.06, intrinsics: k))
        XCTAssertEqual(wrong.translation.z, 1.0, accuracy: 0.01, "a marker assumed twice as big appears twice as far")
    }

    func testDegenerateCornersReturnNil() {
        let p = Point2(100, 100)
        XCTAssertNil(MarkerPose.pose(imageCorners: [p, p, p, p], size: 0.03, intrinsics: k))
        XCTAssertNil(MarkerPose.pose(imageCorners: [p], size: 0.03, intrinsics: k))
    }

    func testHeadPoseFromHeadbandMarker() throws {
        let head = Pose(rotation: headTurned(toShow: 60).rotation, translation: Vec3(0.02, -0.05, 0.65))
        for id in ["H1", "H2", "H6"] {
            let mh = try XCTUnwrap(HeadbandLayout.markerPoseInHead(id))
            let markerInCam = head * mh
            guard markerInCam.rotation.column(2).dot(markerInCam.translation.normalized) > 0 else { continue }
            let est = try XCTUnwrap(MarkerPose.pose(imageCorners: project(markerInCam, size: 0.03), size: 0.03, intrinsics: k))
            let h = try XCTUnwrap(HeadbandLayout.headPose(fromMarker: id, markerInCamera: est))
            XCTAssertLessThan(h.translation.distance(to: head.translation), 0.004, id)
            XCTAssertLessThan(Mat3.angleBetween(h.rotation, head.rotation) * 180 / .pi, 1.0, id)
        }
    }

    func testHeadbandMarkersFaceOutward() throws {
        for m in HeadbandLayout.markers {
            let p = try XCTUnwrap(HeadbandLayout.markerPoseInHead(m.id))
            XCTAssertEqual(p.rotation.determinant, 1, accuracy: 1e-9)
            // Z of the marker frame points into the head.
            XCTAssertLessThan(p.rotation.column(2).dot(p.translation), 0)
        }
    }

    func testClipperTagMapsIntoHeadCoordinates() throws {
        let head = headTurned(toShow: 180)
        let tagInHead = headPoint(az: 180, el: 0, r: 0.11)
        let tagInCam = head.apply(tagInHead)
        let back = head.inverse.apply(tagInCam)
        XCTAssertLessThan(back.distance(to: tagInHead), 1e-9)
        XCTAssertEqual(HeadModel.zone(for: back), .back)
    }

    func testAverageOfPoses() throws {
        let a = Pose(rotation: Mat3.rotationY(0.1), translation: Vec3(0, 0, 0.5))
        let b = Pose(rotation: Mat3.rotationY(0.3), translation: Vec3(0, 0, 0.7))
        let m = try XCTUnwrap(HeadbandLayout.average([a, b]))
        XCTAssertEqual(m.translation.z, 0.6, accuracy: 1e-9)
        XCTAssertEqual(Mat3.angleBetween(m.rotation, Mat3.rotationY(0.2)), 0, accuracy: 1e-3)
    }

    func testPayloadParsing() {
        XCTAssertEqual(HeadbandLayout.markerID(fromPayload: "FADE:H3"), "H3")
        XCTAssertEqual(HeadbandLayout.markerID(fromPayload: "FADE:C"), "C")
        XCTAssertNil(HeadbandLayout.markerID(fromPayload: "FADE:H9"))
        XCTAssertNil(HeadbandLayout.markerID(fromPayload: "https://example.com"))
    }
}
