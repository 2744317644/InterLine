import SwiftUI
import UIKit
import InterLineCore

/// 漫画底部缩略图胶片进度条：均匀采样整本漫画页面作为背景胶片，当前页以高亮缩略图浮于其上；
/// 支持左右拖动实时预览跳转、点按胶片任意位置直达、轻点当前高亮缩略图输入目标页码。
public struct ComicThumbnailScrubber: View {
    public let source: ComicPageSource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public let currentPage: Int
    public let progress: Double
    public let mirrored: Bool
    public let pageLabel: (Int) -> String
    public let onSelectPage: (Int) -> Void
    public let onTapJump: () -> Void
    public let onAdjust: (Bool) -> Void
    /// 拖动预览要展示的页面：对开模式下为两页。
    public var previewPages: (Int) -> [Int] = { [$0] }

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.displayScale) private var displayScale
    @State private var stripThumbs: [Int: UIImage] = [:]
    @State private var activeThumb: (page: Int, image: UIImage)?
    @State private var scrubPage: Int?
    @State private var isDragging = false
    @State private var previewThumbs: [Int: UIImage] = [:]
    @State private var previewCardWidth: CGFloat = 0

    private var count: Int { max(source.pageCount, 1) }
    private var maxIndex: Int { max(count - 1, 0) }
    private var isCompact: Bool { verticalSizeClass == .compact }
    private var barHeight: CGFloat { isCompact ? 44 : 54 }
    private var stripHeight: CGFloat { isCompact ? 28 : 34 }
    private var thumbWidth: CGFloat { isCompact ? 26 : 32 }
    private var thumbHeight: CGFloat { isCompact ? 36 : 44 }
    private var previewImageHeight: CGFloat { isCompact ? 120 : 180 }
    private var previewCardHeight: CGFloat { previewImageHeight + 38 }
    private var previewKey: [Int] { scrubPage.map { previewPages($0) } ?? [] }
    private var previewMinPixel: Int { Int((previewImageHeight * displayScale * 1.6).rounded(.up)) }
    private var activeMinPixel: Int { Int((thumbHeight * displayScale * 1.2).rounded(.up)) }

    private var displayedPage: Int {
        scrubPage ?? min(max(currentPage, 0), maxIndex)
    }

    private var displayFraction: Double {
        if let scrubPage {
            return maxIndex > 0 ? Double(scrubPage) / Double(maxIndex) : 0
        }
        return min(1, max(0, progress))
    }

    public static func sampledPages(count: Int, slots: Int, mirrored: Bool) -> [Int] {
        guard count > 0, slots > 0 else { return [] }
        let actual = min(count, slots)
        let indices: [Int]
        if actual == 1 {
            indices = [0]
        } else {
            indices = (0..<actual).map { idx in
                Int((Double(idx) * Double(count - 1) / Double(actual - 1)).rounded())
            }
        }
        return mirrored ? indices.reversed() : indices
    }

    public var body: some View {
        GeometryReader { proxy in
            let capsuleWidth = max(1, proxy.size.width)
            let horizontalInset: CGFloat = isCompact ? 16 : 20
            let trackWidth = max(1, capsuleWidth - horizontalInset * 2)
            let slotCount = max(1, min(count, Int((trackWidth / 24).rounded(.down))))
            let pages = Self.sampledPages(count: count, slots: slotCount, mirrored: mirrored)
            let visualFraction = CGFloat(mirrored ? 1 - displayFraction : displayFraction)
            let travel = max(0, trackWidth - thumbWidth)
            let thumbCenterX = thumbWidth / 2 + visualFraction * travel

            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    filmstrip(pages: pages, trackWidth: trackWidth)
                        .frame(width: trackWidth, height: stripHeight)
                        .frame(maxHeight: .infinity)

                    activeThumbView(page: displayedPage, sampled: pages)
                        .position(x: thumbCenterX, y: barHeight / 2)
                }
                .frame(width: trackWidth, height: barHeight)
                .padding(.horizontal, horizontalInset)
                .toolbarGlass(in: Capsule())
                .contentShape(Capsule())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let moved = abs(value.translation.width)
                            if !isDragging, moved > 6 {
                                isDragging = true
                            }
                            if isDragging {
                                let trackX = value.location.x - horizontalInset
                                scrubPage = pageIndex(at: trackX, trackWidth: trackWidth)
                            }
                        }
                        .onEnded { value in
                            let trackX = value.location.x - horizontalInset
                            if isDragging {
                                let target = pageIndex(at: trackX, trackWidth: trackWidth)
                                isDragging = false
                                scrubPage = nil
                                onSelectPage(target)
                            } else {
                                if abs(trackX - thumbCenterX) <= thumbWidth * 0.75 {
                                    onTapJump()
                                } else {
                                    onSelectPage(pageIndex(at: trackX, trackWidth: trackWidth))
                                }
                            }
                        }
                )

                if let scrubPage {
                    previewCard(page: scrubPage, x: horizontalInset + thumbCenterX, capsuleWidth: capsuleWidth)
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86), value: scrubPage != nil)
            .frame(width: capsuleWidth, height: barHeight)
            .task(id: "\(count)-\(slotCount)-\(mirrored)") {
                await loadFilmstrip(pages: pages)
            }
        }
        .frame(height: barHeight)
        .task(id: displayedPage) {
            await loadActiveThumbnail(for: displayedPage)
        }
        .task(id: previewKey) {
            guard let scrubPage else { return }
            await loadPreviewThumbnails(for: previewPages(scrubPage))
        }
        .appSensoryFeedback(.selection, trigger: scrubPage) { _, new in new != nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("页面缩略图进度条")
        .accessibilityValue(pageLabel(displayedPage))
        .accessibilityHint("左右拖动切换页码，轻点当前缩略图可输入目标页码")
        .accessibilityAction { onTapJump() }
        .accessibilityAdjustableAction { direction in
            onAdjust(direction == .increment)
        }
    }

    private func filmstrip(pages: [Int], trackWidth: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return HStack(spacing: 0) {
            ForEach(Array(pages.enumerated()), id: \.offset) { _, page in
                let image = source.cachedThumbnail(at: page) ?? stripThumbs[page]
                ZStack {
                    Color(.tertiarySystemFill)
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            }
        }
        .frame(width: trackWidth, height: stripHeight)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
    }

    private func activeThumbView(page: Int, sampled: [Int]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let image = source.cachedThumbnail(at: page, minPixelSize: activeMinPixel)
            ?? (activeThumb?.page == page ? activeThumb?.image : nil)
            ?? nearestSampledImage(for: page, in: sampled)
        return ZStack {
            Color(.secondarySystemBackground)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: thumbWidth, height: thumbHeight)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white, lineWidth: 1.5))
        .background {
            shape
                .fill(Color(.secondarySystemBackground))
                .shadow(color: .black.opacity(0.32), radius: 4, y: 1)
        }
    }

    private func nearestSampledImage(for page: Int, in sampled: [Int]) -> UIImage? {
        var best: (distance: Int, image: UIImage)?
        for candidate in sampled {
            guard let img = source.cachedThumbnail(at: candidate) ?? stripThumbs[candidate] else { continue }
            let dist = abs(candidate - page)
            if best == nil || dist < best!.distance {
                best = (dist, img)
            }
        }
        return best?.image
    }

    /// 拖动时浮在胶片条上方的页面预览：对开模式并排显示两页，下方标注页码。
    private func previewCard(page: Int, x: CGFloat, capsuleWidth: CGFloat) -> some View {
        let pages = previewPages(page)
        let ordered = mirrored ? Array(pages.reversed()) : pages
        let half = previewCardWidth / 2
        let clampedX = min(max(x, half), max(half, capsuleWidth - half))
        return VStack(spacing: 6) {
            HStack(spacing: 3) {
                ForEach(ordered, id: \.self) { item in
                    previewImage(for: item)
                }
            }
            HStack(spacing: 14) {
                ForEach(ordered, id: \.self) { item in
                    Text("第 \(item + 1) 页")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .padding(8)
        .frame(height: previewCardHeight)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { previewCardWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, newValue in previewCardWidth = newValue }
            }
        }
        .position(x: clampedX, y: -(10 + previewCardHeight / 2))
        .allowsHitTesting(false)
        .transition(.opacity.combined(with: .scale(scale: 0.94)))
    }

    private func previewImage(for page: Int) -> some View {
        let image = source.cachedThumbnail(at: page, minPixelSize: previewMinPixel) ?? previewThumbs[page]
        return Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(height: previewImageHeight)
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(.secondarySystemBackground))
                    .frame(width: previewImageHeight * 0.7, height: previewImageHeight)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    @MainActor
    private func loadPreviewThumbnails(for pages: [Int]) async {
        let maxPixel = previewMinPixel
        for page in pages {
            guard !Task.isCancelled else { return }
            if source.cachedThumbnail(at: page, minPixelSize: maxPixel) != nil || previewThumbs[page] != nil { continue }
            if let image = await source.thumbnail(at: page, maxPixelSize: maxPixel), !Task.isCancelled {
                previewThumbs[page] = image
            }
        }
    }

    private func pageIndex(at x: CGFloat, trackWidth: CGFloat) -> Int {
        guard maxIndex > 0 else { return 0 }
        let travel = max(1, trackWidth - thumbWidth)
        let visual = min(1, max(0, (x - thumbWidth / 2) / travel))
        let fraction = mirrored ? (1 - visual) : visual
        return min(maxIndex, max(0, Int((Double(fraction) * Double(maxIndex)).rounded())))
    }

    @MainActor
    private func loadFilmstrip(pages: [Int]) async {
        let maxPixel = Int((max(stripHeight, thumbHeight) * displayScale).rounded(.up))
        for page in pages {
            guard !Task.isCancelled else { return }
            if source.cachedThumbnail(at: page) != nil || stripThumbs[page] != nil { continue }
            if let image = await source.thumbnail(at: page, maxPixelSize: maxPixel), !Task.isCancelled {
                stripThumbs[page] = image
            }
        }
    }

    @MainActor
    private func loadActiveThumbnail(for page: Int) async {
        let maxPixel = activeMinPixel
        if let cached = source.cachedThumbnail(at: page, minPixelSize: maxPixel) {
            activeThumb = (page, cached)
            return
        }
        if let image = await source.thumbnail(at: page, maxPixelSize: maxPixel), !Task.isCancelled {
            activeThumb = (page, image)
        }
    }

    public init(
        source: ComicPageSource,
        currentPage: Int,
        progress: Double,
        mirrored: Bool,
        pageLabel: @escaping (Int) -> String,
        onSelectPage: @escaping (Int) -> Void,
        onTapJump: @escaping () -> Void,
        onAdjust: @escaping (Bool) -> Void,
        previewPages: @escaping (Int) -> [Int] = { [$0] }
    ) {
        self.source = source
        self.currentPage = currentPage
        self.progress = progress
        self.mirrored = mirrored
        self.pageLabel = pageLabel
        self.onSelectPage = onSelectPage
        self.onTapJump = onTapJump
        self.onAdjust = onAdjust
        self.previewPages = previewPages
    }
}

