import Foundation
import XCTest
@testable import EpubFeature

/// CR-504 / CR-311：EPUB 字数统计的 ZIP、spine、编码与标记剥离回归。
final class EPUBWordCounterTests: XCTestCase {
    private func makeEPUB(_ items: [(String, Data)], deflate: Bool = false) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("wordcount-\(UUID().uuidString).epub")
        try EPUBFixture.writeArchive(items, at: url, deflate: deflate)
        return url
    }

    private func makeOPF(href: String, id: String = "ch1") -> Data {
        Data("""
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="uid">urn:test:wc</dc:identifier><dc:title>WC</dc:title><dc:language>zh</dc:language>
          </metadata>
          <manifest><item id="\(id)" href="\(href)" media-type="application/xhtml+xml"/></manifest>
          <spine><itemref idref="\(id)"/><itemref idref="\(id)"/></spine>
        </package>
        """.utf8)
    }

    func testCountsSpineSkippingScriptStyleCommentsAndDuplicateIDs() throws {
        let chapter = Data("""
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Title ignored</title>
        <style>p { color: red; }</style></head>
        <body><!-- comment ignored --><script>var x = 1;</script>
        <p title="a > b">Hello world 汉字&#x20000;</p><p>&amp; &#25991;</p></body></html>
        """.utf8)
        let url = try makeEPUB([
            ("OPS/book.opf", makeOPF(href: "./chapter%201.xhtml")),
            ("OPS/chapter 1.xhtml", chapter)
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        // Hello(1) world(1) 汉(1) 字(1) 𠀀(1) 文(1)，duplicate itemref 不重复统计
        XCTAssertEqual(EPUBWordCounter.count(fileURL: url), 6)
    }

    func testDecodesGBKAndBig5DeclaredChapters() throws {
        let gbEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        ))
        let big5Encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.big5.rawValue)
        ))
        let gbHTML = "<?xml version=\"1.0\" encoding=\"gbk\"?><html><body><p>中文</p></body></html>"
        let big5HTML = "<?xml version=\"1.0\" encoding=\"big5\"?><html><body><p>繁體</p></body></html>"
        let gbData = try XCTUnwrap(gbHTML.data(using: gbEncoding))
        let big5Data = try XCTUnwrap(big5HTML.data(using: big5Encoding))

        let gbURL = try makeEPUB([("OPS/book.opf", makeOPF(href: "gb.xhtml")), ("OPS/gb.xhtml", gbData)])
        defer { try? FileManager.default.removeItem(at: gbURL) }
        XCTAssertEqual(EPUBWordCounter.count(fileURL: gbURL), 2)

        let big5URL = try makeEPUB([("OPS/book.opf", makeOPF(href: "big5.xhtml")), ("OPS/big5.xhtml", big5Data)])
        defer { try? FileManager.default.removeItem(at: big5URL) }
        XCTAssertEqual(EPUBWordCounter.count(fileURL: big5URL), 2)
    }

    func testCountsDeflatedArchiveAndReturnsZeroForMissingFile() throws {
        let chapter = Data("<html><body><p>One two 三</p></body></html>".utf8)
        let url = try makeEPUB([
            ("OPS/book.opf", makeOPF(href: "ch.xhtml")),
            ("OPS/ch.xhtml", chapter)
        ], deflate: true)
        defer { try? FileManager.default.removeItem(at: url) }
        // 「One」「two」两个西文词 + 「三」一个中日韩字，共 3。
        XCTAssertEqual(EPUBWordCounter.count(fileURL: url), 3)

        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-\(UUID().uuidString).epub")
        XCTAssertEqual(EPUBWordCounter.count(fileURL: missing), 0)
    }
}
