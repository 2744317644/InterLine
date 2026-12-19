import SwiftData
import SwiftUI
import UIKit

/// 漫画阅读入口：按格式构建 ComicPageSource（PDF / MOBI / EPUB 图片包），失败展示原因。
struct ComicReaderScreen: View {
    let book: Book

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var viewModel: ComicReaderViewModel?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let viewModel {
                ComicReaderContent(viewModel: viewModel)
            } else if let errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("打开失败")
                        .font(.headline)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Button("返回") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView("打开中…")
            }
        }
        .task {
            guard viewModel == nil, errorMessage == nil else { return }
            do {
                let source = try await Self.makePageSource(for: book)
                viewModel = ComicReaderViewModel(book: book, source: source, context: context)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private static func makePageSource(for book: Book) async throws -> ComicPageSource {
        let fileURL = BookStorage.fileURL(forHash: book.fileHash, fileFormat: book.fileFormat)
        switch book.fileFormat.lowercased() {
        case "pdf":
            guard let source = PDFComicPageSource(fileURL: fileURL), source.pageCount > 0 else {
                throw ComicImportError.invalidPDF
            }
            return source
        case "mobi":
            let dir = try BookStorage.ensureComicPagesDirectory(forHash: book.fileHash)
            let existing = ImageDirectoryComicPageSource(directory: dir)
            if existing.pageCount > 0 { return existing }
            _ = try MOBIImageExtractor.extract(from: fileURL, cacheDirectory: dir)
            let source = ImageDirectoryComicPageSource(directory: dir)
            guard source.pageCount > 0 else { throw MOBIError.noImages }
            return source
        case "epub":
            let dir = try BookStorage.ensureComicPagesDirectory(forHash: book.fileHash)
            let existing = ImageDirectoryComicPageSource(directory: dir)
            if existing.pageCount > 0 { return existing }
            _ = try EPUBImageExtractor.extractImages(from: fileURL, cacheDirectory: dir)
            let source = ImageDirectoryComicPageSource(directory: dir)
            guard source.pageCount > 0 else { throw EPUBComicError.noImages }
            return source
        default:
            throw ComicImportError.unsupportedFormat
        }
    }
}

private struct ComicReaderContent: View {
    @ObservedObject var viewModel: ComicReaderViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var settingsStore = ComicSettingsStore()
    @State private var isSettingsPresented = false
    @State private var isChromeVisible = true

    private var settings: ComicReaderSettings { settingsStore.settings }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            GeometryReader { geo in
                pageContent(size: geo.size)
            }
            .ignoresSafeArea()

            if isChromeVisible {
                chrome
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(!isChromeVisible)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                viewModel.flush()
            }
        }
        .onDisappear {
            viewModel.flush()
        }
        .sheet(isPresented: $isSettingsPresented) {
            ComicSettingsView(settingsStore: settingsStore)
        }
    }

    @ViewBuilder
    private func pageContent(size: CGSize) -> some View {
        switch settings.layout {
        case .single, .doublePage:
            ComicPagedView(
                viewModel: viewModel,
                settings: settings,
                size: size,
                onToggleChrome: toggleChrome
            )
        case .vertical:
            ComicVerticalView(
                viewModel: viewModel,
                settings: settings,
                size: size,
                onToggleChrome: toggleChrome
            )
        }
    }

    private func toggleChrome() {
        withAnimation(.easeInOut(duration: 0.2)) {
            isChromeVisible.toggle()
        }
    }

    private var chrome: some View {
        VStack {
            HStack(spacing: 16) {
                Button {
                    viewModel.flush()
                    dismiss()
                } label: {
                    Image(systemName: "chevron.backward")
                }
                Text(viewModel.book.title)
                    .font(.subheadline)
                    .lineLimit(1)
                Spacer()
                Text("\(viewModel.currentPageIndex + 1) / \(max(viewModel.pageCount, 1))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    isSettingsPresented = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(.regularMaterial)

            Spacer()

            VStack(spacing: 4) {
                Slider(
                    value: Binding(
                        get: { Double(viewModel.currentPageIndex) },
                        set: { newValue in
                            viewModel.setPage(Int(newValue.rounded()))
                        }
                    ),
                    in: 0 ... Double(max(viewModel.pageCount - 1, 1))
                )
                .environment(\.layoutDirection, settings.rightToLeft ? .rightToLeft : .leftToRight)
                .disabled(viewModel.pageCount <= 1)

                Text("\(viewModel.currentPageIndex + 1) / \(max(viewModel.pageCount, 1))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.regularMaterial)
        }
        .transition(.opacity)
    }
}

// MARK: - 单页 / 双页对开（支持缩放、横滑、RTL、热区）

private struct ComicPagedView: View {
    @ObservedObject var viewModel: ComicReaderViewModel
    let settings: ComicReaderSettings
    let size: CGSize
    let onToggleChrome: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var zoomScale: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    @State private var panOffset: CGSize = .zero
    @State private var dragTranslation: CGSize = .zero
    @State private var dragAxisLocked: Bool?

    private var pageCount: Int { viewModel.pageCount }
    private var isDouble: Bool { settings.layout == .doublePage }
    private var rtl: Bool { settings.rightToLeft }
    private var canZoom: Bool { !isDouble }
    private var pages: [Int] { spreadPages(for: viewModel.currentPageIndex) }

    var body: some View {
        Group {
            if pageCount == 0 {
                Text("没有可显示的页面")
                    .foregroundStyle(.secondary)
            } else {
                pagedContent
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .clipped()
        .gesture(dragGesture)
        .simultaneousGesture(magnifyGesture)
        .simultaneousGesture(tapGesture)
        .onAppear { prefetchNeighbors() }
        .onChange(of: viewModel.currentPageIndex) { _, _ in
            resetZoom()
            prefetchNeighbors()
        }
        .onChange(of: settings.layout) { _, _ in
            resetZoom()
            prefetchNeighbors()
        }
        .onChange(of: settings.rightToLeft) { _, _ in
            resetZoom()
        }
    }

    @ViewBuilder
    private var pagedContent: some View {
        if isDouble {
            HStack(spacing: 2) {
                ForEach(pages, id: \.self) { index in
                    ComicPageImageView(
                        source: viewModel.source,
                        index: index,
                        targetSize: CGSize(width: size.width / 2 * displayScale, height: size.height * displayScale)
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(index)
                }
            }
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
            .frame(width: size.width, height: size.height)
            .offset(x: dragTranslation.width)
        } else {
            let index = viewModel.currentPageIndex
            ComicPageImageView(
                source: viewModel.source,
                index: index,
                targetSize: CGSize(width: size.width * displayScale, height: size.height * displayScale)
            )
            .frame(width: size.width, height: size.height)
            .scaleEffect(zoomScale)
            .offset(
                x: zoomScale > 1 ? panOffset.width + dragTranslation.width : dragTranslation.width,
                y: zoomScale > 1 ? panOffset.height + dragTranslation.height : 0
            )
            .id(index)
        }
    }

    // MARK: 手势

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                if canZoom && zoomScale > 1 {
                    dragTranslation = value.translation
                    return
                }
                if dragAxisLocked == nil {
                    dragAxisLocked = abs(value.translation.width) >= abs(value.translation.height)
                }
                if dragAxisLocked == true {
                    dragTranslation = value.translation
                }
            }
            .onEnded { value in
                let translation = value.translation
                dragAxisLocked = nil
                if canZoom && zoomScale > 1 {
                    panOffset.width += translation.width
                    panOffset.height += translation.height
                    clampPan()
                    dragTranslation = .zero
                    return
                }
                withAnimation(.easeOut(duration: 0.18)) {
                    dragTranslation = .zero
                }
                guard abs(translation.width) > 60, abs(translation.width) > abs(translation.height) else { return }
                if translation.width < 0 {
                    rtl ? goPrev() : goNext()
                } else {
                    rtl ? goNext() : goPrev()
                }
            }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .onChanged { value in
                guard canZoom else { return }
                let newScale = min(max(baseZoom * value.magnification, 1), 4)
                zoomScale = newScale
                if newScale <= 1.01 {
                    panOffset = .zero
                    dragTranslation = .zero
                }
            }
            .onEnded { _ in
                guard canZoom else { return }
                if zoomScale <= 1.01 {
                    zoomScale = 1
                    baseZoom = 1
                    panOffset = .zero
                } else {
                    baseZoom = zoomScale
                    clampPan()
                }
            }
    }

    private var tapGesture: some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { _ in
                guard canZoom else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    if zoomScale > 1 {
                        zoomScale = 1
                        baseZoom = 1
                        panOffset = .zero
                    } else {
                        zoomScale = 2
                        baseZoom = 2
                        panOffset = .zero
                    }
                }
            }
            .exclusively(before: SpatialTapGesture(count: 1).onEnded { value in
                handleTap(at: value.location)
            })
    }

    private func handleTap(at location: CGPoint) {
        if canZoom && zoomScale > 1 {
            onToggleChrome()
            return
        }
        let width = max(size.width, 1)
        if location.x < width / 3 {
            rtl ? goNext() : goPrev()
        } else if location.x > width * 2 / 3 {
            rtl ? goPrev() : goNext()
        } else {
            onToggleChrome()
        }
    }

    // MARK: 翻页与预取

    private func goNext() {
        let target = nextIndex(from: viewModel.currentPageIndex)
        guard target != viewModel.currentPageIndex else { return }
        viewModel.setPage(target, animated: true)
    }

    private func goPrev() {
        let target = prevIndex(from: viewModel.currentPageIndex)
        guard target != viewModel.currentPageIndex else { return }
        viewModel.setPage(target, animated: true)
    }

    private func spreadPages(for index: Int) -> [Int] {
        guard pageCount > 0 else { return [] }
        guard isDouble else { return [index] }
        let first: Int
        if settings.coverAlone && index == 0 {
            return [0]
        }
        if settings.coverAlone {
            first = 1 + ((max(index, 1) - 1) / 2) * 2
        } else {
            first = (index / 2) * 2
        }
        var result = [first]
        if first + 1 < pageCount {
            result.append(first + 1)
        }
        return result
    }

    private func nextIndex(from index: Int) -> Int {
        guard isDouble else { return min(index + 1, pageCount - 1) }
        let current = spreadPages(for: index)
        guard let last = current.last else { return index }
        return min(last + 1, pageCount - 1)
    }

    private func prevIndex(from index: Int) -> Int {
        guard isDouble else { return max(index - 1, 0) }
        let current = spreadPages(for: index)
        guard let first = current.first else { return index }
        if settings.coverAlone && first <= 1 { return 0 }
        return max(first - 2, 0)
    }

    private func prefetchNeighbors() {
        guard pageCount > 0 else { return }
        let target = CGSize(width: size.width * displayScale, height: size.height * displayScale)
        let current = pages
        var indices = current
        if let first = current.first {
            indices.append(first - 1)
        }
        if let last = current.last {
            indices.append(last + 1)
            indices.append(last + 2)
        }
        viewModel.source.prefetch(indices: indices, targetSize: target)
    }

    private func resetZoom() {
        zoomScale = 1
        baseZoom = 1
        panOffset = .zero
        dragTranslation = .zero
    }

    private func clampPan() {
        let maxX = max(0, (zoomScale - 1) * size.width / 2)
        let maxY = max(0, (zoomScale - 1) * size.height / 2)
        panOffset.width = min(max(panOffset.width, -maxX), maxX)
        panOffset.height = min(max(panOffset.height, -maxY), maxY)
    }
}

// MARK: - 连续纵向滚动（条漫）

private struct ComicVerticalView: View {
    @ObservedObject var viewModel: ComicReaderViewModel
    let settings: ComicReaderSettings
    let size: CGSize
    let onToggleChrome: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var scrolledID: Int?

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(0 ..< max(viewModel.pageCount, 0), id: \.self) { index in
                    let aspect = pageAspect(index)
                    ComicPageImageView(
                        source: viewModel.source,
                        index: index,
                        targetSize: CGSize(width: size.width * displayScale, height: size.width * aspect * displayScale)
                    )
                    .frame(width: size.width, height: size.width * aspect)
                    .background(Color.black)
                    .id(index)
                }
            }
            .scrollTargetLayout()
        }
        .scrollPosition(id: $scrolledID, anchor: .top)
        .simultaneousGesture(
            TapGesture().onEnded {
                onToggleChrome()
            }
        )
        .onAppear {
            let target = viewModel.currentPageIndex
            prefetchWindow(around: target)
            DispatchQueue.main.async {
                scrolledID = target
            }
        }
        .onChange(of: scrolledID) { _, newValue in
            if let newValue {
                viewModel.setPage(newValue)
                prefetchWindow(around: newValue)
            }
        }
        .onChange(of: viewModel.currentPageIndex) { _, newValue in
            if scrolledID != newValue {
                withAnimation(.easeInOut(duration: 0.2)) {
                    scrolledID = newValue
                }
            }
        }
    }

    private func pageAspect(_ index: Int) -> CGFloat {
        let pageSize = viewModel.source.pageSize(at: index)
        guard pageSize.width > 0, pageSize.height > 0 else { return 1.4 }
        return pageSize.height / pageSize.width
    }

    /// 纵向滚动时提前解码当前页附近若干页，避免快速滑动出现黑屏。
    private func prefetchWindow(around index: Int) {
        let count = viewModel.pageCount
        guard count > 0 else { return }
        let lower = max(index - 4, 0)
        let upper = min(index + 6, count - 1)
        guard lower <= upper else { return }
        for i in lower ... upper {
            let aspect = pageAspect(i)
            viewModel.source.prefetch(
                indices: [i],
                targetSize: CGSize(width: size.width * displayScale, height: size.width * aspect * displayScale)
            )
        }
    }
}

