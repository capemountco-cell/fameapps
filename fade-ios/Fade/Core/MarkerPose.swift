import Foundation

/// Planar homography and pose recovery for square fiducial markers (the QR
/// codes on the headband and the clipper tag) of known physical size.
public enum MarkerPose {
    /// Solves H (3x3, h33 = 1) mapping plane points (X, Y) to image points (u, v)
    /// from exactly four correspondences using a direct linear transform.
    public static func homography(plane: [Point2], image: [Point2]) -> Mat3? {
        guard plane.count == 4, image.count == 4 else { return nil }
        var a = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        for i in 0..<4 {
            let X = plane[i].x, Y = plane[i].y, u = image[i].x, v = image[i].y
            a[2 * i] = [X, Y, 1, 0, 0, 0, -u * X, -u * Y, u]
            a[2 * i + 1] = [0, 0, 0, X, Y, 1, -v * X, -v * Y, v]
        }
        guard let h = solve8(a) else { return nil }
        return Mat3([h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], 1])
    }

    /// Gaussian elimination with partial pivoting on an 8x9 augmented matrix.
    static func solve8(_ input: [[Double]]) -> [Double]? {
        var a = input
        let n = 8
        for col in 0..<n {
            var pivot = col
            for r in col..<n where abs(a[r][col]) > abs(a[pivot][col]) { pivot = r }
            if abs(a[pivot][col]) < 1e-12 { return nil }
            if pivot != col { a.swapAt(pivot, col) }
            for r in 0..<n where r != col {
                let f = a[r][col] / a[col][col]
                if f == 0 { continue }
                for c in col...n { a[r][c] -= f * a[col][c] }
            }
        }
        return (0..<n).map { a[$0][n] / a[$0][$0] }
    }

    /// Object-space corners of a square marker of side `size` metres, centred at
    /// the origin, in the order top-left, top-right, bottom-right, bottom-left
    /// (X right, Y down as printed).
    public static func corners(size: Double) -> [Point2] {
        let h = size / 2
        return [Point2(-h, -h), Point2(h, -h), Point2(h, h), Point2(-h, h)]
    }

    /// Recovers the marker pose in camera coordinates (x right, y down, z forward)
    /// from its four image corners (pixels, same order as `corners(size:)`).
    public static func pose(imageCorners: [Point2], size: Double, intrinsics k: CameraIntrinsics) -> Pose? {
        guard let h = homography(plane: corners(size: size), image: imageCorners) else { return nil }
        // A = K^-1 * H
        func kinv(_ v: Vec3) -> Vec3 {
            Vec3((v.x - k.cx * v.z) / k.fx, (v.y - k.cy * v.z) / k.fy, v.z)
        }
        let h1 = kinv(h.column(0)), h2 = kinv(h.column(1)), h3 = kinv(h.column(2))
        let n1 = h1.length, n2 = h2.length
        guard n1 > 1e-12, n2 > 1e-12 else { return nil }
        var lambda = 2 / (n1 + n2)
        if (h3 * lambda).z < 0 { lambda = -lambda }
        let r1 = h1 * lambda, r2 = h2 * lambda
        let r3 = r1.cross(r2)
        let rot = Mat3(columns: r1, r2, r3).orthonormalized
        let t = h3 * lambda
        guard t.z > 0, rot.determinant > 0.5 else { return nil }
        return Pose(rotation: rot, translation: t)
    }
}
