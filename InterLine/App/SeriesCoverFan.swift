import SwiftUI

/// 系列详情页顶部可左右滑动轮换的扇形封面堆叠。
struct SeriesCoverFan: View {
    let books: [Book]
    let placeholderIcon: String
    @Binding var currentIndex: Int
    @State private var settledPosition: CGFloat = 0
    @State private var dragOffset: CGFloat = 0
    @State private var dragAxis: DragAxis = .undecided

    private enum DragAxis: Equatable {
        case undecided, horizontal, vertical
    }

    var body: some View {
        GeometryReader { geo in
            let coverWidth = min(152, max(112, geo.size.width * 0.39))
            let coverHeight = coverWidth * 1.45
            let step = max(1, coverWidth * 0.9)
            let position = settledPosition - dragOffset / step
            SeriesCoverFanStage(
                books: books,
                placeholderIcon: placeholderIcon,
                coverWidth: coverWidth,
                coverHeight: coverHeight,
                position: position
            )
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .simultaneousGesture(dragGesture(step: step))
        }
        .frame(height: 232)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("系列封面")
        .sensoryFeedback(.selection, trigger: currentIndex)
        .onAppear {
            settledPosition = CGFloat(safeIndex)
        }
        .onChange(of: books.map(\.id)) { _, _ in
            dragOffset = 0
            dragAxis = .undecided
            let index = (currentIndex >= 0 && currentIndex < books.count) ? currentIndex : 0
            if index != currentIndex { currentIndex = index }
            settledPosition = CGFloat(index)
        }
    }

    private var safeIndex: Int {
        guard !books.isEmpty else { return 0 }
        return min(max(currentIndex, 0), books.count - 1)
    }

    private var settledIndex: Int {
        let count = books.count
        guard count > 0 else { return 0 }
        let rounded = Int(settledPosition.rounded())
        if count >= 5 { return ((rounded % count) + count) % count }
        return min(max(rounded, 0), count - 1)
    }

    private func dragGesture(step: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                let count = books.count
                guard count > 1 else { return }
                if dragAxis == .undecided {
                    let dx = abs(value.translation.width)
                    let dy = abs(value.translation.height)
                    guard max(dx, dy) >= 3 else { return }
                    dragAxis = dx > dy ? .horizontal : .vertical
                }
                guard dragAxis == .horizontal else { return }
                let pull = -value.translation.width / step
                let limited = limitedPull(pull, count: count)
                dragOffset = -limited * step
            }
            .onEnded { value in
                let count = books.count
                let axis = dragAxis
                dragAxis = .undecided
                guard count > 1, axis == .horizontal else {
                    dragOffset = 0
                    return
                }
                let pull = -value.translation.width / step
                let visualPull = limitedPull(pull, count: count)
                let predictedPull = -value.predictedEndTranslation.width / step
                var shift = 0
                if visualPull > 0.2 || (visualPull > 0.04 && predictedPull > 0.5) {
                    shift = 1
                } else if visualPull < -0.2 || (visualPull < -0.04 && predictedPull < -0.5) {
                    shift = -1
                }
                finishDrag(by: shift, count: count)
            }
    }

    /// 每次手势最多轮换一本，超出或到达边界时用阻尼收敛，避免快速甩动跳过多本。
    private func limitedPull(_ pull: CGFloat, count: Int) -> CGFloat {
        guard count > 1 else { return 0 }
        let maxForward: CGFloat
        let maxBackward: CGFloat
        if count >= 5 {
            maxForward = 1
            maxBackward = 1
        } else {
            let index = settledIndex
            maxForward = CGFloat(min(1, count - 1 - index))
            maxBackward = CGFloat(min(1, index))
        }
        if pull >= 0 {
            return softLimit(pull, limit: maxForward)
        }
        return -softLimit(-pull, limit: maxBackward)
    }

    private func softLimit(_ value: CGFloat, limit: CGFloat) -> CGFloat {
        guard value >= 0 else { return 0 }
        guard value > limit else { return value }
        let overflow = value - limit
        return limit + (1 - 1 / (overflow * 2.4 + 1)) * 0.26
    }

    private func finishDrag(by shift: Int, count: Int) {
        guard count > 0 else {
            dragOffset = 0
            return
        }
        let base = settledIndex
        let target = base + shift
        let resolved: Int
        let delta: Int
        if count >= 5 {
            resolved = ((target % count) + count) % count
            delta = shift
        } else {
            resolved = min(max(target, 0), count - 1)
            delta = resolved - base
        }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
            currentIndex = resolved
            settledPosition += CGFloat(delta)
            dragOffset = 0
        }
    }
}

