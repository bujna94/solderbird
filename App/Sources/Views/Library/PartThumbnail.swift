import PCBCore
import PCBLibrary
import SwiftUI

/// A library part as it looks: its 3D model on black, the colour new boards
/// are. Rendered once it has been on screen for a moment, so scrolling past
/// thousands of parts renders only the ones looked at.
struct PartThumbnail: View {
    let part: LibraryPart
    let library: PartLibrary
    var size: CGFloat = 36

    /// Off for the self-test's many windows, whose checks need the GPU.
    @MainActor static var isEnabled = true

    @Environment(\.displayScale) private var displayScale
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Color(platform: Theme.Board.soldermask(.black))
            if let image {
                Image(decorative: image, scale: displayScale)
                    .resizable()
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: 7))
        .task(id: part.id) {
            guard Self.isEnabled else { return }
            let pixels = Int((size * displayScale).rounded())
            if let cached = PartPreviewRenderer.thumbnails.cachedThumbnail(for: part, pixels: pixels) {
                image = cached
                return
            }
            image = nil
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            image = await PartPreviewRenderer.thumbnails.thumbnail(for: part, library: library, pixels: pixels)
        }
        .accessibilityHidden(true)
    }
}
