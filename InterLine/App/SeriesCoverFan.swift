import SwiftUI
import UIKit

/// 系列详情页顶部的扇形封面堆叠。
struct SeriesCoverFan: View {
    let books: [Book]
    let images: [String: UIImage]
    let placeholderIcon: String

    private struct Placement {
        let xFactor: CGFloat
        let y: CGFloat
        let scale: CGFloat
        let rotation: Double
    }

    var body: some View {
        GeometryReader { geo in
            let coverWidth = min(152, max(112, geo.size.width * 0.39))
            let coverHeight = coverWidth * 1.45
            ZStack {
                ForEach(Array(books.enumerated()), id: \.element.id) { index, book in
                    let placement = placement(for: index)
                    cover(book, width: coverWidth, height: coverHeight)
                        .scaleEffect(placement.scale)
                        .rotationEffect(.degrees(placement.rotation))
                        .offset(x: coverWidth * placement.xFactor, y: placement.y)
                        .zIndex(Double(10 - index))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(height: 232)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("系列封面")
    }

    private func placement(for index: Int) -> Placement {
        switch index {
        case 0:
            return Placement(xFactor: 0, y: 0, scale: 1, rotation: 0)
        case 1:
            return Placement(xFactor: 0.56, y: 14, scale: 0.82, rotation: 7)
        case 2:
            return Placement(xFactor: -0.56, y: 14, scale: 0.82, rotation: -7)
        case 3:
            return Placement(xFactor: 0.84, y: 28, scale: 0.67, rotation: 12)
        default:
            return Placement(xFactor: -0.84, y: 28, scale: 0.67, rotation: -12)
        }
    }

    private func cover(_ book: Book, width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            if let image = images[book.fileHash] {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle().fill(Color(.secondarySystemBackground))
                VStack(spacing: 8) {
                    Image(systemName: placeholderIcon)
                        .font(.title)
                        .foregroundStyle(.secondary)
                    Text(book.title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 8)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.28), radius: 12, y: 8)
    }
}

/// 系列详情页网格中的封面卡片：底部渐变叠加书名。
struct SeriesBookTile: View {
    let book: Book

    var body: some View {
        Color.clear
            .aspectRatio(1 / 1.45, contentMode: .fit)
            .overlay {
                ZStack(alignment: .bottomLeading) {
                    ShelfCover(book: book, width: 150,
                               icon: book.contentKind == "comic" ? "photo" : "book.closed")
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        LinearGradient(colors: [.clear, Color.black.opacity(0.82)],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 84)
                    }
                    Text(book.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 7)
                        .padding(.bottom, 7)
                        .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
    }
}
