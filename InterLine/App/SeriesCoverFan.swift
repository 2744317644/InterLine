import SwiftUI

/// 系列详情页顶部可左右滑动轮换的扇形封面堆叠。
struct SeriesCoverFan: View {
    let books: [Book]
    let placeholderIcon: String
    @Binding var currentIndex: Int
    var onTapCenter: (() -> Void)? = nil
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
            .simultaneousGesture(centerTapGesture(in: geo.size, coverWidth: coverWidth, coverHeight: coverHeight))
        }
        .frame(height: 232)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("系列封面")
        .accessibilityValue(accessibilityValue)
        .accessibilityAdjustableAction { direction in
            adjustIndex(direction == .increment ? 1 : -1)
        }
        .sensoryFeedback(.selection, trigger: currentIndex)
        .onAppear {
            settledPosition = CGFloat(safeIndex)
        }
        .onChange(of: currentIndex) { _, newValue in
            // 外部定位（如默认定位到上次阅读卷）时同步舞台；拖动落位自身已同步则跳过。
            guard dragAxis == .undecided, !books.isEmpty else { return }
            let settled = Int(settledPosition.rounded())
            let count = books.count
            let normalized = ((settled % count) + count) % count
            if normalized != newValue {
                settledPosition = CGFloat(newValue)
                dragOffset = 0
            }
        }
        .onChange(of: books.map(\.id)) { _, _ in
            dragOffset = 0
            dragAxis = .undecided
            let index = (currentIndex >= 0 && currentIndex < books.count) ? currentIndex : 0
            if index != currentIndex { currentIndex = index }
            settledPosition = CGFloat(index)
        }
    }

    private var accessibilityValue: String {
        guard !books.isEmpty else { return "" }
        return "\(books[safeIndex].title)，第 \(safeIndex + 1) 卷，共 \(books.count) 卷"
    }

    private func adjustIndex(_ delta: Int) {
        let count = books.count
        guard count > 1 else { return }
        let next = (safeIndex + delta + count) % count
        withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
            currentIndex = next
            settledPosition = CGFloat(next)
            dragOffset = 0
        }
    }

    /// 只有点在中央封面范围内才触发阅读，避免误点两侧封面。
    private func centerTapGesture(in size: CGSize, coverWidth: CGFloat, coverHeight: CGFloat) -> some Gesture {
        SpatialTapGesture().onEnded { event in
            guard let onTapCenter else { return }
            let inCenter = abs(event.location.x - size.width / 2) <= coverWidth / 2
                && abs(event.location.y - size.height / 2) <= coverHeight / 2
            if inCenter { onTapCenter() }
        }
    }

    private var safeIndex: Int {
        guard !books.isEmpty else { return 0 }
        return min(max(currentIndex, 0), books.count - 1)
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
                dragOffset = -constrainedPull(pull, count: count) * step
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
                let predictedPull = -value.predictedEndTranslation.width / step
                finishDrag(pull: pull, predictedPull: predictedPull, count: count)
            }
    }

    /// 可连续滑过多本；只有非循环模式到达首尾时施加边缘阻尼。
    private func constrainedPull(_ pull: CGFloat, count: Int) -> CGFloat {
        guard count > 1 else { return 0 }
        if count >= 5 { return pull }
        let base = Int(settledPosition.rounded())
        let lower = CGFloat(-base)
        let upper = CGFloat(count - 1 - base)
        if pull < lower { return lower - rubberBand(lower - pull) }
        if pull > upper { return upper + rubberBand(pull - upper) }
        return pull
    }

    private func rubberBand(_ overflow: CGFloat) -> CGFloat {
        guard overflow > 0 else { return 0 }
        return (1 - 1 / (overflow * 2.4 + 1)) * 0.32
    }

    private func finishDrag(pull: CGFloat, predictedPull: CGFloat, count: Int) {
        guard count > 0 else {
            dragOffset = 0
            return
        }
        let base = settledPosition
        let currentPosition = base + constrainedPull(pull, count: count)
        let projected = base + constrainedPull(predictedPull, count: count)
        let rawTarget = Int(projected.rounded())
        let targetPosition: CGFloat
        let resolvedIndex: Int
        if count >= 5 {
            targetPosition = CGFloat(rawTarget)
            resolvedIndex = ((rawTarget % count) + count) % count
        } else {
            let target = min(max(rawTarget, 0), count - 1)
            targetPosition = CGFloat(target)
            resolvedIndex = target
        }
        let distance = abs(targetPosition - currentPosition)
        let response = min(0.55, 0.3 + 0.06 * distance)
        withAnimation(.spring(response: response, dampingFraction: 0.86)) {
            currentIndex = resolvedIndex
            settledPosition = targetPosition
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

    private struct Slot: Identifiable {
        let book: Book
        let offset: CGFloat
        var id: UUID { book.id }
    }

    private struct Placement {
        let x: CGFloat
        let y: CGFloat
        let scale: CGFloat
        let rotation: Double
    }

    var body: some View {
        ZStack {
            ForEach(slots) { slot in
                let offset = slot.offset
                let placement = placement(for: offset)
                cover(slot.book)
                    .scaleEffect(placement.scale)
                    .rotationEffect(.degrees(placement.rotation))
                    .offset(x: placement.x, y: placement.y)
                    .opacity(opacity(for: offset))
                    .zIndex(Double(10 - abs(offset)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 只保留当前档位附近的少量封面，避免每帧遍历整条系列。
    private var slots: [Slot] {
        let count = books.count
        guard count > 0 else { return [] }
        if count >= 5 {
            let center = Int(position.rounded())
            let span = min(count, 7)
            let lower = center - span / 2
            return (lower..<(lower + span)).map { raw in
                let index = ((raw % count) + count) % count
                return Slot(book: books[index], offset: CGFloat(raw) - position)
            }
        }
        return books.enumerated().map { index, book in
            Slot(book: book, offset: CGFloat(index) - position)
        }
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

    private func cover(_ book: Book) -> some View {
        ShelfCover(book: book, width: 150, icon: placeholderIcon)
            .frame(width: coverWidth, height: coverHeight)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.24), radius: 9, y: 5)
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
                        .padding(.bottom, 12)
                        .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                }
                .overlay { ShelfCoverBadges(book: book, progressAlignment: .topTrailing) }
                .overlay(alignment: .bottom) {
                    let progress = min(1, max(0, book.totalProgression))
                    if progress > 0.005, book.readingStatus != .finished {
                        GeometryReader { geo in
                            Capsule()
                                .fill(.white.opacity(0.85))
                                .frame(width: max(3, (geo.size.width - 14) * progress), height: 3)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                                .padding(.horizontal, 7)
                                .padding(.bottom, 5)
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
    }
}
