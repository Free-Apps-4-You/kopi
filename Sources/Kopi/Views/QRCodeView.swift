import SwiftUI
import KopiCore

/// The text of a card as a QR code.
struct QRCodeState: Identifiable {
    let id = UUID()
    let text: String
    let image: CGImage
}

struct QRCodeView: View {
    let code: QRCodeState
    let copy: () -> Void
    let close: () -> Void

    var body: some View {
        SheetFrame(width: 300, close: close) {
            VStack(spacing: 12) {
                PreviewCloseBar(close: close)
                Image(decorative: code.image, scale: 1)
                    .resizable().interpolation(.none).aspectRatio(contentMode: .fit)
                    .frame(width: 220, height: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityElement()
                    .accessibilityLabel("QR code of \(code.text)")
                Text(code.text)
                    .font(.system(size: 11)).foregroundStyle(KopiTheme.secondaryText)
                    .lineLimit(3).truncationMode(.middle).multilineTextAlignment(.center)
                    .textSelection(.enabled)
                Button { copy() } label: { Label("Copy Image", systemImage: "doc.on.doc") }.buttonStyle(KopiActionButtonStyle())
            }
        }
    }
}
