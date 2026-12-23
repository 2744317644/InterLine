import PDFKit
import ReadiumShared
import SwiftData
import UIKit
import XCTest
@testable import InterLine

@MainActor
final class ReaderBackendReviewTests: XCTestCase {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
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

    func testReadingSessionCheckpointAndDurationCap() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 10, minute: 0))!
        let session = ReadingSession()
        session.resume(at: start)
        session.checkpoint(at: start.addingTimeInterval(120))
        session.pause(at: start.addingTimeInterval(180))
        let total = session.durations(calendar: calendar).values.reduce(0, +)
        XCTAssertEqual(total, 180, accuracy: 0.01)

        // 时钟前跳 10 小时应被截断到 maxSegmentDuration。
        let jumpSession = ReadingSession()
        jumpSession.resume(at: start)
        jumpSession.pause(at: start.addingTimeInterval(10 * 3600))
        let capped = jumpSession.durations(calendar: calendar).values.reduce(0, +)
        XCTAssertEqual(capped, ReadingSession.maxSegmentDuration, accuracy: 0.01)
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

    func testTraditionalChineseRegionalSubtagsDefaultToHorizontal() async throws {
        let settings = ReaderSettingsStore()
        for lang in ["zh-Hant-TW", "zh-HK"] {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub")
            defer { try? FileManager.default.removeItem(at: file) }
            try EPUBFixture.writeNovel(at: file, language: lang, rtl: false)
            let publication = try await ReadiumService.shared.open(fileURL: file)
            let preferences = settings.preferences(for: publication, systemIsDark: false)
            XCTAssertEqual(preferences.readingProgression, .ltr, "Expected LTR default for \(lang)")
        }
    }

    // MARK: - Synthetic MOBI Helper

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
