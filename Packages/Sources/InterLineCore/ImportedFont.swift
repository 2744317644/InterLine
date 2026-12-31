import CoreText
import Foundation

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
        if let url { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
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
        try? FileManager.default.removeItem(at: url)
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
