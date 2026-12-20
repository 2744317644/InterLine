import CoreText
import Foundation
import ReadiumNavigator
import ReadiumShared

struct ImportedFont: Codable, Equatable {
    let file: String
    let name: String

    private static var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("ReaderFonts", isDirectory: true)
    }

    var url: URL? {
        guard (file as NSString).lastPathComponent == file,
              ["ttf", "otf"].contains((file as NSString).pathExtension.lowercased()) else { return nil }
        let location = Self.directory.appendingPathComponent(file)
        return FileManager.default.fileExists(atPath: location.path) ? location : nil
    }

    static func install(_ source: URL) async throws -> ImportedFont {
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

    func registerPreview() {
        if let url { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
    }

    static func installed() -> [ImportedFont] {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return urls
            .filter { ["ttf", "otf"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { url in
                ImportedFont(file: url.lastPathComponent, name: fontName(at: url) ?? url.deletingPathExtension().lastPathComponent)
            }
    }

    func delete() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func fontName(at url: URL) -> String? {
        guard let provider = CGDataProvider(url: url as CFURL), let font = CGFont(provider) else { return nil }
        return font.postScriptName as String?
    }
}

extension ReaderSettings {
    var fontDeclarations: [AnyHTMLFontFamilyDeclaration] {
        guard let url = importedFont?.url, let file = FileURL(url: url) else { return [] }
        return [CSSFontFamilyDeclaration(fontFamily: "InterLineLocal", alternates: [.serif],
                                          fontFaces: [CSSFontFace(file: file)]).eraseToAnyHTMLFontFamilyDeclaration()]
    }
}