/// 由单一连续的 position 驱动逐帧布局，保证松手回弹时封面位置、层级与透明度同步变化。
private struct SeriesCoverFanStage: View, Animatable {
    let books: [Book]
    let placeholderIcon: String
    let coverWidth: CGFloat
    let coverHeight: CGFloat
    var position: CGFloat

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    private static let xFactors: [CGFloat] = [0, 0.56, 0.84, 1.04]
    private static let lifts: [CGFloat] = [0, 14, 28, 42]
    private static let scales: [CGFloat] = [1, 0.82, 0.67, 0.55]
    private static let rotations: [CGFloat] = [0, 7, 12, 17]

    private struct Placement {
        let x: CGFloat
        let y: CGFloat
        let scale: CGFloat
        let rotation: Double
    }

    var body: some View {
        ZStack {
            ForEach(Array(books.enumerated()), id: \.element.id) { index, book in
                let offset = relativeOffset(for: index)
                if abs(offset) < 3.6 {
                    let placement = placement(for: offset)
                    let prominence = max(0, 1 - abs(offset) / 2.4)
                    cover(book, prominence: prominence)
                        .scaleEffect(placement.scale)
                        .rotationEffect(.degrees(placement.rotation))
                        .offset(x: placement.x, y: placement.y)
                        .opacity(opacity(for: offset))
                        .zIndex(Double(10 - abs(offset)))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func relativeOffset(for index: Int) -> CGFloat {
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
        let magnitude = min(abs(offset), 3)
        let sign: CGFloat = offset < 0 ? -1 : 1
        return Placement(
            x: coverWidth * sample(magnitude, Self.xFactors) * sign,
            y: sample(magnitude, Self.lifts),
            scale: sample(magnitude, Self.scales),
            rotation: Double(sample(magnitude, Self.rotations) * sign)
        )
    }

    private func opacity(for offset: CGFloat) -> Double {
        let magnitude = abs(offset)
        guard magnitude > 2 else { return 1 }
        return Double(max(0, 1 - (magnitude - 2) / 0.4))
    }

    /// 用 Catmull-Rom 风格的三次 Hermite 插值平滑连接整数档位，避免线性分段的速度突跳。
    private func sample(_ value: CGFloat, _ knots: [CGFloat]) -> CGFloat {
        let maxIndex = knots.count - 1
        let clamped = min(max(value, 0), CGFloat(maxIndex))
        let index = min(Int(clamped), maxIndex - 1)
        let t = clamped - CGFloat(index)
        let p0 = knots[index]
        let p1 = knots[index + 1]
        let m0 = index == 0 ? p1 - p0 : (knots[index + 1] - knots[index - 1]) / 2
        let m1 = index + 1 == maxIndex ? p1 - p0 : (knots[index + 2] - knots[index]) / 2
        let t2 = t * t
        let t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * p0
            + (t3 - 2 * t2 + t) * m0
            + (-2 * t3 + 3 * t2) * p1
            + (t3 - t2) * m1
    }

    private func cover(_ book: Book, prominence: CGFloat) -> some View {
        ShelfCover(book: book, width: 150, icon: placeholderIcon)
            .frame(width: coverWidth, height: coverHeight)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(Double(0.18 + 0.14 * prominence)),
                    radius: 8 + 6 * prominence, y: 4 + 4 * prominence)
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
