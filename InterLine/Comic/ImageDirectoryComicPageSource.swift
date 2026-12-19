import ImageIO
import UIKit

/// 从缓存目录按文件名顺序读取解包后的漫画图片（MOBI / EPUB 图片包）。
final class ImageDirectoryComicPageSource: ComicPageSource {
    let pageCount: Int
    private let fileURLs: [URL]
    private let cache = NSCache<NSNumber, UIImage>()
    private let sizeCache = NSCache<NSNumber, NSValue>()
    private let loadQueue = DispatchQueue(label: "com.interline.comic.images", qos: .userInitiated, attributes: .concurrent)

    init(directory: URL) {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp"]
        fileURLs = urls
            .filter { imageExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        pageCount = fileURLs.count
        cache.countLimit = 12
        sizeCache.countLimit = 512
    }

    func cachedImage(at index: Int) -> UIImage? {
        guard index >= 0, index < fileURLs.count else { return nil }
        return cache.object(forKey: NSNumber(value: index))
    }

    func pageSize(at index: Int) -> CGSize {
        guard index >= 0, index < fileURLs.count else { return CGSize(width: 2, height: 3) }
        let key = NSNumber(value: index)
        if let cached = sizeCache.object(forKey: key)?.cgSizeValue { return cached }
        let size = Self.readPixelSize(url: fileURLs[index]) ?? CGSize(width: 2, height: 3)
        sizeCache.setObject(NSValue(cgSize: size), forKey: key)
        return size
    }

    func image(at index: Int, targetSize: CGSize) async -> UIImage? {
        guard index >= 0, index < fileURLs.count else { return nil }
        let key = NSNumber(value: index)
        if let cached = cache.object(forKey: key) { return cached }
        let url = fileURLs[index]
        let image: UIImage? = await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
            loadQueue.async {
                let raw = UIImage(contentsOfFile: url.path)
                let loaded = raw?.preparingForDisplay() ?? raw
                continuation.resume(returning: loaded)
            }
        }
        if let image {
            cache.setObject(image, forKey: key)
        }
        return image
    }

    func prefetch(indices: [Int], targetSize: CGSize) {
        for index in indices where index >= 0 && index < pageCount {
            let key = NSNumber(value: index)
            if cache.object(forKey: key) != nil { continue }
            let url = fileURLs[index]
            loadQueue.async { [weak self] in
                guard let self else { return }
                if self.cache.object(forKey: key) != nil { return }
                let raw = UIImage(contentsOfFile: url.path)
                let loaded = raw?.preparingForDisplay() ?? raw
                if let loaded {
                    self.cache.setObject(loaded, forKey: key)
                }
            }
        }
    }

    private static func readPixelSize(url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if orientation >= 5 && orientation <= 8 {
            return CGSize(width: height, height: width)
        }
        return CGSize(width: width, height: height)
    }
}
