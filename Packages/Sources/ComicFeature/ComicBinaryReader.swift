import Foundation
import InterLineCore
import CurlEngine

/// ZIP 使用小端，MOBI 使用大端。
extension Data {
    public func readUInt16LE(at offset: Int) -> UInt16 { readUInt16BE(at: offset).byteSwapped }
    public func readUInt32LE(at offset: Int) -> UInt32 { readUInt32BE(at: offset).byteSwapped }

    public func readUInt16BE(at offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= count else { return 0 }
        let b0 = UInt16(self[startIndex + offset])
        let b1 = UInt16(self[startIndex + offset + 1])
        return (b0 << 8) | b1
    }

    public func readUInt32BE(at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= count else { return 0 }
        let b0 = UInt32(self[startIndex + offset])
        let b1 = UInt32(self[startIndex + offset + 1])
        let b2 = UInt32(self[startIndex + offset + 2])
        let b3 = UInt32(self[startIndex + offset + 3])
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }

    public func readASCII(at offset: Int, length: Int) -> String? {
        guard offset >= 0, length > 0, offset + length <= count else { return nil }
        let slice = self[(startIndex + offset)..<(startIndex + offset + length)]
        return String(data: slice, encoding: .ascii)
    }

    public func slice(at offset: Int, length: Int) -> Data? {
        guard offset >= 0, length >= 0, offset + length <= count else { return nil }
        return self[(startIndex + offset)..<(startIndex + offset + length)]
    }
}
