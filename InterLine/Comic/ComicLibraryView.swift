import SwiftUI

struct ComicCell: View {
    @AppStorage("shelf.style") private var style = "标准"
    private var width: CGFloat { AppAppearance.width(style) }
    let book: Book

    var body: some View {
        let layout = style == "列表" ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
        return layout {
            cover
                .frame(width: width, height: width * 1.45)
                .overlay { ShelfCoverBadges(book: book) }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .shadow(radius: 2, y: 1)

            ShelfCardDetails(title: book.title, subtitle: book.pageCount > 0 ? "\(book.pageCount) 页" : "",
                             progression: book.totalProgression, isList: style == "列表")
        }
        .frame(maxWidth: style == "列表" ? .infinity : width)
    }

    private var cover: some View {
        ShelfCover(book: book, width: width, icon: "photo")
    }
}
