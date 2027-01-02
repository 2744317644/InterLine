import CoreText
import Foundation
import SwiftData

public struct ImportedFont: Codable, Equatable {
    public let file: String
    public let name: String

    public static var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("ReaderFonts", isDirectory: true)
    }

    public var url: URL? {
        guard (file as NSString).lastPathComponent == file,
              ["ttf", "otf"].contains((file as NSString).pathExtension.lowercased()) else { return nil }
        let location = Self.directory.appendingPathComponent(file)
        return FileManager.default.fileExists(atPath: location.path) ? location : nil
    }

    public static func install(_ source: URL) async throws -> ImportedFont {
        let local = try await BookStorage.stageImport(source)
        defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
        let ext = source.pathExtension.lowercased()
        guard ["ttf", "otf"].contains(ext), let provider = CGDataProvider(url: local as CFURL),
              let font = CGFont(provider), let name = font.postScriptName else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let hash = try await BookStorage.sha256(of: local)
        let file = hash + "." + ext
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent(file)
        if !FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.moveItem(at: local, to: target)
        }
        return ImportedFont(file: file, name: name as String)
    }

    public func registerPreview() {
        guard let url else { return }
        Self.registerIfNeeded(url)
    }

    /// CR-409：进程内幂等注册表——同一字体文件只向 CoreText 注册一次。
    private static let registryLock = NSLock()
    private static var registeredURLs: Set<String> = []

    private static func registerIfNeeded(_ url: URL) {
        let key = url.standardizedFileURL.path
        registryLock.lock()
        if registeredURLs.contains(key) {
            registryLock.unlock()
            return
        }
        var error: Unmanaged<CFError>?
        let didRegister = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
        if didRegister || (error?.takeRetainedValue()).map({ CFErrorGetCode($0) == 105 }) == true {
            // 105 = kCTFontManagerErrorAlreadyRegistered
            registeredURLs.insert(key)
        } else {
            _ = error?.takeRetainedValue()
        }
        registryLock.unlock()
    }

    /// 启动或恢复后统一注册已导入字体，避免散落在 View 的 body 中反复调用。
    public static func registerAllInstalled() {
        for font in installed() {
            if let url = font.url { registerIfNeeded(url) }
        }
    }

    public static func installed() -> [ImportedFont] {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return urls
            .filter { ["ttf", "otf"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { url in
                ImportedFont(file: url.lastPathComponent, name: fontName(at: url) ?? url.deletingPathExtension().lastPathComponent)
            }
    }

    public func delete() {
        guard let url else { return }
        CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
        Self.registryLock.lock()
        Self.registeredURLs.remove(url.standardizedFileURL.path)
        Self.registryLock.unlock()
        try? FileManager.default.removeItem(at: url)
    }

    /// CR-409：删除字体文件后，清洗全库书籍独立阅读样式中的失效引用。
    /// 只移除 `importedFont` 字段，其余阅读偏好保持不变；引用不存在或已不是该字体时跳过。
    @MainActor
    public static func removeReferences(to font: ImportedFont, in context: ModelContext) {
        let descriptor = FetchDescriptor<Book>()
        guard let books = try? context.fetch(descriptor) else { return }
        var changed = false
        for book in books {
            guard let data = book.readingPreferences,
                  var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let reference = object[ReadingPreferencesContract.importedFontKey] as? [String: Any],
                  (reference[ReadingPreferencesContract.importedFontFileKey] as? String) == font.file else { continue }
            object.removeValue(forKey: ReadingPreferencesContract.importedFontKey)
            if let updated = try? JSONSerialization.data(withJSONObject: object) {
                book.readingPreferences = updated
                changed = true
            }
        }
        if changed { try? context.save() }
    }

    private static func fontName(at url: URL) -> String? {
        guard let provider = CGDataProvider(url: url as CFURL), let font = CGFont(provider) else { return nil }
        return font.postScriptName as String?
    }

    public init(
        file: String,
        name: String
    ) {
        self.file = file
        self.name = name
    }
}

/// 跨模块共享的 `Book.readingPreferences` JSON 字段契约：
/// `EpubFeature.ReaderSettings` 的 `Codable` 编码必须与以下键名保持一致，避免跨模块清理引用时静默失效。
public enum ReadingPreferencesContract {
    public static let importedFontKey = "importedFont"
    public static let importedFontFileKey = "file"
}
