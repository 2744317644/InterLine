import SwiftUI

/// 书架封面角标：左上格式，阅读进度或已读标记（默认右下，避开多选角标）。
struct ShelfCoverBadges: View {
    let book: Book
    var progressAlignment: Alignment = .bottomTrailing
    @AppStorage("shelf.showFormatBadge") private var showFormatBadge = true
    @AppStorage("shelf.showProgressBadge") private var showProgressBadge = true

    var body: some View {
        ZStack {
            if showFormatBadge {
                badge(book.fileFormat.uppercased(), emphasized: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if showProgressBadge, let status = statusText {
                badge(status, emphasized: status == "已读")
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: progressAlignment)
            }
        }
        .padding(5)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var statusText: String? {
        if book.finishedAt != nil { return "已读" }
        let progress = min(1, max(0, book.totalProgression))
        if progress >= 0.995 { return "已读" }
        guard progress > 0.005 else { return nil }
        return "\(Int((progress * 100).rounded()))%"
    }

    private func badge(_ text: String, emphasized: Bool) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(
                emphasized ? Color.accentColor.opacity(0.9) : Color.black.opacity(0.55),
                in: RoundedRectangle(cornerRadius: 3)
            )
    }
}
