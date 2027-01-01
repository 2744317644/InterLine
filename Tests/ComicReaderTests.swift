import PDFKit
import SwiftData
import UIKit
import XCTest
@testable import InterLine
@testable import InterLineCore
@testable import ComicFeature
@testable import EpubFeature

/// 漫画多格式解析（PDF/MOBI/EPUB）、自动裁白边、分页/条漫/目录网格几何与漫画设置测试（对应 InterLine/Comic/）。
@MainActor
final class ComicReaderTests: XCTestCase {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }
    private func isolated(_ work: @MainActor (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await BookStorage.$testRoot.withValue(root) { try await work(root) }
    }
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
    private static func writeSyntheticMOBI(
        at url: URL,
        records imageRecords: [Data],
        coverOffset: Int?,
        thumbOffset: Int?,
        kf8Images: [Data]?
    ) throws {
        // Record 0: 16B PalmDOC + 0x60B MOBI + EXTH
        var exthBody = Data()
        var exthCount: UInt32 = 0
        if let coverOffset {
            exthBody.be32(201); exthBody.be32(12); exthBody.be32(UInt32(coverOffset))
            exthCount += 1
        }
        if let thumbOffset {
            exthBody.be32(202); exthBody.be32(12); exthBody.be32(UInt32(thumbOffset))
            exthCount += 1
        }
        var record0 = Data(repeating: 0, count: 16 + 0x60)
        // MOBI header at offset 16
        record0.replaceSubrange(16..<20, with: Data("MOBI".utf8))
        record0.writeBE32(UInt32(0x60), at: 20)
        record0.writeBE32(UInt32(1), at: 16 + 0x5C) // firstImageIndex = 1
        if exthCount > 0 {
            var exth = Data("EXTH".utf8)
            exth.be32(UInt32(12 + exthBody.count))
            exth.be32(exthCount)
            exth.append(exthBody)
            record0.append(exth)
        }

        var allRecords: [Data] = [record0] + imageRecords
        if let kf8Images {
            allRecords.append(Data("BOUNDARY".utf8))
            var kf8Header = Data(repeating: 0, count: 16 + 0x60)
            kf8Header.replaceSubrange(16..<20, with: Data("MOBI".utf8))
            allRecords.append(kf8Header)
            allRecords.append(contentsOf: kf8Images)
        }

        var pdb = Data(repeating: 0, count: 78 + allRecords.count * 8)
        pdb.replaceSubrange(60..<64, with: Data("BOOK".utf8))
        pdb.replaceSubrange(64..<68, with: Data("MOBI".utf8))
        pdb.writeBE16(UInt16(allRecords.count), at: 76)

        var offset = pdb.count
        for (i, rec) in allRecords.enumerated() {
            pdb.writeBE32(UInt32(offset), at: 78 + i * 8)
            offset += rec.count
        }
        for rec in allRecords {
            pdb.append(rec)
        }
        try pdb.write(to: url)
    }
    // MARK: - 多格式解包、页序与自动裁白边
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
        // writeArchive 会自动补上 mimetype 与 META-INF/container.xml，这里只放需要验证的条目。
        try EPUBFixture.writeArchive([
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
        // writeArchive 会自动补上 mimetype 与 META-INF/container.xml，这里只放需要验证的条目。
        try EPUBFixture.writeArchive([
            ("OPS/A.png", Data("not an image".utf8))
        ], at: file, deflate: false)
        let error = extractError(from: file, cache: root.appendingPathComponent("cache", isDirectory: true))
        XCTAssertTrue(ImportDiagnostics.reason(for: error).contains("全部无法解码"))
        XCTAssertTrue(ImportDiagnostics.detail(for: error)?.contains("OPS/A.png") == true)
    }
    /// CR-506：本地头加密位、本地/中央目录文件名不一致与本地头魔数损坏时，拒绝该条目并在诊断中给出原因。
    func testLocalHeaderEncryptionNameMismatchAndBadSignatureAreReported() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let clean = root.appendingPathComponent("clean.epub")
        try EPUBFixture.writeArchive([
            ("OPS/book.opf", Data(#"<package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata/><manifest><item id="p" href="page.xhtml" media-type="application/xhtml+xml"/><item id="a" href="A.png" media-type="image/png"/></manifest><spine><itemref idref="p"/></spine></package>"#.utf8)),
            ("OPS/page.xhtml", Data(#"<html xmlns="http://www.w3.org/1999/xhtml"><body><img src="A.png"/></body></html>"#.utf8)),
            ("OPS/A.png", EPUBFixture.png)
        ], at: clean, deflate: false)
        let cleanData = try Data(contentsOf: clean)
        let nameRange = try XCTUnwrap(cleanData.range(of: Data("OPS/A.png".utf8)))
        let localHeaderOffset = nameRange.lowerBound - 30
        XCTAssertGreaterThanOrEqual(localHeaderOffset, 0)

        // 1. 本地文件头标志位声称加密：即使内容可解压也必须拒绝。
        var encrypted = cleanData
        encrypted[localHeaderOffset + 6] |= 0x01
        let encryptedFile = root.appendingPathComponent("encrypted.epub")
        try encrypted.write(to: encryptedFile)
        let encryptedError = extractError(from: encryptedFile, cache: root.appendingPathComponent("cache1", isDirectory: true))
        XCTAssertTrue(ImportDiagnostics.reason(for: encryptedError).contains("全部无法解码"))
        XCTAssertTrue(ImportDiagnostics.detail(for: encryptedError)?.contains("条目已加密") == true)

        // 2. 本地文件名与中央目录不一致：拒绝而非按中央目录名强行解压。
        var mismatched = cleanData
        mismatched[nameRange.lowerBound + 4] = 0x58
        let mismatchedFile = root.appendingPathComponent("mismatch.epub")
        try mismatched.write(to: mismatchedFile)
        let mismatchError = extractError(from: mismatchedFile, cache: root.appendingPathComponent("cache2", isDirectory: true))
        XCTAssertTrue(ImportDiagnostics.reason(for: mismatchError).contains("全部无法解码"))
        XCTAssertTrue(ImportDiagnostics.detail(for: mismatchError)?.contains("本地 OPS/X.png") == true)

        // 3. 本地文件头魔数被破坏：拒绝并报告偏移，而不是按偏移继续读取。
        var badSignature = cleanData
        badSignature[localHeaderOffset..<localHeaderOffset + 4] = Data([0x51, 0x4B, 0x03, 0x04])
        let badSignatureFile = root.appendingPathComponent("bad-magic.epub")
        try badSignature.write(to: badSignatureFile)
        let badSignatureError = extractError(from: badSignatureFile, cache: root.appendingPathComponent("cache3", isDirectory: true))
        XCTAssertTrue(ImportDiagnostics.reason(for: badSignatureError).contains("全部无法解码"))
        XCTAssertTrue(ImportDiagnostics.detail(for: badSignatureError)?.contains("不是本地文件头") == true)
    }
    /// CR-506：中央目录声明单页解压大小超过 32MB 上限时拒绝该条目并给出声明大小。
    func testDeclaredEntrySizeOverSinglePageLimitIsRejected() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let clean = root.appendingPathComponent("clean.epub")
        try EPUBFixture.writeArchive([
            ("OPS/book.opf", Data(#"<package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata/><manifest><item id="p" href="page.xhtml" media-type="application/xhtml+xml"/><item id="a" href="A.png" media-type="image/png"/></manifest><spine><itemref idref="p"/></spine></package>"#.utf8)),
            ("OPS/page.xhtml", Data(#"<html xmlns="http://www.w3.org/1999/xhtml"><body><img src="A.png"/></body></html>"#.utf8)),
            ("OPS/A.png", EPUBFixture.png)
        ], at: clean, deflate: false)
        var data = try Data(contentsOf: clean)
        let centralMagic = Data([0x50, 0x4B, 0x01, 0x02])
        let nameData = Data("OPS/A.png".utf8)
        var searchStart = 0
        var centralOffset: Int?
        while let range = data.range(of: centralMagic, options: [], in: searchStart..<data.count) {
            let nameStart = range.lowerBound + 46
            if nameStart + nameData.count <= data.count, data[nameStart..<nameStart + nameData.count] == nameData {
                centralOffset = range.lowerBound
                break
            }
            searchStart = range.upperBound
        }
        let offset = try XCTUnwrap(centralOffset)
        let oversized: UInt32 = 64 * 1024 * 1024
        data[offset + 24] = UInt8(oversized & 0xFF)
        data[offset + 25] = UInt8((oversized >> 8) & 0xFF)
        data[offset + 26] = UInt8((oversized >> 16) & 0xFF)
        data[offset + 27] = UInt8((oversized >> 24) & 0xFF)
        let file = root.appendingPathComponent("oversized.epub")
        try data.write(to: file)
        let error = extractError(from: file, cache: root.appendingPathComponent("cache", isDirectory: true))
        XCTAssertTrue(ImportDiagnostics.reason(for: error).contains("全部无法解码"))
        XCTAssertTrue(ImportDiagnostics.detail(for: error)?.contains("超过单页上限") == true)
    }
    /// CR-506：累计写出总预算与页数上限超限时终止提取，并清理已写出的缓存目录。
    func testCumulativeExtractionBudgetAndPageLimitAbortWithoutLeavingCache() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("comic.epub")
        try EPUBFixture.write(at: file, deflate: false)
        let singlePageBytes = max(EPUBFixture.png.count, EPUBFixture.pngA.count)

        // 总量预算只够写出一页：fixture 有 3 页（B、A、B），第二页触发累计上限。
        let cache = root.appendingPathComponent("cache-total", isDirectory: true)
        let totalBudget = EPUBImageExtractor.Budget(
            maxSingleEntryBytes: 32 * 1024 * 1024,
            maxExtractedPages: 3000,
            maxTotalWrittenBytes: singlePageBytes + 1
        )
        do {
            _ = try EPUBImageExtractor.extractImages(from: file, cacheDirectory: cache, budget: totalBudget)
            XCTFail("累计写出超限应抛出解析错误")
        } catch let error as EPUBComicError {
            guard case .noImages(.resourceLimitExceeded(let reason)) = error else {
                return XCTFail("应为 resourceLimitExceeded，实际 \(error)")
            }
            XCTAssertTrue(reason.contains("累计写出超过上限"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path), "超限后应清理已写出的缓存图片")

        // 页数上限：fixture 共 3 页，上限 2 应在写出任何文件前拒绝。
        let pageCache = root.appendingPathComponent("cache-pages", isDirectory: true)
        let pageBudget = EPUBImageExtractor.Budget(
            maxSingleEntryBytes: 32 * 1024 * 1024,
            maxExtractedPages: 2,
            maxTotalWrittenBytes: 1 * 1024 * 1024 * 1024
        )
        do {
            _ = try EPUBImageExtractor.extractImages(from: file, cacheDirectory: pageCache, budget: pageBudget)
            XCTFail("页数超限应抛出解析错误")
        } catch let error as EPUBComicError {
            guard case .noImages(.resourceLimitExceeded(let reason)) = error else {
                return XCTFail("应为 resourceLimitExceeded，实际 \(error)")
            }
            XCTAssertTrue(reason.contains("页数超过上限 2"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: pageCache.path))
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
    func testPDFRotatedPageRendersWithRotatedDimensions() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }

        let pdfData = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 400)).pdfData { ctx in
            ctx.beginPage()
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 20, y: 20, width: 160, height: 360))
        }
        let doc = try XCTUnwrap(PDFDocument(data: pdfData))
        let page = try XCTUnwrap(doc.page(at: 0))
        page.rotation = 90
        XCTAssertTrue(doc.write(to: url))

        let source = try XCTUnwrap(PDFComicPageSource(fileURL: url))
        let size = source.pageSize(at: 0)
        XCTAssertEqual(size.width, 400, accuracy: 1)
        XCTAssertEqual(size.height, 200, accuracy: 1)

        let maybeRendered = await source.image(at: 0, targetSize: CGSize(width: 400, height: 400))
        let rendered = try XCTUnwrap(maybeRendered)
        XCTAssertGreaterThan(rendered.size.width, rendered.size.height)
        XCTAssertEqual(rendered.size.width / rendered.size.height, 2.0, accuracy: 0.05)
    }
    func testComicImageTrimmerHandlesExactBoundsAndSemiTransparentWhite() {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100), format: format).image { ctx in
            // 外围透明 + 半透明白边，中间 40x40 实心黑块（x: 30..<70, y: 30..<70）。
            UIColor(white: 1, alpha: 0.5).setFill()
            ctx.fill(CGRect(x: 10, y: 10, width: 80, height: 80))
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 30, y: 30, width: 40, height: 40))
        }
        let trimmed = ComicImageTrimmer.trimWhiteBorders(image)
        XCTAssertEqual(trimmed.size.width, 40, accuracy: 1)
        XCTAssertEqual(trimmed.size.height, 40, accuracy: 1)
    }
    func testEPUBPageOrderFallbackRecoversPagesFromHTML5AndEntities() {
        let files: [String: Data] = [
            "META-INF/container.xml": Data(#"""
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """#.utf8),
            "OEBPS/content.opf": Data(#"""
            <package version="3.0" xmlns="http://www.idpf.org/2007/opf">
              <manifest>
                <item id="c1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
                <item id="p1" href="Images/p1.jpg" media-type="image/jpeg"/>
                <item id="p2" href="Images/p2.png" media-type="image/png" properties="cover-image"/>
              </manifest>
              <spine><itemref idref="c1"/></spine>
            </package>
            """#.utf8),
            // 含未声明实体 &nbsp; 与未闭合 <meta>/<br>/<img> 标签，会令严格 XMLParser 失败。
            "OEBPS/Text/ch1.xhtml": Data(#"""
            <html><head><meta charset="utf-8"></head>
            <body>&nbsp;<br><img src="../Images/p1.jpg"><svg><image xlink:href="../Images/p2.png"></svg></body></html>
            """#.utf8)
        ]
        let order = EPUBPageOrder { files[$0] }
        XCTAssertEqual(order.pages, ["OEBPS/Images/p1.jpg", "OEBPS/Images/p2.png"])
        XCTAssertEqual(order.cover, "OEBPS/Images/p2.png")
    }
    func testMOBIExtractorSkipsThumbAndDeduplicatesJointKF8() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mobi1 = dir.appendingPathComponent("thumb.mobi")
        try Self.writeSyntheticMOBI(
            at: mobi1,
            records: [EPUBFixture.png, EPUBFixture.pngA, EPUBFixture.png],
            coverOffset: 0,
            thumbOffset: 1,
            kf8Images: nil
        )
        let out1 = dir.appendingPathComponent("out1")
        let res1 = try MOBIImageExtractor.extract(from: mobi1, cacheDirectory: out1)
        XCTAssertEqual(res1.imageURLs.count, 2)
        XCTAssertEqual(try Data(contentsOf: res1.imageURLs[0]), EPUBFixture.png)
        XCTAssertEqual(try Data(contentsOf: res1.imageURLs[1]), EPUBFixture.png)

        let mobi2 = dir.appendingPathComponent("joint.mobi")
        try Self.writeSyntheticMOBI(
            at: mobi2,
            records: [EPUBFixture.png, EPUBFixture.png],
            coverOffset: 0,
            thumbOffset: nil,
            kf8Images: [EPUBFixture.pngA, EPUBFixture.png, EPUBFixture.pngA]
        )
        let out2 = dir.appendingPathComponent("out2")
        let res2 = try MOBIImageExtractor.extract(from: mobi2, cacheDirectory: out2)
        XCTAssertEqual(res2.imageURLs.count, 3)
        XCTAssertEqual(try Data(contentsOf: res2.imageURLs[0]), EPUBFixture.pngA)
    }
    /// CR-301/CR-506：记录表偏移非单调（后一条指向表尾之前）时必须拒绝并保持缓存目录干净。
    func testMOBINonMonotonicRecordOffsetRejectedWithoutCacheArtifacts() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mobi = dir.appendingPathComponent("nonmono.mobi")
        try Self.writeSyntheticMOBI(
            at: mobi,
            records: [EPUBFixture.png, EPUBFixture.pngA],
            coverOffset: nil,
            thumbOffset: nil,
            kf8Images: nil
        )
        var data = try Data(contentsOf: mobi)
        let recordCount = Int(data.readUInt16BE(at: 76))
        XCTAssertEqual(recordCount, 3)
        let firstRecordOffset = Int(data.readUInt32BE(at: 78))
        // 第 2 条记录偏移回退到记录表末尾之前，破坏单调性。
        data.writeBE32(UInt32(firstRecordOffset - 1), at: 78 + 8)
        try data.write(to: mobi)

        let out = dir.appendingPathComponent("out")
        XCTAssertThrowsError(try MOBIImageExtractor.extract(from: mobi, cacheDirectory: out)) { error in
            guard case MOBIError.invalidFile = error else {
                XCTFail("unexpected error: \(error)")
                return
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }
    func testEndianReadingKeepsMOBIFieldsBigEndian() {
        let bytes = Data([0x50, 0x4b, 0x03, 0x04])
        XCTAssertEqual(bytes.readUInt32LE(at: 0), 0x04034b50)
        XCTAssertEqual(bytes.readUInt32BE(at: 0), 0x504b0304)
        XCTAssertEqual(bytes.readUInt16LE(at: 0), 0x4b50)
        XCTAssertEqual(bytes.readUInt16BE(at: 0), 0x504b)
    }
    func testStoredAndDeflatedEPUBUseSpineOrderAndExcludeUnusedImages() async throws {
        try await isolated { root in
            for deflate in [false, true] {
                let file = root.appendingPathComponent("test.epub")
                try EPUBFixture.write(at: file, deflate: deflate)
                let cache = root.appendingPathComponent(UUID().uuidString)
                let result = try EPUBImageExtractor.extractImages(from: file, cacheDirectory: cache)
                XCTAssertEqual(result.pages.count, 3)
                XCTAssertEqual(try Data(contentsOf: result.pages[0]), EPUBFixture.png)
                XCTAssertEqual(try Data(contentsOf: result.pages[1]), EPUBFixture.pngA)
                XCTAssertEqual(try Data(contentsOf: result.pages[2]), EPUBFixture.png)
                XCTAssertEqual(result.cover, EPUBFixture.png)
                let hash = try await BookStorage.sha256(of: file)
                let source = try await ComicCache.open(file: file, hash: hash, count: 3)
                XCTAssertEqual(source.pageCount, 3)
                let dir = BookStorage.comicPagesDirectory(forHash: hash)
                let page = dir.appendingPathComponent("000002.png")
                try FileManager.default.removeItem(at: page)
                XCTAssertFalse(ComicCache.valid(dir, hash: hash, count: 3))
                let rebuilt = try await ComicCache.open(file: file, hash: hash, count: 3)
                XCTAssertEqual(rebuilt.pageCount, 3)
                XCTAssertTrue(ComicCache.valid(dir, hash: hash, count: 3))
            }
        }
    }
    // MARK: - 分页/条漫/目录几何、胶片条与进度状态
    func testEverySpreadChangesOnceAndLastSpreadAlreadyIncludesLastPage() {
        for count in 1...100 {
            for cover in [false, true] {
                let layout = ComicSpread(count: count, double: true, coverAlone: cover)
                var page = 0
                var visited = Set<Int>()
                while visited.insert(page).inserted {
                    let current = layout.pages(at: page)
                    let next = layout.target(from: page, forward: true)
                    if current.last == count - 1 {
                        XCTAssertEqual(next, page)
                        break
                    }
                    XCTAssertNotEqual(current, layout.pages(at: next))
                    page = next
                }
                XCTAssertEqual(layout.pages(at: page).last, count - 1)
            }
        }
    }
    func testSpreadProgressFollowsLastPageWithOrWithoutCover() {
        for count in 1...15 {
            for cover in [false, true] {
                let spread = ComicSpread(count: count, double: true, coverAlone: cover)
                for i in 0..<count {
                    let pages = spread.pages(at: i)
                    let value = spread.progress(at: i)
                    XCTAssertEqual(value, spread.progress(at: pages.first ?? i))
                    XCTAssertEqual(value, spread.progress(at: pages.last ?? i))
                    XCTAssertEqual(value == 1, pages.contains(count - 1))
                }
            }
        }
    }
    func testComicViewModelPersistsFirstVisibleAnchorAndResetsAtBottom() throws {
        final class StubPageSource: ComicPageSource {
            let pageCount: Int
            init(pageCount: Int) { self.pageCount = pageCount }
            func pageSize(at index: Int) -> CGSize { CGSize(width: 800, height: 1200) }
            func image(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) async -> UIImage? { nil }
        }

        let storage = try container()
        let context = ModelContext(storage)
        let book = Book(fileHash: "comic-anchor", title: "Comic", contentKind: "comic")
        context.insert(book)
        try context.save()

        let vm = ComicReaderViewModel(book: book, source: StubPageSource(pageCount: 4), context: context)
        vm.configure(ComicSpread(count: 4, double: true, coverAlone: false))
        vm.setPage(2)
        vm.persist()
        XCTAssertEqual(book.currentPageIndex, 2)
        XCTAssertEqual(book.totalProgression, 1.0, accuracy: 0.001)

        vm.configure(ComicSpread(count: 4, double: false, coverAlone: false))
        vm.setBottom(true)
        XCTAssertTrue(vm.atBottom)
        vm.setPage(0)
        XCTAssertFalse(vm.atBottom)
    }
    func testComicRemainingPagesExcludesVisibleLastPage() throws {
        let context = ModelContext(try container())
        let book = Book(fileHash: "comic-remaining", title: "漫画", contentKind: "comic")
        context.insert(book)
        let viewModel = ComicReaderViewModel(book: book, source: StubComicSource(count: 10), context: context)
        viewModel.configure(ComicSpread(count: 10, double: false, coverAlone: false))
        XCTAssertEqual(viewModel.remainingPages, 9)
        XCTAssertEqual(viewModel.remainingLabel, "还剩 9 页")

        viewModel.setPage(9)
        XCTAssertEqual(viewModel.remainingPages, 0)
        XCTAssertEqual(viewModel.remainingLabel, "已读完")
    }
    func testComicDoublePageLastSpreadIsFinished() throws {
        let context = ModelContext(try container())
        let book = Book(fileHash: "comic-double", title: "漫画", contentKind: "comic")
        context.insert(book)
        let viewModel = ComicReaderViewModel(book: book, source: StubComicSource(count: 10), context: context)
        viewModel.configure(ComicSpread(count: 10, double: true, coverAlone: false))
        viewModel.setPage(8)
        XCTAssertEqual(viewModel.lastVisible, 9)
        XCTAssertEqual(viewModel.remainingLabel, "已读完")
    }
    func testComicVerticalBottomIsFinished() throws {
        let context = ModelContext(try container())
        let book = Book(fileHash: "comic-vertical", title: "漫画", contentKind: "comic")
        context.insert(book)
        let viewModel = ComicReaderViewModel(book: book, source: StubComicSource(count: 10), context: context)
        viewModel.setBottom(true)
        XCTAssertEqual(viewModel.remainingLabel, "已读完")
    }
    func testComicThumbnailScrubberSampling() {
        XCTAssertEqual(ComicThumbnailScrubber.sampledPages(count: 0, slots: 10, mirrored: false), [])
        XCTAssertEqual(ComicThumbnailScrubber.sampledPages(count: 1, slots: 10, mirrored: false), [0])
        XCTAssertEqual(ComicThumbnailScrubber.sampledPages(count: 4, slots: 10, mirrored: false), [0, 1, 2, 3])
        XCTAssertEqual(ComicThumbnailScrubber.sampledPages(count: 4, slots: 10, mirrored: true), [3, 2, 1, 0])

        let ltr = ComicThumbnailScrubber.sampledPages(count: 160, slots: 11, mirrored: false)
        XCTAssertEqual(ltr.count, 11)
        XCTAssertEqual(ltr.first, 0)
        XCTAssertEqual(ltr.last, 159)

        let rtl = ComicThumbnailScrubber.sampledPages(count: 160, slots: 11, mirrored: true)
        XCTAssertEqual(rtl, ltr.reversed())
    }
    func testComicPagedSizingFitModes() {
        let viewport = CGSize(width: 400, height: 800)
        let pageSize = CGSize(width: 1000, height: 1500) // 2:3 竖页

        let fitFull = ComicPagedSizing.baseContentSize(
            for: 0, viewport: viewport, fit: "完整显示", source: DummyComicSource(size: pageSize)
        )
        XCTAssertEqual(fitFull.width, 400, accuracy: 0.5)
        XCTAssertEqual(fitFull.height, 600, accuracy: 0.5)

        let fitWidth = ComicPagedSizing.baseContentSize(
            for: 0, viewport: viewport, fit: "适宽", source: DummyComicSource(size: pageSize)
        )
        XCTAssertEqual(fitWidth.width, 400, accuracy: 0.5)
        XCTAssertEqual(fitWidth.height, 600, accuracy: 0.5)

        let fitHeight = ComicPagedSizing.baseContentSize(
            for: 0, viewport: viewport, fit: "适高", source: DummyComicSource(size: pageSize)
        )
        XCTAssertEqual(fitHeight.width, 533.33, accuracy: 0.5)
        XCTAssertEqual(fitHeight.height, 800, accuracy: 0.5)
    }
    func testComicVerticalLayoutGeometry() {
        let layout = ComicVerticalLayout()
        layout.pageCount = 3
        layout.spacing = 10
        layout.zoomScale = 1.0
        layout.aspectRatios = [1.5, 1.5, 1.5]

        let collection = UICollectionView(frame: CGRect(x: 0, y: 0, width: 400, height: 800), collectionViewLayout: layout)
        layout.prepare()

        XCTAssertEqual(collection.collectionViewLayout.collectionViewContentSize.width, 400, accuracy: 0.5)
        XCTAssertEqual(collection.collectionViewLayout.collectionViewContentSize.height, 1820, accuracy: 0.5)
        XCTAssertEqual(layout.indexOfPage(atOffsetY: 0), 0)
        XCTAssertEqual(layout.indexOfPage(atOffsetY: 615), 1)
        XCTAssertEqual(layout.indexOfPage(atOffsetY: 1300), 2)

        layout.zoomScale = 2.0
        layout.prepare()
        XCTAssertEqual(layout.collectionViewContentSize.width, 800, accuracy: 0.5)
        XCTAssertEqual(layout.frameForPage(1)?.minY ?? -1, 1210, accuracy: 0.5)
    }
    func testComicBookmarksGridLayoutAndHeroGeometry() {
        // LTR 5 页 -> [0,1], [2,3], [4]
        let ltrSpreads = ComicBookmarksGridLayoutModel.allSpreads(pageCount: 5, rightToLeft: false)
        XCTAssertEqual(ltrSpreads.map(\.pages), [[0, 1], [2, 3], [4]])
        let ltrSlots = ComicBookmarksGridLayoutModel.orderedForTwoColumnGrid(ltrSpreads, rightToLeft: false)
        XCTAssertEqual(ltrSlots.count, 3)
        XCTAssertEqual(ComicBookmarksGridLayoutModel.slotIndex(containingPage: 0, in: ltrSlots), 0)
        XCTAssertEqual(ComicBookmarksGridLayoutModel.slotIndex(containingPage: 3, in: ltrSlots), 1)
        XCTAssertEqual(ComicBookmarksGridLayoutModel.slotIndex(containingPage: 4, in: ltrSlots), 2)

        // RTL 5 页 -> spreads: [1,0], [3,2], [4]; 2 列行内从右往左排，最后单卡靠右对齐
        let rtlSpreads = ComicBookmarksGridLayoutModel.allSpreads(pageCount: 5, rightToLeft: true)
        XCTAssertEqual(rtlSpreads.map(\.pages), [[1, 0], [3, 2], [4]])
        let rtlSlots = ComicBookmarksGridLayoutModel.orderedForTwoColumnGrid(rtlSpreads, rightToLeft: true)
        XCTAssertEqual(rtlSlots.count, 4)
        XCTAssertEqual(rtlSlots[0]?.pages, [3, 2])
        XCTAssertEqual(rtlSlots[1]?.pages, [1, 0])
        XCTAssertNil(rtlSlots[2])
        XCTAssertEqual(rtlSlots[3]?.pages, [4])
        XCTAssertEqual(ComicBookmarksGridLayoutModel.slotIndex(containingPage: 2, in: rtlSlots), 0)
        XCTAssertEqual(ComicBookmarksGridLayoutModel.slotIndex(containingPage: 0, in: rtlSlots), 1)
        XCTAssertEqual(ComicBookmarksGridLayoutModel.slotIndex(containingPage: 4, in: rtlSlots), 3)

        // aspectFitRect: 竖屏漫画在更高容器中上下居中留白，不含多余边距
        let fitted = ComicHeroGeometry.aspectFitRect(
            imageSize: CGSize(width: 1000, height: 1500),
            in: CGRect(x: 0, y: 0, width: 390, height: 844)
        )
        XCTAssertEqual(fitted.width, 390, accuracy: 0.5)
        XCTAssertEqual(fitted.height, 585, accuracy: 0.5)
        XCTAssertEqual(fitted.minX, 0, accuracy: 0.5)
        XCTAssertEqual(fitted.minY, 129.5, accuracy: 0.5)

        // centeredOffsetY: 首页贴顶(-topInset)、中间页严格居中、尾页贴底
        let topOffset = ComicHeroGeometry.centeredOffsetY(
            forItemFrame: CGRect(x: 14, y: 8, width: 174, height: 126),
            contentHeight: 4000,
            viewportHeight: 844,
            topInset: 125,
            bottomInset: 34
        )
        XCTAssertEqual(topOffset, -125, accuracy: 0.5)

        let midOffset = ComicHeroGeometry.centeredOffsetY(
            forItemFrame: CGRect(x: 14, y: 2000, width: 174, height: 126),
            contentHeight: 4000,
            viewportHeight: 844,
            topInset: 125,
            bottomInset: 34
        )
        // 可视区高度 = 844 - 125 - 34 = 685，中心在 125 + 342.5 = 467.5，item midY = 2063 -> 1595.5
        XCTAssertEqual(midOffset, 1595.5, accuracy: 0.5)

        let bottomOffset = ComicHeroGeometry.centeredOffsetY(
            forItemFrame: CGRect(x: 14, y: 3860, width: 174, height: 126),
            contentHeight: 4000,
            viewportHeight: 844,
            topInset: 125,
            bottomInset: 34
        )
        XCTAssertEqual(bottomOffset, 3190, accuracy: 0.5)
    }
    // MARK: - 漫画阅读偏好与卷页模式
    func testComicSingleBookOverrideAndReset() throws {
        let key = "comic.settings.v1"
        let backup = UserDefaults.standard.data(forKey: key)
        defer { UserDefaults.standard.set(backup, forKey: key) }

        let shared = ComicSettingsStore()
        shared.settings.layout = .vertical
        shared.settings.rightToLeft = false

        let comic = Book(fileHash: "comic-override-test", title: "Manga Vol 1", fileFormat: "pdf", contentKind: "comic")
        let local = ComicSettingsStore(book: comic, shared: shared)
        XCTAssertTrue(local.supportsOverride)
        XCTAssertFalse(local.isIndependent)

        local.setIndependent(true)
        local.settings.layout = .single
        local.settings.rightToLeft = true

        XCTAssertEqual(shared.settings.layout, .vertical)
        XCTAssertFalse(shared.settings.rightToLeft)
        XCTAssertNotNil(comic.readingPreferences)

        let reloaded = ComicSettingsStore(book: comic, shared: shared)
        XCTAssertTrue(reloaded.isIndependent)
        XCTAssertEqual(reloaded.settings.layout, .single)
        XCTAssertTrue(reloaded.settings.rightToLeft)

        reloaded.setIndependent(false)
        XCTAssertNil(comic.readingPreferences)
        XCTAssertEqual(reloaded.settings.layout, .vertical)
        XCTAssertFalse(reloaded.settings.rightToLeft)
    }
    func testComicAnimatePageTurnSetting() throws {
        var settings = ComicReaderSettings()
        XCTAssertTrue(settings.isPageTurnAnimated)

        settings.animatePageTurn = false
        XCTAssertFalse(settings.isPageTurnAnimated)

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(ComicReaderSettings.self, from: data)
        XCTAssertFalse(decoded.isPageTurnAnimated)
    }
    func testComicAutoTurnRemembersInterval() throws {
        var settings = ComicReaderSettings()
        settings.autoTurnEnabled = true
        settings.autoTurnInterval = 20
        settings.autoTurnEnabled = false
        XCTAssertFalse(settings.isAutoTurnEnabled)

        let data = try JSONEncoder().encode(settings)
        var restored = try JSONDecoder().decode(ComicReaderSettings.self, from: data)
        restored.autoTurnEnabled = true
        XCTAssertTrue(restored.isAutoTurnEnabled)
        XCTAssertEqual(restored.autoTurnSeconds, 20)

        var legacySettings = ComicReaderSettings()
        legacySettings.autoTurnInterval = 9
        let legacy = try JSONDecoder().decode(ComicReaderSettings.self, from: try JSONEncoder().encode(legacySettings))
        XCTAssertTrue(legacy.isAutoTurnEnabled)
        XCTAssertEqual(legacy.autoTurnSeconds, 9)
    }
    func testComicPageTurnStyleRoundTripAndLegacyFallback() throws {
        // 默认开启滑动翻页动画
        let defaults = ComicReaderSettings()
        XCTAssertEqual(defaults.resolvedPageTurnStyle, .slide)
        XCTAssertTrue(defaults.isPageTurnAnimated)

        // 切换卷页后编解码往返保持 .curl 且 isPageTurnAnimated 为 true
        var curl = ComicReaderSettings()
        curl.resolvedPageTurnStyle = .curl
        let curlRestored = try JSONDecoder().decode(ComicReaderSettings.self, from: JSONEncoder().encode(curl))
        XCTAssertEqual(curlRestored.resolvedPageTurnStyle, .curl)
        XCTAssertTrue(curlRestored.isPageTurnAnimated)

        // 切换无动画后同步关闭 animatePageTurn
        var none = ComicReaderSettings()
        none.resolvedPageTurnStyle = .none
        let noneRestored = try JSONDecoder().decode(ComicReaderSettings.self, from: JSONEncoder().encode(none))
        XCTAssertEqual(noneRestored.resolvedPageTurnStyle, .none)
        XCTAssertFalse(noneRestored.isPageTurnAnimated)

        // 兼容旧数据：仅存在 animatePageTurn=false 且无 pageTurnStyle 字段时自动回落 .none
        let legacyJSON = #"{"layout":"single","rightToLeft":true,"coverAlone":true,"animatePageTurn":false}"#
        let legacy = try JSONDecoder().decode(ComicReaderSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.pageTurnStyle)
        XCTAssertEqual(legacy.resolvedPageTurnStyle, .none)
        XCTAssertFalse(legacy.isPageTurnAnimated)
    }

    func testComicSettingsStoreFollowsSharedAndResolvesExternalPreferences() throws {
        let key = "comic.settings.v1"
        let backup = UserDefaults.standard.data(forKey: key)
        defer { UserDefaults.standard.set(backup, forKey: key) }

        let shared = ComicSettingsStore()
        shared.settings.layout = .single
        let comic = Book(fileHash: "comic-follow", title: "Follow", fileFormat: "pdf", contentKind: "comic")
        let local = ComicSettingsStore(book: comic, shared: shared)
        XCTAssertFalse(local.isIndependent)

        var updated = shared.settings
        updated.layout = .vertical
        UserDefaults.standard.set(try JSONEncoder().encode(updated), forKey: key)
        shared.reloadFromDefaults()
        XCTAssertEqual(local.settings.layout, .vertical, "非独立漫画书应跟随全局设置刷新")

        let global = ComicExternalPreferences()
        XCTAssertFalse(local.resolvedDoubleTapZoomEnabled(using: global))
        XCTAssertEqual(local.resolvedFit(using: global), "完整显示")

        local.setIndependent(
            true,
            seedingFrom: ComicExternalPreferences(
                fit: "适应宽度",
                doubleTapZoomEnabled: true,
                doubleZoom: 3.0,
                autoDoublePage: true
            )
        )
        XCTAssertTrue(local.isIndependent)
        XCTAssertEqual(local.settings.fit, "适应宽度", "开启独立时以当前生效值作为初值")
        XCTAssertTrue(local.resolvedDoubleTapZoomEnabled(using: global))
        XCTAssertEqual(local.resolvedDoubleZoom(using: global), 3.0, accuracy: 0.0001)
        XCTAssertTrue(local.resolvedAutoDoublePage(using: global))

        local.beginDraft()
        local.settings.fit = "完整显示"
        local.discardDraft()
        XCTAssertEqual(local.settings.fit, "适应宽度")

        local.beginDraft()
        local.settings.fit = "完整显示"
        local.commitDraft()
        XCTAssertEqual(local.settings.fit, "完整显示", "提交草稿后独立覆盖生效")
        XCTAssertEqual(shared.settings.layout, .vertical, "独立书的改动不影响全局")
    }

    func testComicSettingsStoreUsesInjectedDefaults() throws {
        let suite = "test.comic.settings.defaults.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let shared = ComicSettingsStore(defaults: defaults)
        shared.settings.fit = "适应宽度"
        let stored = try XCTUnwrap(defaults.data(forKey: AppConfigKeys.comicSettingsV1.rawKey))
        let decoded = try JSONDecoder().decode(ComicReaderSettings.self, from: stored)
        XCTAssertEqual(decoded.fit, "适应宽度", "漫画全局设置写入应落到注入的偏好域")

        let reloaded = ComicSettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.settings.fit, "适应宽度", "注入域中的漫画设置应能被重新加载")
    }
}

private extension Data {
    mutating func be32(_ value: UInt32) {
        append(UInt8((value >> 24) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }

    mutating func writeBE16(_ value: UInt16, at offset: Int) {
        self[offset] = UInt8((value >> 8) & 0xFF)
        self[offset + 1] = UInt8(value & 0xFF)
    }

    mutating func writeBE32(_ value: UInt32, at offset: Int) {
        self[offset] = UInt8((value >> 24) & 0xFF)
        self[offset + 1] = UInt8((value >> 16) & 0xFF)
        self[offset + 2] = UInt8((value >> 8) & 0xFF)
        self[offset + 3] = UInt8(value & 0xFF)
    }
}

private final class DummyComicSource: ComicPageSource {
    let size: CGSize
    init(size: CGSize) { self.size = size }
    var pageCount: Int { 1 }
    func pageSize(at index: Int) -> CGSize { size }
    func cachedImage(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> UIImage? { nil }
    func image(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) async -> UIImage? { nil }
    func prefetch(indices: [Int], targetSize: CGSize, options: ComicPageRenderOptions) {}
}

private final class StubComicSource: ComicPageSource {
    let pageCount: Int
    init(count: Int) { pageCount = count }
    func pageSize(at index: Int) -> CGSize { CGSize(width: 100, height: 150) }
    func image(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) async -> UIImage? { nil }
    func prefetch(indices: [Int], targetSize: CGSize, options: ComicPageRenderOptions) {}
    func cachedImage(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> UIImage? { nil }
}
