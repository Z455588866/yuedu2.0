import SwiftUI

/// The surface a page is read on: the reading theme's colour, under the saved background's
/// picture when it wears one. The reader draws it behind its pages and its 载入中…, and so does
/// a book still being readied before there is a reader (`ReaderPreparingView`).
struct ReaderSurfaceBackground: View {
    let theme: ReaderTheme
    /// `GlobalSettings.readerBackgroundImageURL(wearing:)`.
    let imageURL: URL?

    /// This view is rebuilt on every reader state change (page turns, chrome show/hide), and
    /// `UIImage(contentsOfFile:)` re-read the picture from disk each time — tens of MB for a
    /// photo background, on the main thread, mid-turn. Cached by path: a different background
    /// is a different key, so switching themes simply misses once.
    private static let imageCache = ConcurrentCache<UIImage>(countLimit: 3)

    private static func cachedImage(at url: URL) -> UIImage? {
        let key = url.path
        if let hit = imageCache.object(forKey: key) { return hit }
        guard let image = UIImage(contentsOfFile: key) else { return nil }
        imageCache.setObject(image, forKey: key)
        return image
    }

    var body: some View {
        // Keep decorative pixels out of layout measurement. A tall image used
        // as a ZStack child reports its aspect-sized height and pushes reader
        // chrome beyond both viewport edges; an overlay inherits the color's
        // already-constrained reader surface instead.
        theme.backgroundColor
            .overlay {
                if let imageURL, let image = Self.cachedImage(at: imageURL) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

#Preview("Reading surface · 黑色") {
    ReaderSurfaceBackground(theme: .night, imageURL: nil)
}
