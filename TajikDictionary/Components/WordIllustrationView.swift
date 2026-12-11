import SwiftUI

/// Renders a curated offline WebP illustration inside a soft cream frame matching the artwork ground.
struct WordIllustrationView: View {
    let imageKey: String
    var size: CGFloat = 88
    var cornerRadius: CGFloat = 16

    private static let creamBackdrop = Color(red: 0.988, green: 0.969, blue: 0.918) // #FCF7EA

    var body: some View {
        if let uiImage = WordImageCatalog.shared.image(forKey: imageKey) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .background(Self.creamBackdrop)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(AppTheme.border.opacity(0.6), lineWidth: 1)
                )
        }
    }
}
