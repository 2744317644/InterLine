import SwiftUI

struct ShelfBookCell: View {
    let book: Book

    var body: some View {
        if book.contentKind == "comic" {
            ComicCell(book: book)
        } else {
            BookCell(book: book)
        }
    }
}
