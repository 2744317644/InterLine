import SwiftUI

/// 书架封面角标：左上格式，读完勾选；百分比角标可选（默认关闭，进度由卡片细进度条展示）。
struct ShelfCoverBadges: View {
    let book: Book
    var progressAlignment: Alignment = .bottomTrailing
    @AppStorage("shelf.showFormatBadge") private var showFormatBadge = true
    @AppStorage("shelf.showProgressBadge") private var showProgressBadge = false

    var body: some View {
        ZStack {
            if showFormatBadge {
                badge(book.fileFormat.uppercased(), emphasized: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if book.readingStatus == .finished {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .bold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.accentColor)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: progressAlignment)
            } else if showProgressBadge, let percent = percentText {
                badge(percent, emphasized: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: progressAlignment)
            }
        }
        .padding(5)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var percentText: String? {
        let progress = min(1, max(0, book.totalProgression))
        guard book.readingStatus == .reading, progress > 0.005 else { return nil }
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