/// 纵向滚动模式右侧竖向胶卷缩略图栏（1:1 复刻 Apple Books 固定版式右侧竖条缩略图）：
/// 均匀采样全本漫画页面从上到下排布，当前页高亮框实时跟随，支持点击或上下拖动实时跳转。
public struct ComicVerticalFilmstripSidebar: View {
    public let source: ComicPageSource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public let currentPage: Int
    public let progress: Double
    public let onSelectPage: (Int) -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var stripThumbs: [Int: UIImage] = [:]
    @State private var activeThumb: (page: Int, image: UIImage)?
    @State private var scrubPage: Int?
    @State private var isDragging = false

    private let stripWidth: CGFloat = 42
    private let thumbHeight: CGFloat = 54
    private var activeMinPixel: Int { Int((thumbHeight * displayScale * 1.6).rounded(.up)) }

    private var count: Int { max(source.pageCount, 1) }
    private var maxIndex: Int { max(count - 1, 0) }
    private var displayedPage: Int { scrubPage ?? min(max(currentPage, 0), maxIndex) }
    private var displayFraction: Double {
        if let scrubPage {
            return maxIndex > 0 ? Double(scrubPage) / Double(maxIndex) : 0
        }
        return min(1, max(0, progress))
    }

    public var body: some View {
        GeometryReader { proxy in
            let verticalInset: CGFloat = 10
            let trackHeight = max(thumbHeight, proxy.size.height - verticalInset * 2)
            let slotCount = max(1, min(count, Int((trackHeight / 48).rounded(.down))))
            let pages = ComicThumbnailScrubber.sampledPages(count: count, slots: slotCount, mirrored: false)
            let travel = max(0, trackHeight - thumbHeight)
            let thumbCenterY = thumbHeight / 2 + CGFloat(displayFraction) * travel

            ZStack(alignment: .top) {
                verticalFilmstrip(pages: pages, trackHeight: trackHeight)
                    .frame(width: stripWidth, height: trackHeight)

                activeIndicator(page: displayedPage)
                    .position(x: stripWidth / 2, y: thumbCenterY)
            }
            .frame(width: stripWidth, height: trackHeight)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let target = pageIndex(at: value.location.y, trackHeight: trackHeight)
                        if !isDragging {
                            isDragging = true
                        }
                        if scrubPage != target {
                            scrubPage = target
                            onSelectPage(target)
                        }
                    }
                    .onEnded { value in
                        let target = pageIndex(at: value.location.y, trackHeight: trackHeight)
                        isDragging = false
                        scrubPage = nil
                        onSelectPage(target)
                    }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.vertical, verticalInset)
            .task(id: pages) {
                await loadFilmstrip(pages: pages)
            }
            .task(id: displayedPage) {
                await loadActiveThumbnail(for: displayedPage)
            }
        }
        .frame(width: 60)
        .appSensoryFeedback(.impact(weight: .light), trigger: isDragging) { _, active in active }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("纵向缩略图进度条")
        .accessibilityValue("第 \(displayedPage + 1) 页，共 \(count) 页")
    }

    private func verticalFilmstrip(pages: [Int], trackHeight: CGFloat) -> some View {
        let slotHeight = trackHeight / CGFloat(max(pages.count, 1))
        return VStack(spacing: 0) {
            ForEach(Array(pages.enumerated()), id: \.offset) { item in
                let page = item.element
                let image = source.cachedThumbnail(at: page) ?? stripThumbs[page]
                ZStack {
                    Color.white.opacity(0.08)
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    }
                }
                .frame(width: stripWidth, height: slotHeight)
                .clipped()
                .overlay(alignment: .bottom) {
                    if item.offset < pages.count - 1 {
                        Rectangle()
                            .fill(Color.black.opacity(0.18))
                            .frame(height: 0.5)
                    }
                }
            }
        }
        .background(Color.white.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.5)
        }
    }

    private func activeIndicator(page: Int) -> some View {
        let image = source.cachedThumbnail(at: page, minPixelSize: activeMinPixel)
            ?? (activeThumb?.page == page ? activeThumb?.image : nil)
            ?? stripThumbs[page]
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)

        return ZStack {
            Color(.secondarySystemBackground)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            }
        }
        .frame(width: stripWidth + 4, height: thumbHeight)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color.white, lineWidth: 2)
        }
        .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
        .scaleEffect(isDragging ? 1.08 : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isDragging)
    }

    private func pageIndex(at y: CGFloat, trackHeight: CGFloat) -> Int {
        guard maxIndex > 0 else { return 0 }
        let travel = max(1, trackHeight - thumbHeight)
        let fraction = min(1, max(0, (y - thumbHeight / 2) / travel))
        return min(maxIndex, max(0, Int((Double(fraction) * Double(maxIndex)).rounded())))
    }

    @MainActor
    private func loadFilmstrip(pages: [Int]) async {
        let maxPixel = Int((thumbHeight * displayScale * 1.4).rounded(.up))
        for page in pages {
            guard !Task.isCancelled else { return }
            if source.cachedThumbnail(at: page) != nil || stripThumbs[page] != nil { continue }
            if let image = await source.thumbnail(at: page, maxPixelSize: maxPixel), !Task.isCancelled {
                stripThumbs[page] = image
            }
        }
    }

    @MainActor
    private func loadActiveThumbnail(for page: Int) async {
        let maxPixel = activeMinPixel
        if let cached = source.cachedThumbnail(at: page, minPixelSize: maxPixel) {
            activeThumb = (page, cached)
            return
        }
        if let image = await source.thumbnail(at: page, maxPixelSize: maxPixel), !Task.isCancelled {
            activeThumb = (page, image)
        }
    }

    public init(
        source: ComicPageSource,
        currentPage: Int,
        progress: Double,
        onSelectPage: @escaping (Int) -> Void
    ) {
        self.source = source
        self.currentPage = currentPage
        self.progress = progress
        self.onSelectPage = onSelectPage
    }
}
