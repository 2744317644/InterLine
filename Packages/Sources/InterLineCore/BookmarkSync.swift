import Foundation
import CryptoKit

/// 书签的跨设备并集合并（含删除墓碑）。
///
/// - 文字书书签在 `EpubFeature` 中以 `JSONEncoder().encode([Data])`（Base64 编码的 Readium Locator JSON 数据数组）落盘；
///   同时兼容旧版或测试传入的 `[[String: Any]]` 对象数组，合并重编码时统一输出 `[Data]`。
/// - 漫画书签是页码整数数组 `[Int]`。
/// - 稳定键：文字书取 `href + progression/position`（缺失时取内容摘要），漫画取页码。
/// - 墓碑（稳定键 → 删除时间）保留 30 天；在本地增删书签时由 `recordEdits` 维护。
public enum BookmarkSync {
    public static let tombstoneTTL: TimeInterval = 30 * 24 * 3600

    // MARK: - 解析与稳定键

    /// 按稳定键解析书签；空数据视为空集合；数据无法解析返回 nil（调用方不得覆盖原文）。
    public static func bookmarkMap(kind: String, data: Data?) -> [String: Any]? {
        guard let data, !data.isEmpty else { return [:] }
        if kind == "comic" {
            guard let json = try? JSONSerialization.jsonObject(with: data),
                  let pages = json as? [Any] else { return nil }
            var map: [String: Any] = [:]
            for element in pages {
                guard let number = element as? NSNumber else { continue }
                let page = number.intValue
                map["comic|\(page)"] = NSNumber(value: page)
            }
            return map
        }
        // 优先按 EpubFeature 真实落盘格式 `[Data]`（JSON 数组内嵌 Base64 字符串）解码。
        if let rawRecords = try? JSONDecoder().decode([Data].self, from: data) {
            if rawRecords.isEmpty { return [:] }
            var map: [String: Any] = [:]
            for locatorData in rawRecords {
                guard let obj = (try? JSONSerialization.jsonObject(with: locatorData)) as? [String: Any],
                      let key = stableKey(kind: kind, for: obj) else {
                    return nil
                }
                if map[key] == nil { map[key] = locatorData }
            }
            return map
        }
        // 兼容历史或测试格式 `[[String: Any]]`，统一规范为 `Data` 载荷以便安全重编码为 `[Data]`。
        guard let json = try? JSONSerialization.jsonObject(with: data),
              let array = json as? [Any] else { return nil }
        if array.isEmpty { return [:] }
        var map: [String: Any] = [:]
        for element in array {
            guard let obj = element as? [String: Any],
                  let key = stableKey(kind: kind, for: obj),
                  let locatorData = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else {
                return nil
            }
            if map[key] == nil { map[key] = locatorData }
        }
        return map
    }

    public static func stableKey(kind: String, for element: Any) -> String? {
        if kind == "comic" {
            guard let number = element as? NSNumber else { return nil }
            return "comic|\(number.intValue)"
        }
        guard let object = element as? [String: Any] else { return nil }
        let href = object["href"] as? String ?? ""
        let locations = object["locations"] as? [String: Any]
        let progression = (locations?["progression"] as? NSNumber)?.doubleValue
        let position = (locations?["position"] as? NSNumber)?.intValue
        let fragments = (object["fragments"] as? [String])?.joined(separator: ",") ?? ""
        if let progression {
            return String(format: "epub|%@|%.6f|%d|%@", href, progression, position ?? 0, fragments)
        }
        if let position {
            return "epub|\(href)|pos|\(position)|\(fragments)"
        }
        let canonical = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        let digest = SHA256.hash(data: canonical).map { String(format: "%02x", $0) }.joined()
        return "epub|\(href)|sha|\(digest.prefix(24))"
    }

    public static func keys(kind: String, bookmarkData: Data?) -> Set<String>? {
        bookmarkMap(kind: kind, data: bookmarkData).map { Set($0.keys) }
    }

    private static func encode(kind: String, map: [String: Any], preferringLocal: Data?) -> Data? {
        if kind == "comic" {
            let pages = map.values.compactMap { ($0 as? NSNumber)?.intValue }.sorted()
            return try? JSONEncoder().encode(pages)
        }
        let records = map.keys.sorted().compactMap { map[$0] as? Data }
        return try? JSONEncoder().encode(records)
    }

    // MARK: - 墓碑

    public static func decodeTombstones(_ data: Data?) -> [String: Date] {
        guard let data, !data.isEmpty else { return [:] }
        return (try? JSONDecoder().decode([String: Date].self, from: data)) ?? [:]
    }

