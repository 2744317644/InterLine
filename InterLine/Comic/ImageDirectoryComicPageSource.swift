import ImageIO
import UIKit

/// 从缓存目录按文件名顺序读取解包后的漫画图片（MOBI / EPUB 图片包）。
/// 按展示尺寸用 ImageIO 下采样解码，显著降低单页解码耗时与内存，滚动更顺滑。
final class ImageDirectoryComicPageSource: ComicPageSource {
    let pageCount: Int
    private let fileURLs: [URL]
    private let cache = NSCache<NSString, UIImage>()
    private let sizeCache = NSCache<NSNumber, NSValue>()
    private let lock = NSLock()
    private var pendingKeys = Set<String>()
    private let loadQueue = DispatchQueue(label: "com.interline.comic.images", qos: .userInitiated, attributes: .concurrent)

    init(directory: URL) {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp"]
        fileURLs = urls
            .filter { imageExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        pageCount = fileURLs.count
        cache.countLimit = 32
        cache.totalCostLimit = 160 * 1024 * 1024
        sizeCache.countLimit = 512
    }

    func pageSize(at index: Int) -> CGSize {
        guard index >= 0, index < fileURLs.count else { return CGSize(width: 2, height: 3) }
        let key = NSNumber(value: index)
        if let cached = sizeCache.object(forKey: key)?.cgSizeValue { return cached }
        let size = Self.readPixelSize(url: fileURLs[index]) ?? CGSize(width: 2, height: 3)
        sizeCache.setObject(NSValue(cgSize: size), forKey: key)
        return size
    }

    func cachedImage(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> UIImage? {
        guard index >= 0, index < fileURLs.count else { return nil }
        return cache.object(forKey: cacheKey(index: index, targetSize: targetSize, options: options))
    }

    func image(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) async -> UIImage? {
        guard index >= 0, index < fileURLs.count else { return nil }
        let key = cacheKey(index: index, targetSize: targetSize, options: options)
        if let cached = cache.object(forKey: key) { return cached }
        let url = fileURLs[index]
        let maxPixel = maxPixelSize(at: index, targetSize: targetSize, quality: options.quality)
        let trim = options.trimWhiteBorders
        return await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
            loadQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                if let cached = self.cache.object(forKey: key) {
                    continuation.resume(returning: cached)
                    return
                }
                let image = Self.decode(url: url, maxPixelSize: maxPixel, trimWhiteBorders: trim)
                if let image {
                    let cost = Self.cacheCost(of: image)
                    self.cache.setObject(image, forKey: key, cost: cost)
                }
                continuation.resume(returning: image)
            }
        }
    }

    func prefetch(indices: [Int], targetSize: CGSize, options: ComicPageRenderOptions) {
        for index in indices where index >= 0 && index < pageCount {
            let key = cacheKey(index: index, targetSize: targetSize, options: options)
            if cache.object(forKey: key) != nil { continue }
            let keyString = key as String
            lock.lock()
            if pendingKeys.contains(keyString) {
                lock.unlock()
                continue
            }
            pendingKeys.insert(keyString)
            lock.unlock()
            let url = fileURLs[index]
            let maxPixel = maxPixelSize(at: index, targetSize: targetSize, quality: options.quality)
            let trim = options.trimWhiteBorders
            loadQueue.async { [weak self] in
                defer {
                    self?.lock.lock()
                    self?.pendingKeys.remove(keyString)
                    self?.lock.unlock()
                }
                guard let self else { return }
                if self.cache.object(forKey: key) != nil { return }
                if let image = Self.decode(url: url, maxPixelSize: maxPixel, trimWhiteBorders: trim) {
                    let cost = Self.cacheCost(of: image)
                    self.cache.setObject(image, forKey: key, cost: cost)
                }
            }
        }
    }

    // MARK: - 下采样解码

    private func cacheKey(index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> NSString {
        let maxPixel = maxPixelSize(at: index, targetSize: targetSize, quality: options.quality)
        return "\(index)-\(maxPixel)-\(options.quality.rawValue)-\(options.trimWhiteBorders ? 1 : 0)" as NSString
    }

    private func maxPixelSize(at index: Int, targetSize: CGSize, quality: ComicImageQuality) -> Int {
        if quality == .high {
            let native = max(pageSize(at: index).width, pageSize(at: index).height)
            guard native.isFinite, native > 0 else { return 2048 }
            return min(max(Int(native.rounded(.up)), 256), 4096)
        }
        let longest = max(targetSize.width, targetSize.height)
        guard longest.isFinite, longest > 0 else { return 1024 }
        return min(max(Int(longest.rounded(.up)), 256), 4096)
    }

    private static func cacheCost(of image: UIImage) -> Int {
        let scale = image.scale
        return Int(image.size.width * scale * image.size.height * scale * 4)
    }

    private static func decode(url: URL, maxPixelSize: Int, trimWhiteBorders: Bool) -> UIImage? {
        guard let image = downsample(url: url, maxPixelSize: maxPixelSize) else { return nil }
        return trimWhiteBorders ? ComicImageTrimmer.trimWhiteBorders(image) : image
    }

    private static func downsample(url: URL, maxPixelSize: Int) -> UIImage? {
        let srcOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, srcOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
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
