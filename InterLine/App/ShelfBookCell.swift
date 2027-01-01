import SwiftUI
import InterLineCore

/// 封面底部渐变标题与进度条叠层：首页书架（书籍/漫画/文件夹）与系列详情页共用，保持完全一致的视觉呈现。
struct ShelfCoverTitleOverlay: View {
    let title: String
    var progress: Double? = nil

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, Color.black.opacity(0.82)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 84)
            }
            .allowsHitTesting(false)

            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 7)
                .padding(.bottom, 12)
                .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .overlay(alignment: .bottom) {
            if let progress, progress > 0.005 {
                GeometryReader { geo in
                    Capsule()
                        .fill(.white.opacity(0.85))
                        .frame(width: max(3, (geo.size.width - 14) * min(1, progress)), height: 3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .padding(.horizontal, 7)
                        .padding(.bottom, 5)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

/// 书架中的书籍与漫画卡片：网格模式与系列详情页一致（书名叠加在封面底部），列表模式保持左图右文。
struct ShelfBookCell: View {
    let book: Book
    var seriesName: String? = nil
    @Environment(AppConfigStore.self) private var config
    private var style: String {
        get { MainActor.assumeIsolated { config[AppConfigKeys.shelfStyle] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.shelfStyle] = newValue } }
    }

    private var width: CGFloat { AppAppearance.width(style) }
    private var isComic: Bool { book.contentKind == "comic" }
    private var icon: String { isComic ? "photo" : "book.closed" }
    private var tileProgress: Double? {
        book.readingStatus == .finished ? nil : min(1, max(0, book.totalProgression))
    }

    var body: some View {
        if style == "列表" {
            HStack(spacing: 14) {
                ShelfCover(book: book, width: width, icon: icon)
                    .frame(width: width, height: width * 1.45)
                    .overlay { ShelfCoverBadges(book: book) }
                    .shelfCoverStyle()

                ShelfCardDetails(title: book.title, subtitle: subtitle,
                                 progression: book.readingStatus == .unread ? 0 : book.totalProgression)
            }
            .frame(maxWidth: .infinity)
        } else {
            Color.clear
                .frame(width: width, height: width * 1.45)
                .overlay {
                    ShelfCover(book: book, width: width, icon: icon, showsPlaceholderTitle: false)
                        .clipped()
                }
                .overlay { ShelfCoverTitleOverlay(title: book.title, progress: tileProgress) }
                .overlay { ShelfCoverBadges(book: book, progressAlignment: .topTrailing) }
                .compositingGroup()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if isComic {
            if book.pageCount > 0 { parts.append("\(book.pageCount) 页") }
        } else if !book.author.isEmpty {
            parts.append(book.author)
        }
        if let seriesName, !seriesName.isEmpty { parts.append(seriesName) }
        return parts.joined(separator: " · ")
    }
}
