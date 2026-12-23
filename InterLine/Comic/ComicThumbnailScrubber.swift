import SwiftUI
import UIKit

/// 漫画底部缩略图胶片进度条：均匀采样整本漫画页面作为背景胶片，当前页以高亮缩略图浮于其上；
/// 支持左右拖动实时预览跳转、点按胶片任意位置直达、轻点当前高亮缩略图输入目标页码。
struct ComicThumbnailScrubber: View {
    let source: ComicPageSource
    let currentPage: Int
    let progress: Double
    let mirrored: Bool
    let pageLabel: (Int) -> String
    let onSelectPage: (Int) -> Void
    let onTapJump: () -> Void
    let onAdjust: (Bool) -> Void

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.displayScale) private var displayScale
    @State private var stripThumbs: [Int: UIImage] = [:]
    @State private var activeThumb: (page: Int, image: UIImage)?
    @State private var scrubPage: Int?
    @State private var isDragging = false

    private var count: Int { max(source.pageCount, 1) }
    private var maxIndex: Int { max(count - 1, 0) }
    private var isCompact: Bool { verticalSizeClass == .compact }
    private var barHeight: CGFloat { isCompact ? 44 : 54 }
    private var stripHeight: CGFloat { isCompact ? 28 : 34 }
    private var thumbWidth: CGFloat { isCompact ? 26 : 32 }
    private var thumbHeight: CGFloat { isCompact ? 36 : 44 }

    private var displayedPage: Int {
        scrubPage ?? min(max(currentPage, 0), maxIndex)
    }

    private var displayFraction: Double {
        if let scrubPage {
            return maxIndex > 0 ? Double(scrubPage) / Double(maxIndex) : 0
        }
        return min(1, max(0, progress))
    }

    static func sampledPages(count: Int, slots: Int, mirrored: Bool) -> [Int] {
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

    var body: some View {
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
                    let bubbleHalfWidth: CGFloat = 76
                    let rawX = horizontalInset + thumbCenterX
                    let clampedX = min(max(rawX, bubbleHalfWidth), max(bubbleHalfWidth, capsuleWidth - bubbleHalfWidth))
                    Text(pageLabel(scrubPage))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background {
                            Capsule()
                                .fill(.regularMaterial)
                                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                        }
                        .position(x: clampedX, y: -24)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .frame(width: capsuleWidth, height: barHeight)
            .task(id: "\(count)-\(slotCount)-\(mirrored)") {
                await loadFilmstrip(pages: pages)
            }
        }
        .frame(height: barHeight)
        .task(id: displayedPage) {
            await loadActiveThumbnail(for: displayedPage)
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
        let image = source.cachedThumbnail(at: page)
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
        if let cached = source.cachedThumbnail(at: page) {
            activeThumb = (page, cached)
            return
        }
        let maxPixel = Int((thumbHeight * displayScale * 1.2).rounded(.up))
        if let image = await source.thumbnail(at: page, maxPixelSize: maxPixel), !Task.isCancelled {
            activeThumb = (page, image)
        }
    }
}
