import Foundation
import SwiftData

/// 阅读器退出 / 切后台时触发的静默同步入口。
/// 由 App 壳层注入具体远端实现，避免 EpubFeature / ComicFeature 反向依赖远端书源模块。
@MainActor
public protocol ReadingSyncTriggering: AnyObject {
    /// 退出阅读器时触发（轻防抖后静默同步）。
    @discardableResult
    func triggerAutoSyncOnExit(container: ModelContainer) -> Bool

    /// 阅读中切到后台 / 锁屏时立即抢同步。
    @discardableResult
    func triggerAutoSyncOnBackground(container: ModelContainer, minimumInterval: TimeInterval, now: Date) -> Bool

    /// 进入阅读器时登记在读状态（远端进度同步不回写正在阅读的书）。
    func beginReading(book: Book)

    /// 退出阅读器时注销在读状态。
    func endReading(book: Book)
}

public extension ReadingSyncTriggering {
    func beginReading(book: Book) {}
    func endReading(book: Book) {}
}
