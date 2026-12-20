import SwiftUI

/// 系列详情页顶部可左右滑动轮换的扇形封面堆叠。
struct SeriesCoverFan: View {
    let books: [Book]
    let placeholderIcon: String
    @Binding var currentIndex: Int
    @State private var dragOffset: CGFloat = 0
    @State private var isHorizontalDrag = false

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
            let step = max(1, coverWidth * 0.9)
            let position = CGFloat(safeIndex) - dragOffset / step
            ZStack {
                ForEach(Array(books.enumerated()), id: \.element.id) { index, book in
                    let offset = relativeOffset(for: index, position: position)
                    if abs(offset) < 2.4 {
                        let placement = placement(for: offset)
                        cover(book, width: coverWidth, height: coverHeight)
                            .scaleEffect(placement.scale)
                            .rotationEffect(.degrees(placement.rotation))
                            .offset(x: coverWidth * placement.xFactor, y: placement.y)
                            .opacity(opacity(for: offset))
                            .zIndex(Double(10 - abs(offset)))
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .simultaneousGesture(dragGesture(step: step, count: books.count))
        }
        .frame(height: 232)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("系列封面")
        .onChange(of: books.map(\.id)) { _, _ in
            dragOffset = 0
            isHorizontalDrag = false
            if currentIndex >= books.count { currentIndex = 0 }
        }
    }

    private var safeIndex: Int {
        guard !books.isEmpty else { return 0 }
        return min(max(currentIndex, 0), books.count - 1)
    }

    private func relativeOffset(for index: Int, position: CGFloat) -> CGFloat {
        let count = books.count
        guard count > 0 else { return 0 }
        if count >= 5 {
            var value = (CGFloat(index) - position).truncatingRemainder(dividingBy: CGFloat(count))
            if value > CGFloat(count) / 2 { value -= CGFloat(count) }
            if value < -CGFloat(count) / 2 { value += CGFloat(count) }
            return value
        }
        return CGFloat(index) - position
    }

    private func placement(for offset: CGFloat) -> Placement {
        let distance = max(-2, min(2, offset))
        let magnitude = abs(distance)
        let sign: CGFloat = distance < 0 ? -1 : 1
        let xFactor: CGFloat
        let y: CGFloat
        let scale: CGFloat
        let rotation: CGFloat
        if magnitude <= 1 {
            xFactor = 0.56 * magnitude
            y = 14 * magnitude
            scale = 1 - 0.18 * magnitude
            rotation = 7 * magnitude
        } else {
            let t = magnitude - 1
            xFactor = 0.56 + 0.28 * t
            y = 14 + 14 * t
            scale = 0.82 - 0.15 * t
            rotation = 7 + 5 * t
        }
        return Placement(
            xFactor: xFactor * sign,
            y: y,
            scale: scale,
            rotation: Double(rotation * sign)
        )
    }

    private func opacity(for offset: CGFloat) -> Double {
        let magnitude = abs(offset)
        guard magnitude > 2 else { return 1 }
        return Double(max(0, 1 - (magnitude - 2) / 0.4))
    }

    private func cover(_ book: Book, width: CGFloat, height: CGFloat) -> some View {
        ShelfCover(book: book, width: 150, icon: placeholderIcon)
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.28), radius: 12, y: 8)
    }

    private func dragGesture(step: CGFloat, count: Int) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                guard count > 1 else { return }
                if !isHorizontalDrag {
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    isHorizontalDrag = true
                }
                dragOffset = value.translation.width
            }
            .onEnded { value in
                guard count > 1, isHorizontalDrag else {
                    dragOffset = 0
                    isHorizontalDrag = false
                    return
                }
                isHorizontalDrag = false
                let shift = Int((-value.predictedEndTranslation.width / step).rounded())
                finishDrag(by: shift, count: count)
            }
    }

    private func finishDrag(by shift: Int, count: Int) {
        guard count > 0 else {
            dragOffset = 0
            return
        }
        let target = safeIndex + shift
        let resolved: Int
        if count >= 5 {
            resolved = ((target % count) + count) % count
        } else {
            resolved = min(max(target, 0), count - 1)
        }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
            currentIndex = resolved
            dragOffset = 0
        }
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
