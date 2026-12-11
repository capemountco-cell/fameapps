import Foundation

/// Minimal 3D math used by the tracking core. Kept free of simd so the core
/// logic compiles and is unit-tested on any platform.
public struct Vec3: Equatable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double

    public init(_ x: Double, _ y: Double, _ z: Double) {
        self.x = x; self.y = y; self.z = z
    }

    public static let zero = Vec3(0, 0, 0)

    public static func + (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x + b.x, a.y + b.y, a.z + b.z) }
    public static func - (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x - b.x, a.y - b.y, a.z - b.z) }
    public static func * (a: Vec3, s: Double) -> Vec3 { Vec3(a.x * s, a.y * s, a.z * s) }
    public static func * (s: Double, a: Vec3) -> Vec3 { a * s }
    public static func / (a: Vec3, s: Double) -> Vec3 { Vec3(a.x / s, a.y / s, a.z / s) }
    public static prefix func - (a: Vec3) -> Vec3 { Vec3(-a.x, -a.y, -a.z) }

    public func dot(_ b: Vec3) -> Double { x * b.x + y * b.y + z * b.z }
    public func cross(_ b: Vec3) -> Vec3 {
        Vec3(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x)
    }
    public var length: Double { sqrt(dot(self)) }
    public var normalized: Vec3 {
        let l = length
        return l > 1e-12 ? self / l : self
    }
    public func distance(to b: Vec3) -> Double { (self - b).length }
}

/// Row-major 3x3 matrix.
public struct Mat3: Equatable, Codable, Sendable {
    public var m: [Double] // 9 values, row-major

    public init(_ m: [Double]) {
        precondition(m.count == 9)
        self.m = m
    }

    /// Builds a matrix whose columns are the given vectors.
    public init(columns c0: Vec3, _ c1: Vec3, _ c2: Vec3) {
        m = [c0.x, c1.x, c2.x,
             c0.y, c1.y, c2.y,
             c0.z, c1.z, c2.z]
    }

    public static let identity = Mat3([1, 0, 0, 0, 1, 0, 0, 0, 1])

    public subscript(r: Int, c: Int) -> Double {
        get { m[r * 3 + c] }
        set { m[r * 3 + c] = newValue }
    }

    public func column(_ c: Int) -> Vec3 { Vec3(self[0, c], self[1, c], self[2, c]) }

    public var transposed: Mat3 {
        Mat3([m[0], m[3], m[6], m[1], m[4], m[7], m[2], m[5], m[8]])
    }

    public static func * (a: Mat3, v: Vec3) -> Vec3 {
        Vec3(a.m[0] * v.x + a.m[1] * v.y + a.m[2] * v.z,
             a.m[3] * v.x + a.m[4] * v.y + a.m[5] * v.z,
             a.m[6] * v.x + a.m[7] * v.y + a.m[8] * v.z)
    }

    public static func * (a: Mat3, b: Mat3) -> Mat3 {
        var r = [Double](repeating: 0, count: 9)
        for i in 0..<3 {
            for j in 0..<3 {
                var s = 0.0
                for k in 0..<3 { s += a.m[i * 3 + k] * b.m[k * 3 + j] }
                r[i * 3 + j] = s
            }
        }
        return Mat3(r)
    }

    public var determinant: Double {
        m[0] * (m[4] * m[8] - m[5] * m[7])
            - m[1] * (m[3] * m[8] - m[5] * m[6])
            + m[2] * (m[3] * m[7] - m[4] * m[6])
    }

    /// Rotation about the Y axis (radians).
    public static func rotationY(_ a: Double) -> Mat3 {
        Mat3([cos(a), 0, sin(a), 0, 1, 0, -sin(a), 0, cos(a)])
    }
    public static func rotationX(_ a: Double) -> Mat3 {
        Mat3([1, 0, 0, 0, cos(a), -sin(a), 0, sin(a), cos(a)])
    }
    public static func rotationZ(_ a: Double) -> Mat3 {
        Mat3([cos(a), -sin(a), 0, sin(a), cos(a), 0, 0, 0, 1])
    }

    /// Angle (radians) of the relative rotation between two rotation matrices.
    public static func angleBetween(_ a: Mat3, _ b: Mat3) -> Double {
        let r = a.transposed * b
        let trace = r.m[0] + r.m[4] + r.m[8]
        let c = max(-1.0, min(1.0, (trace - 1) / 2))
        return acos(c)
    }

    /// Re-orthonormalises a nearly-rotation matrix (Gram-Schmidt on columns).
    public var orthonormalized: Mat3 {
        let c0 = column(0).normalized
        var c1 = column(1)
        c1 = (c1 - c0 * c0.dot(c1)).normalized
        let c2 = c0.cross(c1)
        return Mat3(columns: c0, c1, c2)
    }
}

/// A rigid transform: p_parent = R * p_child + t.
public struct Pose: Equatable, Codable, Sendable {
    public var rotation: Mat3
    public var translation: Vec3

    public init(rotation: Mat3, translation: Vec3) {
        self.rotation = rotation
        self.translation = translation
    }

    public static let identity = Pose(rotation: .identity, translation: .zero)

    public func apply(_ p: Vec3) -> Vec3 { rotation * p + translation }

    public var inverse: Pose {
        let rt = rotation.transposed
        return Pose(rotation: rt, translation: -(rt * translation))
    }

    public static func * (a: Pose, b: Pose) -> Pose {
        Pose(rotation: a.rotation * b.rotation, translation: a.rotation * b.translation + a.translation)
    }
}

public struct Point2: Equatable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

/// Pinhole camera intrinsics in pixels for a given image size.
public struct CameraIntrinsics: Equatable, Codable, Sendable {
    public var fx: Double
    public var fy: Double
    public var cx: Double
    public var cy: Double
    public var width: Double
    public var height: Double

    public init(fx: Double, fy: Double, cx: Double, cy: Double, width: Double, height: Double) {
        self.fx = fx; self.fy = fy; self.cx = cx; self.cy = cy
        self.width = width; self.height = height
    }

    /// Estimate from a horizontal field of view (degrees), as reported by AVCaptureDevice.Format.
    public static func fromFieldOfView(_ hfovDegrees: Double, width: Double, height: Double) -> CameraIntrinsics {
        let f = (width / 2) / tan(hfovDegrees * .pi / 360)
        return CameraIntrinsics(fx: f, fy: f, cx: width / 2, cy: height / 2, width: width, height: height)
    }

    /// Projects a point in camera coordinates (x right, y down, z forward) to pixels.
    public func project(_ p: Vec3) -> Point2? {
        guard p.z > 1e-6 else { return nil }
        return Point2(fx * p.x / p.z + cx, fy * p.y / p.z + cy)
    }

    /// Back-projects a pixel at a given depth (metres) into camera coordinates.
    public func unproject(_ q: Point2, depth: Double) -> Vec3 {
        Vec3((q.x - cx) / fx * depth, (q.y - cy) / fy * depth, depth)
    }
}
