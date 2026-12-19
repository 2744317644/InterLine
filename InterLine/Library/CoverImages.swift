import SwiftUI
import ImageIO

enum CoverImages {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 40 * 1024 * 1024
        return cache
    }()

    static func load(_ hash: String, pixels: Int) async -> UIImage? {
        let key = "\(hash)-\(pixels)" as NSString
        if let existing = cache.object(forKey: key) { return existing }
        guard !Task.isCancelled, let image = thumbnail(url: BookStorage.coverURL(forHash: hash), pixels: pixels)
        else { return nil }
        cache.setObject(image, forKey: key, cost: pixels * pixels * 4)
        return image
    }

    static func invalidate() { cache.removeAllObjects() }

    static func thumbnail(data: Data) -> UIImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { thumbnail(source: $0, pixels: 900) }
    }

    static func thumbnail(url: URL, pixels: Int) -> UIImage? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { thumbnail(source: $0, pixels: pixels) }
    }

    private static func thumbnail(source: CGImageSource, pixels: Int) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: pixels]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

struct ShelfCover: View {
    let book: Book
    let width: CGFloat
    let icon: String
    @Environment(\.displayScale) private var scale
    @State private var loaded: (key: String, image: UIImage)?

    var body: some View {
        let hash = book.fileHash
        let pixels = Int((width * 1.45 * scale).rounded(.up))
        let key = "\(hash)-\(pixels)-\(book.hasCover)"
        ZStack {
            if let loaded, loaded.key == key {
                Image(uiImage: loaded.image).resizable().scaledToFill()
            } else {
                Rectangle().fill(Color(.secondarySystemBackground))
                VStack(spacing: 8) {
                    Image(systemName: icon).font(.title).foregroundStyle(.secondary)
                    Text(book.title).font(.caption2).multilineTextAlignment(.center).lineLimit(4)
                }.padding(.horizontal, 6)
            }
        }
        .task(id: key) {
            guard book.hasCover, let image = await CoverImages.load(hash, pixels: pixels), !Task.isCancelled else { return }
            loaded = (key, image)
        }
    }
}