// MARK: - 单页图片视图

private struct ComicPageImageView: View {
    let source: ComicPageSource
    let index: Int
    let targetSize: CGSize

    @State private var image: UIImage?
    @State private var failed = false

    init(source: ComicPageSource, index: Int, targetSize: CGSize) {
        self.source = source
        self.index = index
        self.targetSize = targetSize
        _image = State(initialValue: source.cachedImage(at: index, targetSize: targetSize))
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else if failed {
                Image(systemName: "photo")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                    .tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(index)-\(Int(targetSize.width))x\(Int(targetSize.height))") {
            if let cached = source.cachedImage(at: index, targetSize: targetSize) {
                image = cached
                failed = false
                return
            }
            let width = targetSize.width
            let height = targetSize.height
            let loaded = await source.image(at: index, targetSize: CGSize(width: width, height: height))
            if let loaded {
                image = loaded
                failed = false
            } else {
                failed = true
            }
        }
    }
}

// MARK: - 漫画阅读设置

private struct ComicSettingsView: View {
    @ObservedObject var settingsStore: ComicSettingsStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("阅读模式") {
                    Picker("阅读模式", selection: $settingsStore.settings.layout) {
                        ForEach(ComicLayoutMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    if settingsStore.settings.layout == .doublePage {
                        Toggle("封面单独一页", isOn: $settingsStore.settings.coverAlone)
                    }
                    if settingsStore.settings.layout == .single {
                        Text("单页模式支持双指 1×–4× 缩放，双击放大 / 还原。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("翻页方向") {
                    Toggle("从右到左（RTL / 日漫）", isOn: $settingsStore.settings.rightToLeft)
                    Text("开启后横滑方向、点击热区与进度条方向均按从右到左适配。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("漫画设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