    public static func encodeTombstones(_ tombstones: [String: Date]) -> Data? {
        guard !tombstones.isEmpty else { return nil }
        return try? JSONEncoder().encode(tombstones)
    }

    public static func pruned(_ tombstones: [String: Date], now: Date) -> [String: Date] {
        let cutoff = now.addingTimeInterval(-tombstoneTTL)
        return tombstones.filter { $0.value >= cutoff }
    }

    /// 本地书签发生增删时更新墓碑：重新添加的键清除墓碑，被删除的键写入当前时间。
    public static func recordEdits(
        kind: String,
        previous: Data?,
        updated: Data?,
        existingTombstones: Data?,
        now: Date = .now
    ) -> Data? {
        var tombstones = pruned(decodeTombstones(existingTombstones), now: now)
        guard let old = bookmarkMap(kind: kind, data: previous),
              let new = bookmarkMap(kind: kind, data: updated) else {
            return encodeTombstones(tombstones)
        }
        let oldKeys = Set(old.keys)
        let newKeys = Set(new.keys)
        for key in newKeys { tombstones.removeValue(forKey: key) }
        for key in oldKeys.subtracting(newKeys) { tombstones[key] = now }
        return encodeTombstones(tombstones)
    }

    // MARK: - 合并

    public struct MergeResult: Equatable {
        public let bookmarkData: Data?
        public let tombstones: [String: Date]
        public let changedFromLocal: Bool

        public init(bookmarkData: Data?, tombstones: [String: Date], changedFromLocal: Bool) {
            self.bookmarkData = bookmarkData
            self.tombstones = tombstones
            self.changedFromLocal = changedFromLocal
        }
    }

    /// 两端书签按稳定键并集合并；删除以墓碑为准，墓碑晚于另一端快照更新时间才生效。
    public static func merge(
        kind: String,
        localData: Data?,
        remoteData: Data?,
        localTombstones: [String: Date],
        remoteTombstones: [String: Date],
        localUpdatedAt: Date,
        remoteUpdatedAt: Date,
        now: Date = .now
    ) -> MergeResult {
        let localPruned = pruned(localTombstones, now: now)
        let remotePruned = pruned(remoteTombstones, now: now)
        guard let localMap = bookmarkMap(kind: kind, data: localData) else {
            // 本地书签无法解析：保持原样，避免把损坏数据覆盖成空。
            return MergeResult(bookmarkData: localData, tombstones: localPruned, changedFromLocal: false)
        }
        guard let remoteMap = bookmarkMap(kind: kind, data: remoteData) else {
            return MergeResult(bookmarkData: localData, tombstones: localPruned, changedFromLocal: false)
        }

        let localKeys = Set(localMap.keys)
        let remoteKeys = Set(remoteMap.keys)
        var merged: [String: Any] = [:]
        var mergedKeys = Set<String>()
        var tombstones: [String: Date] = localPruned
        for (key, date) in remotePruned {
            if let existing = tombstones[key] { tombstones[key] = max(existing, date) } else { tombstones[key] = date }
        }

        for key in localKeys.union(remoteKeys) {
            let localPresent = localMap[key] != nil
            let remotePresent = remoteMap[key] != nil
            let localTomb = localPruned[key]
            let remoteTomb = remotePruned[key]
            var deleted = false
            if let localTomb, remotePresent, remoteUpdatedAt <= localTomb, localUpdatedAt <= remoteUpdatedAt || !localPresent {
                deleted = true
            }
            if let remoteTomb, localPresent, localUpdatedAt <= remoteTomb, remoteUpdatedAt <= localUpdatedAt || !remotePresent {
                deleted = true
            }
            if !deleted {
                if let element = localMap[key] {
                    merged[key] = element
                } else if let element = remoteMap[key] {
                    merged[key] = element
                }
                mergedKeys.insert(key)
            }
        }

        // 仍存在的书签不再需要墓碑；被删除的键保留（双方墓碑取较晚者）。
        for key in mergedKeys { tombstones.removeValue(forKey: key) }

        let outputData: Data?
        let changed: Bool
        if mergedKeys == localKeys {
            outputData = localData
            changed = false
        } else if mergedKeys == remoteKeys, remoteKeys != localKeys {
            // 纯远端新增：直接复用远端原文，避免重编码破坏原始字节顺序。
            outputData = remoteData
            changed = true
        } else {
            outputData = encode(kind: kind, map: merged, preferringLocal: localData)
            changed = true
        }
        return MergeResult(
            bookmarkData: mergedKeys.isEmpty ? nil : outputData,
            tombstones: tombstones,
            changedFromLocal: changed || (outputData != localData)
        )
    }
}
