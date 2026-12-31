import Foundation
import ReadiumShared
import InterLineCore
import CurlEngine
import ComicFeature

/// 将 Readium `Locator` 反序列化桥接隔离在阅读引擎层，使 `InterLine/Library/Book.swift` 保持纯 Foundation + SwiftData 零第三方依赖。
extension Book {
    /// 反序列化上次阅读位置（Readium 3.x：`Locator(jsonData:)`）。
    var locator: Locator? {
        guard let data = locatorJSON else { return nil }
        return try? Locator(jsonData: data)
    }
}
