import SwiftUI

/// 书架网格中的书籍与漫画卡片：版式、封面裁切与投影统一，差异只在占位图标与副标题。
struct ShelfBookCell: View {
    let book: Book
    var seriesName: String? = nil
    @AppStorage("shelf.style") private var style = "标准"

    private var width: CGFloat { AppAppearance.width(style) }
    private var isComic: Bool { book.contentKind == "comic" }

    var body: some View {
        let layout = style == "列表" ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
        return layout {
            ShelfCover(book: book, width: width, icon: isComic ? "photo" : "book.closed")
                .frame(width: width, height: width * 1.45)
                .overlay { ShelfCoverBadges(book: book) }
                .shelfCoverStyle()

            ShelfCardDetails(title: book.title, subtitle: subtitle,
                             progression: book.readingStatus == .unread ? 0 : book.totalProgression, isList: style == "列表")
        }
        .frame(maxWidth: style == "列表" ? .infinity : width)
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
