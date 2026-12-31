import InterLineCore
import SwiftUI
import CurlEngine
import ComicFeature

/// 电子书 HUD：展示当前页码/位置、百分比、电量与时间。
struct ReaderHUD: View {
    let viewModel: ReaderViewModel

    var body: some View {
        ReadingHUD(content: ReadingHUDContent(
            pageLabel: viewModel.progressLabel(),
            percent: viewModel.totalProgression,
            remainingLabel: viewModel.chapterRemainingLabel
        ))
    }
}
