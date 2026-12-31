import SwiftUI

extension EnvironmentValues {
    /// 退出阅读器时的统一收尾回调：由外层书架/文件夹的 `bookOpenPresenter` 注入，
    /// 一次性关闭阅读器及其底下的书籍详情 `.sheet`，避免退出阅读后退回到详情页。
    @Entry public var exitReader: (() -> Void)? = nil
}
