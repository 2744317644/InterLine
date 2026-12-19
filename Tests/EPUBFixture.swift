import Foundation
import Compression

enum EPUBFixture {
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEklEQVR4nGOQC7gjF3CHAUIBACEuBSle9OYpAAAAAElFTkSuQmCC")!
    static let pngA = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEklEQVR4nGO4oyF3R0OOAUIBACK+BIm/waKZAAAAAElFTkSuQmCC")!

    static func write(at url: URL, deflate: Bool) throws {
        var items: [(String, Data)] = [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(#"<?xml version="1.0"?><container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#.utf8)),
            ("OPS/book.opf", Data(#"<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="uid">urn:test:fixture</dc:identifier><dc:title>Fixture</dc:title><dc:language>ja</dc:language><meta property="dcterms:modified">2026-12-19T00:00:00Z</meta></metadata><manifest><item id="p" href="page.xhtml" media-type="application/xhtml+xml"/><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/><item id="a" href="A.png" media-type="image/png"/><item id="b" href="B.png" media-type="image/png" properties="cover-image"/><item id="unused" href="unused.png" media-type="image/png"/></manifest><spine page-progression-direction="rtl"><itemref idref="p"/></spine></package>"#.utf8)),
            ("OPS/page.xhtml", Data(#"<html xmlns="http://www.w3.org/1999/xhtml" xmlns:xlink="http://www.w3.org/1999/xlink"><head><title>Page</title></head><body><img src="B.png"/><svg xmlns="http://www.w3.org/2000/svg"><image xlink:href="A.png"/></svg><img src="B.png"/></body></html>"#.utf8)),
            ("OPS/nav.xhtml", Data(#"<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head><body><nav epub:type="toc"><ol><li><a href="page.xhtml">Page</a></li></ol></nav></body></html>"#.utf8))
        ]
        items += ["A.png", "B.png", "unused.png"].map { ("OPS/" + $0, $0 == "A.png" ? pngA : png) }
        var archive = Data()
        var directory = Data()
        for (name, raw) in items {
            let filename = Data(name.utf8)
            var compressed = raw
            let method: UInt16 = deflate && name != "mimetype" ? 8 : 0
            if method == 8 {
                var output = [UInt8](repeating: 0, count: raw.count * 2 + 256)
                let capacity = output.count
                let size = raw.withUnsafeBytes { src in output.withUnsafeMutableBytes { dst in
                    compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                              src.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, COMPRESSION_ZLIB)
                } }
                guard size > 0 else { throw CocoaError(.fileWriteUnknown) }
                compressed = Data(output.prefix(size))
            }
            let crc = crc32(raw)
            let offset = archive.count
            archive.le32(0x04034b50); archive.le16(20); archive.le16(0); archive.le16(method)
            archive.le16(0); archive.le16(0); archive.le32(crc)
            archive.le32(UInt32(compressed.count)); archive.le32(UInt32(raw.count))
            archive.le16(UInt16(filename.count)); archive.le16(0)
            archive.append(filename); archive.append(compressed)
            directory.le32(0x02014b50); directory.le16(20); directory.le16(20); directory.le16(0)
            directory.le16(method); directory.le16(0); directory.le16(0); directory.le32(crc)
            directory.le32(UInt32(compressed.count)); directory.le32(UInt32(raw.count))
            directory.le16(UInt16(filename.count)); directory.le16(0); directory.le16(0)
            directory.le16(0); directory.le16(0); directory.le32(0); directory.le32(UInt32(offset))
            directory.append(filename)
        }
        let central = archive.count
        archive.append(directory)
        archive.le32(0x06054b50); archive.le16(0); archive.le16(0)
        archive.le16(UInt16(items.count)); archive.le16(UInt16(items.count))
        archive.le32(UInt32(directory.count)); archive.le32(UInt32(central)); archive.le16(0)
        try archive.write(to: url)
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for b in data {
            crc ^= UInt32(b)
            for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xedb88320 : 0) }
        }
        return crc ^ 0xffffffff
    }
}

private extension Data {
    mutating func le16(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value)); append(UInt8(truncatingIfNeeded: value >> 8))
    }
    mutating func le32(_ value: UInt32) {
        le16(UInt16(truncatingIfNeeded: value)); le16(UInt16(truncatingIfNeeded: value >> 16))
    }
}
