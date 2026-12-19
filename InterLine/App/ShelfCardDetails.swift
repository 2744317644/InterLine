import SwiftUI

/// 网格统一预留两行标题、一行说明和进度条的位置，避免内容差异改变卡片高度。
struct ShelfCardDetails: View {
    let title: String
    let subtitle: String
    var progression: Double = 0
    let isList: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.isEmpty ? " " : title)
                .font(isList ? .body : .caption)
                .fontWeight(.medium)
                .lineLimit(2, reservesSpace: !isList)
                .accessibilityHidden(title.isEmpty)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .topLeading)

            if !isList || !subtitle.isEmpty {
                Text(subtitle.isEmpty ? " " : subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityHidden(subtitle.isEmpty)
            }

            if !isList || progression > 0 {
                ProgressView(value: progression)
                    .progressViewStyle(.linear)
                    .frame(height: 4)
                    .opacity(progression > 0 ? 1 : 0)
                    .accessibilityHidden(progression <= 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
