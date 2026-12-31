import InterLineCore
import SwiftUI
import CurlEngine

/// 电子书 HUD：展示当前页码/位置、百分比、电量与时间。
public struct ReaderHUD: View {
    public let viewModel: ReaderViewModel

    public var body: some View {
        ReadingHUD(content: ReadingHUDContent(
            pageLabel: viewModel.progressLabel(),
            percent: viewModel.totalProgression,
            remainingLabel: viewModel.chapterRemainingLabel
        ))
    }

    public init(
        viewModel: ReaderViewModel
    ) {
        self.viewModel = viewModel
    }
}
