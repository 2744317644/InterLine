import XCTest
@testable import InterLine

/// 导入失败明细：解析失败要能区分截断、非 ZIP 容器、ZIP64 与图片缺失，并带技术明细。
final class EPUBImportDiagnosticsTests: XCTestCase {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func extractError(from file: URL, cache: URL) -> Error {
        do {
            _ = try EPUBImageExtractor.extractImages(from: file, cacheDirectory: cache)
            XCTFail("应当抛出解析错误")
        } catch {
            return error
        }
        return CocoaError(.fileReadUnknown)
    }

    func testTruncatedArchiveReportsMissingEndRecord() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.epub")
        try EPUBFixture.write(at: source, deflate: false)
        let data = try Data(contentsOf: source)
        let truncated = root.appendingPathComponent("truncated.epub")
        try data.prefix(data.count - 30).write(to: truncated)
        let error = extractError(from: truncated, cache: root.appendingPathComponent("cache", isDirectory: true))
        XCTAssertTrue(ImportDiagnostics.reason(for: error).contains("结尾记录"))
        XCTAssertTrue(ImportDiagnostics.detail(for: error)?.contains("文件大小") == true)
    }

    func testNonZipContainerReportsDetectedFormat() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("rar.epub")
        var data = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00])
        data.append(Data(repeating: 0x41, count: 4096))
        try data.write(to: file)
        let error = extractError(from: file, cache: root.appendingPathComponent("cache", isDirectory: true))
        XCTAssertTrue(ImportDiagnostics.reason(for: error).contains("RAR"))
        XCTAssertTrue(ImportDiagnostics.detail(for: error)?.contains("52 61 72 21") == true)
    }

    func testZip64SentinelIsReported() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.epub")
        try EPUBFixture.write(at: source, deflate: false)
        var data = try Data(contentsOf: source)
        let eocd = data.count - 22
        data[eocd + 10] = 0xFF
        data[eocd + 11] = 0xFF
        let file = root.appendingPathComponent("zip64.epub")
        try data.write(to: file)
        let error = extractError(from: file, cache: root.appendingPathComponent("cache", isDirectory: true))
        XCTAssertTrue(ImportDiagnostics.reason(for: error).contains("ZIP64"))
    }

    func testArchiveWithoutImagesReportsEntryCount() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("text.epub")
        try EPUBFixture.writeArchive([
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(#"<?xml version="1.0"?><container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#.utf8)),
            ("OPS/book.opf", Data(#"<package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata/><manifest><item id="c" href="chapter.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c"/></spine></package>"#.utf8)),
            ("OPS/chapter.xhtml", Data("<html><body><p>文字</p></body></html>".utf8))
        ], at: file, deflate: false)
        let error = extractError(from: file, cache: root.appendingPathComponent("cache", isDirectory: true))
        XCTAssertTrue(ImportDiagnostics.reason(for: error).contains("未在 EPUB 文件中找到漫画图片"))
        XCTAssertTrue(ImportDiagnostics.detail(for: error)?.contains("4 个条目") == true)
    }

    func testImageEntryWithNonImageBytesReportsUnreadable() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("broken.epub")
        try EPUBFixture.writeArchive([
            ("mimetype", Data("application/epub+zip".utf8)),
            ("OPS/A.png", Data("not an image".utf8))
        ], at: file, deflate: false)
        let error = extractError(from: file, cache: root.appendingPathComponent("cache", isDirectory: true))
        XCTAssertTrue(ImportDiagnostics.reason(for: error).contains("全部无法解码"))
        XCTAssertTrue(ImportDiagnostics.detail(for: error)?.contains("OPS/A.png") == true)
    }

    func testValidFixtureStillExtractsEveryPage() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("comic.epub")
        try EPUBFixture.write(at: file, deflate: false)
        let result = try EPUBImageExtractor.extractImages(
            from: file,
            cacheDirectory: root.appendingPathComponent("cache", isDirectory: true)
        )
        XCTAssertEqual(result.pages.count, 3)
    }
}
