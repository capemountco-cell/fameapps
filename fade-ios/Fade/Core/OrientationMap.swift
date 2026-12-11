import Foundation

/// Maps normalised points (top-left origin, 0...1) between a raw camera buffer
/// and the same buffer displayed with an EXIF orientation (1...8), matching
/// CGImagePropertyOrientation / CIImage.oriented semantics.
public enum OrientationMap {
    /// Raw buffer point for a point in the oriented (displayed) image.
    public static func rawPoint(fromOriented p: Point2, exif: Int) -> Point2 {
        let x = p.x, y = p.y
        switch exif {
        case 2: return Point2(1 - x, y)          // upMirrored
        case 3: return Point2(1 - x, 1 - y)      // down
        case 4: return Point2(x, 1 - y)          // downMirrored
        case 5: return Point2(y, x)              // leftMirrored
        case 6: return Point2(y, 1 - x)          // right
        case 7: return Point2(1 - y, 1 - x)      // rightMirrored
        case 8: return Point2(1 - y, x)          // left
        default: return p                        // up
        }
    }

    /// Oriented (displayed) point for a raw buffer point.
    public static func orientedPoint(fromRaw r: Point2, exif: Int) -> Point2 {
        let x = r.x, y = r.y
        switch exif {
        case 2: return Point2(1 - x, y)
        case 3: return Point2(1 - x, 1 - y)
        case 4: return Point2(x, 1 - y)
        case 5: return Point2(y, x)
        case 6: return Point2(1 - y, x)
        case 7: return Point2(1 - y, 1 - x)
        case 8: return Point2(y, 1 - x)
        default: return r
        }
    }

    /// Whether the orientation swaps width and height.
    public static func swapsAxes(_ exif: Int) -> Bool { (5...8).contains(exif) }

    /// Maps a normalised point in an image of `imageSize` displayed with
    /// aspect-fill in a view of `viewSize` to view coordinates.
    public static func aspectFill(_ p: Point2, imageWidth: Double, imageHeight: Double,
                                  viewWidth: Double, viewHeight: Double) -> Point2 {
        let scale = max(viewWidth / imageWidth, viewHeight / imageHeight)
        let w = imageWidth * scale, h = imageHeight * scale
        let ox = (viewWidth - w) / 2, oy = (viewHeight - h) / 2
        return Point2(ox + p.x * w, oy + p.y * h)
    }
}
