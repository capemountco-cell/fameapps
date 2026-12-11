import FadeCore
import PDFKit
import SwiftUI

struct MarkerSheetView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var url: URL?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                if let url {
                    PDFPreview(url: url)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous).stroke(Theme.stroke))
                    ShareLink(item: url, preview: SharePreview("FADE marker sheet", image: Image(systemName: "qrcode"))) {
                        Label("Share or print PDF", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.fadePrimary)
                    Text("Print at 100%. Headband markers \(Int(app.settings.headbandMarkerMM)) mm, clipper tag \(Int(app.settings.clipperTagMM)) mm.")
                        .font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                } else if let error {
                    Text(error).foregroundStyle(Theme.danger)
                } else {
                    ProgressView().frame(maxHeight: .infinity)
                }
            }
            .padding(Theme.gutter)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Marker sheet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.frame(minWidth: 44, minHeight: 44) } }
        }
        .task {
            do { url = try MarkerSheet.writeTemporaryPDF(headbandMM: app.settings.headbandMarkerMM, clipperMM: app.settings.clipperTagMM) }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct PDFPreview: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.backgroundColor = UIColor(Theme.surface)
        v.document = PDFDocument(url: url)
        return v
    }
    func updateUIView(_ uiView: PDFView, context: Context) {}
}
