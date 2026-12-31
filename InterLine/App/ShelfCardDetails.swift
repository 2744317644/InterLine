import SwiftUI
import InterLineCore
import CurlEngine
import ComicFeature
import EpubFeature
import RemoteSources

/// 书架列表模式的右侧标题、副标题与进度条布局。
struct ShelfCardDetails: View {
    let title: String
    let subtitle: String
    var progression: Double = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.isEmpty ? " " : title)
                .font(.body)
                .fontWeight(.medium)
                .lineLimit(2)
                .accessibilityHidden(title.isEmpty)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .topLeading)

            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if progression > 0 {
                ProgressView(value: progression)
                    .progressViewStyle(.linear)
                    .frame(height: 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
