import CoreImage
import CoreImage.CIFilterBuiltins
import FadeCore
import UIKit

/// Builds the printable marker sheet: six headband QR markers and one clipper
/// tag, at exact physical sizes, as a US Letter PDF that also fits A4.
enum MarkerSheet {
    static let pointsPerMM: CGFloat = 72 / 25.4

    /// QR code as a CGImage with one pixel per module and no quiet zone.
    static func qrModules(_ payload: String) -> CGImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(payload.utf8)
        f.correctionLevel = "H"
        guard let out = f.outputImage else { return nil }
        let ctx = CIContext()
        guard let full = ctx.createCGImage(out, from: out.extent) else { return nil }
        // Crop the generator's margin so the drawn square is exactly the symbol.
        let w = full.width, h = full.height
        guard let data = full.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return full }
        let bpr = full.bytesPerRow, bpp = full.bitsPerPixel / 8
        var minX = w, minY = h, maxX = 0, maxY = 0
        for y in 0..<h {
            for x in 0..<w where ptr[y * bpr + x * bpp] < 128 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return full }
        return full.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
    }

    static func makePDF(headbandMM: Double, clipperMM: Double) -> Data {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: page, format: {
            let f = UIGraphicsPDFRendererFormat()
            f.documentInfo = [kCGPDFContextTitle as String: "FADE marker sheet", kCGPDFContextCreator as String: "FADE"]
            return f
        }())
        return renderer.pdfData { ctx in
            ctx.beginPage()
            let cg = ctx.cgContext
            let margin: CGFloat = 36
            let ink = UIColor.black
            func text(_ s: String, _ rect: CGRect, size: CGFloat, weight: UIFont.Weight = .regular, align: NSTextAlignment = .left, color: UIColor = .black) {
                let p = NSMutableParagraphStyle()
                p.alignment = align
                (s as NSString).draw(in: rect, withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: weight),
                                                                .foregroundColor: color, .paragraphStyle: p])
            }

            text("FADE  ·  Marker sheet", CGRect(x: margin, y: 30, width: 400, height: 24), size: 18, weight: .bold)
            text("Print at 100% (\"Actual size\", no scaling). Cut along the dashed lines. Attach H1–H6 to an elastic headband in order, "
                 + "worn level just above the eyebrows and ears. Tape the C tag flat on the side of the clipper facing the camera.",
                 CGRect(x: margin, y: 56, width: page.width - margin * 2, height: 44), size: 10)

            // Scale check bar.
            let bar = 50 * pointsPerMM
            cg.setFillColor(ink.cgColor)
            cg.fill(CGRect(x: margin, y: 104, width: bar, height: 6))
            text("This bar must measure exactly 50 mm. If not, set the marker size in Settings to what you measure.",
                 CGRect(x: margin + bar + 10, y: 99, width: page.width - margin * 2 - bar - 10, height: 28), size: 9, color: .darkGray)

            let side = CGFloat(headbandMM) * pointsPerMM
            let quiet: CGFloat = 8 * pointsPerMM
            let cellW = (page.width - margin * 2) / 3
            let cellH: CGFloat = side + quiet * 2 + 40
            let top: CGFloat = 140

            for (i, m) in HeadbandLayout.markers.enumerated() {
                let col = CGFloat(i % 3), row = CGFloat(i / 3)
                let cx = margin + cellW * col + cellW / 2
                let y0 = top + row * (cellH + 12)
                let box = CGRect(x: cx - side / 2 - quiet, y: y0, width: side + quiet * 2, height: side + quiet * 2 + 34)
                drawCutBox(cg, box)
                if let qr = qrModules(HeadbandLayout.payload(for: m.id)) {
                    drawQR(cg, qr, in: CGRect(x: cx - side / 2, y: y0 + quiet, width: side, height: side))
                }
                text("\(m.id)", CGRect(x: box.minX, y: box.maxY - 32, width: box.width, height: 16), size: 13, weight: .bold, align: .center)
                text(m.label, CGRect(x: box.minX + 2, y: box.maxY - 17, width: box.width - 4, height: 14), size: 7.5, align: .center, color: .darkGray)
            }

            // Clipper tag.
            let cs = CGFloat(clipperMM) * pointsPerMM
            let cy0 = top + 2 * (cellH + 12) + 10
            let cbox = CGRect(x: margin, y: cy0, width: cs + quiet * 2, height: cs + quiet * 2 + 22)
            drawCutBox(cg, cbox)
            if let qr = qrModules(HeadbandLayout.payload(for: HeadbandLayout.clipperTagID)) {
                drawQR(cg, qr, in: CGRect(x: cbox.minX + quiet, y: cy0 + quiet, width: cs, height: cs))
            }
            text("C · clipper tag", CGRect(x: cbox.minX, y: cbox.maxY - 18, width: cbox.width, height: 14), size: 10, weight: .bold, align: .center)

            let notes = """
            Headband layout (looking down from above, face at the top):
               H1 centre of the forehead · H2 above the left temple · H6 above the right temple
               H3 behind the left ear · H5 behind the right ear · H4 centre of the back
            Space them evenly (about every 60°). "Left" means the client's left.

            Tips: matte paper prints read best. Keep the C tag flat and facing the camera while you cut.
            Light the client's head evenly; avoid a bright window behind them.
            Privacy: FADE never records or uploads video. Tracking happens on this device only.
            """
            text(notes, CGRect(x: cbox.maxX + 20, y: cy0, width: page.width - cbox.maxX - 20 - margin, height: 200), size: 9.5)
            text("Headband markers \(Int(headbandMM)) mm · clipper tag \(Int(clipperMM)) mm",
                 CGRect(x: margin, y: page.height - 30, width: page.width - margin * 2, height: 14), size: 8, align: .right, color: .gray)
        }
    }

    private static func drawQR(_ cg: CGContext, _ qr: CGImage, in rect: CGRect) {
        cg.saveGState()
        cg.interpolationQuality = .none
        // UIKit PDF context is flipped; draw the image upright.
        cg.translateBy(x: rect.minX, y: rect.maxY)
        cg.scaleBy(x: 1, y: -1)
        cg.draw(qr, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        cg.restoreGState()
    }

    private static func drawCutBox(_ cg: CGContext, _ r: CGRect) {
        cg.saveGState()
        cg.setStrokeColor(UIColor.gray.cgColor)
        cg.setLineWidth(0.6)
        cg.setLineDash(phase: 0, lengths: [4, 3])
        cg.stroke(r)
        cg.restoreGState()
    }

    /// Writes the PDF to a temporary file for the share sheet.
    static func writeTemporaryPDF(headbandMM: Double, clipperMM: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("FADE-marker-sheet.pdf")
        try makePDF(headbandMM: headbandMM, clipperMM: clipperMM).write(to: url, options: .atomic)
        return url
    }
}
