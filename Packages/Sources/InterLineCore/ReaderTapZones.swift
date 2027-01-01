import Foundation
import SwiftUI

public enum ReaderTapAction: String, Codable, CaseIterable, Identifiable {
    case previousPage, toggleMenu, nextPage, none

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .previousPage: return "上一页"
        case .toggleMenu: return "菜单"
        case .nextPage: return "下一页"
        case .none: return "无操作"
        }
    }
}

public enum ReaderTapZonePreset: String, Codable, CaseIterable, Identifiable {
    case standard, custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standard: return "默认"
        case .custom: return "自定义"
        }
    }
}

public struct ReaderTapZoneLayout: Codable, Equatable {
    public var preset: ReaderTapZonePreset = .standard
    public var cells: [ReaderTapAction] = Self.defaultCells
    /// 3 行的两条分割线位置（0...1），默认等分 [1/3, 2/3]。
    public var rowSplits: [Double] = Self.defaultSplits
    /// 3 列的两条分割线位置（0...1），默认等分 [1/3, 2/3]。
    public var columnSplits: [Double] = Self.defaultSplits

    public static let defaultCells: [ReaderTapAction] = [
        .previousPage, .toggleMenu, .nextPage,
        .previousPage, .toggleMenu, .nextPage,
        .previousPage, .toggleMenu, .nextPage,
    ]
    public static let defaultSplits: [Double] = [1.0 / 3.0, 2.0 / 3.0]
    public static let minBandRatio: Double = 0.05
    public static let minMiddleRatio: Double = 0.10

    public init(
        preset: ReaderTapZonePreset = .standard,
        cells: [ReaderTapAction] = Self.defaultCells,
        rowSplits: [Double] = Self.defaultSplits,
        columnSplits: [Double] = Self.defaultSplits
    ) {
        self.preset = preset
        self.cells = Self.normalized(cells)
        self.rowSplits = Self.normalizedSplits(rowSplits)
        self.columnSplits = Self.normalizedSplits(columnSplits)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        preset = try container.decodeIfPresent(ReaderTapZonePreset.self, forKey: .preset) ?? .standard
        let decoded = try container.decodeIfPresent([ReaderTapAction].self, forKey: .cells) ?? Self.defaultCells
        cells = Self.normalized(decoded)
        let decodedRows = try container.decodeIfPresent([Double].self, forKey: .rowSplits) ?? Self.defaultSplits
        let decodedCols = try container.decodeIfPresent([Double].self, forKey: .columnSplits) ?? Self.defaultSplits
        rowSplits = Self.normalizedSplits(decodedRows)
        columnSplits = Self.normalizedSplits(decodedCols)
    }

    private enum CodingKeys: String, CodingKey {
        case preset, cells, rowSplits, columnSplits
    }

    public var isDefaultCustom: Bool {
        cells == Self.defaultCells
            && Self.splitsEqual(rowSplits, Self.defaultSplits)
            && Self.splitsEqual(columnSplits, Self.defaultSplits)
    }

    public static func normalized(_ cells: [ReaderTapAction]) -> [ReaderTapAction] {
        var result = Array(cells.prefix(9))
        if result.count < 9 {
            result.append(contentsOf: defaultCells[result.count..<9])
        }
        // 旧配置可能没有任何菜单入口，恢复中央格保证工具栏始终可以唤出。
        if !result.contains(.toggleMenu) {
            result[4] = .toggleMenu
        }
        return result
    }

    public static func normalizedSplits(_ splits: [Double]) -> [Double] {
        guard splits.count == 2, splits[0].isFinite, splits[1].isFinite else {
            return defaultSplits
        }
        let maxFirst = 1.0 - minBandRatio - minMiddleRatio
        let first = min(max(splits[0], minBandRatio), maxFirst)
        let second = min(max(splits[1], first + minMiddleRatio), 1.0 - minBandRatio)
        return [first, second]
    }

    public static func bandRatios(for splits: [Double]) -> [Double] {
        let s = normalizedSplits(splits)
        return [s[0], s[1] - s[0], 1.0 - s[1]]
    }

    private static func splitsEqual(_ lhs: [Double], _ rhs: [Double]) -> Bool {
        let a = normalizedSplits(lhs)
        let b = normalizedSplits(rhs)
        return abs(a[0] - b[0]) < 0.001 && abs(a[1] - b[1]) < 0.001
    }

    private static func bandIndex(for normalized: Double, splits: [Double]) -> Int {
        let s = normalizedSplits(splits)
        if normalized < s[0] { return 0 }
        if normalized < s[1] { return 1 }
        return 2
    }

    public func action(at point: CGPoint, in size: CGSize) -> ReaderTapAction {
        guard preset == .custom, size.width > 0, size.height > 0 else { return .toggleMenu }
        let nx = min(max(Double(point.x / size.width), 0), 1)
        let ny = min(max(Double(point.y / size.height), 0), 1)
        let column = Self.bandIndex(for: nx, splits: columnSplits)
        let row = Self.bandIndex(for: ny, splits: rowSplits)
        return cells[row * 3 + column]
    }
}

public final class ReaderInteractionStore: ObservableObject {
    @Published public var layout: ReaderTapZoneLayout {
        didSet { persist() }
    }

    private let defaultsKey = "reader.tapZones.v1"
    private let comicKey = "reader.tapZones.comic.v1"
    private let defaults: UserDefaults
    @Published private var comicOverride: ReaderTapZoneLayout?
    public var hasComicOverride: Bool { comicOverride != nil }

    public var comicLayout: ReaderTapZoneLayout {
        get { comicOverride ?? layout }
        set {
            if hasComicOverride {
                comicOverride = newValue
                defaults.set(try? JSONEncoder().encode(newValue), forKey: comicKey)
            } else {
                layout = newValue
            }
        }
    }

    public func setComicOverride(_ enabled: Bool) {
        guard enabled != hasComicOverride else { return }
        comicOverride = enabled ? layout : nil
        if enabled { defaults.set(try? JSONEncoder().encode(layout), forKey: comicKey) }
        else { defaults.removeObject(forKey: comicKey) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: comicKey) {
            comicOverride = try? JSONDecoder().decode(ReaderTapZoneLayout.self, from: data)
        }
        if let data = defaults.data(forKey: defaultsKey),
           let stored = try? JSONDecoder().decode(ReaderTapZoneLayout.self, from: data) {
            layout = stored
        } else {
            layout = ReaderTapZoneLayout()
        }
    }

    public func reloadFromDefaults() {
        if let data = defaults.data(forKey: comicKey) {
            comicOverride = try? JSONDecoder().decode(ReaderTapZoneLayout.self, from: data)
        } else {
            comicOverride = nil
        }
        if let data = defaults.data(forKey: defaultsKey),
           let stored = try? JSONDecoder().decode(ReaderTapZoneLayout.self, from: data) {
            layout = stored
        } else {
            layout = ReaderTapZoneLayout()
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(layout) {
            defaults.set(data, forKey: defaultsKey)
        }
    }
}

/// 「点击区域」选择行：默认使用左右边缘翻页，自定义使用 3×3 网格。
public struct ReaderTapZonePickerRow: View {
    @Binding public var preset: ReaderTapZonePreset

    public var body: some View {
        HStack(spacing: 10) {
            Text("点击区域")
                .font(.subheadline)
            Spacer(minLength: 12)
            Picker("点击区域", selection: $preset) {
                ForEach(ReaderTapZonePreset.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .appSensoryFeedback(.selection, trigger: preset)
        }
    }

    public init(
        preset: Binding<ReaderTapZonePreset>
    ) {
        self._preset = preset
    }
}

/// 3×3 自定义点击区域编辑网格与行高/列宽比例调节。
public struct ReaderTapZoneGridEditor: View {
    @Binding public var layout: ReaderTapZoneLayout
    public var showsHeader = true

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if showsHeader {
                HStack(spacing: 8) {
                    Text("自定义点击区域")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                    Spacer(minLength: 8)
                    Button {
                        var updated = layout
                        updated.cells = ReaderTapZoneLayout.defaultCells
                        updated.rowSplits = ReaderTapZoneLayout.defaultSplits
                        updated.columnSplits = ReaderTapZoneLayout.defaultSplits
                        layout = updated
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .disabled(layout.isDefaultCustom)
                    .accessibilityLabel("重置点击区域")
                }
            }
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(0..<9, id: \.self) { index in
                    cell(index)
                }
            }
            .appSensoryFeedback(.selection, trigger: layout.cells)
            TapZoneRatioSlider(title: "行高比例", splits: rowSplitsBinding)
            TapZoneRatioSlider(title: "列宽比例", splits: columnSplitsBinding)
            Text("至少保留一个「菜单」格，用于唤出工具栏。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var rowSplitsBinding: Binding<[Double]> {
        Binding(
            get: { ReaderTapZoneLayout.normalizedSplits(layout.rowSplits) },
            set: { newValue in
                var updated = layout
                updated.rowSplits = ReaderTapZoneLayout.normalizedSplits(newValue)
                layout = updated
            }
        )
    }

    private var columnSplitsBinding: Binding<[Double]> {
        Binding(
            get: { ReaderTapZoneLayout.normalizedSplits(layout.columnSplits) },
            set: { newValue in
                var updated = layout
                updated.columnSplits = ReaderTapZoneLayout.normalizedSplits(newValue)
                layout = updated
            }
        )
    }

    private func cell(_ index: Int) -> some View {
        let action = layout.cells[index]
        let isLastMenu = action == .toggleMenu && layout.cells.filter { $0 == .toggleMenu }.count == 1
        return Menu {
            ForEach(ReaderTapAction.allCases) { option in
                Button {
                    var updated = layout
                    updated.cells[index] = option
                    layout = updated
                } label: {
                    if action == option {
                        Label(option.displayName, systemImage: "checkmark")
                    } else {
                        Text(option.displayName)
                    }
                }
                .disabled(isLastMenu && option != .toggleMenu)
            }
            if isLastMenu {
                Text("请先在其他格子设置「菜单」")
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                Text(action.displayName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(Color.accentColor)
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("第 \(index / 3 + 1) 行第 \(index % 3 + 1) 列")
        .accessibilityValue(action.displayName)
    }

    public init(
        layout: Binding<ReaderTapZoneLayout>,
        showsHeader: Bool = true
    ) {
        self._layout = layout
        self.showsHeader = showsHeader
    }
}

/// 三段双滑块比例控件：拖动左右两个圆点自由分配 3 行或 3 列的占比，实时显示三段百分比。
private struct TapZoneRatioSlider: View {
    let title: String
    @Binding var splits: [Double]

    private enum DragMode: Equatable {
        case undecided
        case vertical
        case thumb(Int)
    }

    @GestureState private var dragMode: DragMode = .undecided
    @State private var dragAnchorValue: Double?
    @State private var dragAnchorTranslation: CGFloat = 0
    @State private var dragAnchorThumb: Int?

    private var activeThumb: Int? {
        if case .thumb(let idx) = dragMode { return idx }
        return nil
    }

    private let thumbSize: CGFloat = 22
    private let haloSize: CGFloat = 40
    private let trackHeight: CGFloat = 4

    private var ratios: [Double] {
        ReaderTapZoneLayout.bandRatios(for: splits)
    }

    private var activeBoundaryHit: Int {
        guard let activeThumb else { return 0 }
        let current = ReaderTapZoneLayout.normalizedSplits(splits)
        let tolerance = 0.001
        if activeThumb == 0 {
            let minVal = ReaderTapZoneLayout.minBandRatio
            let maxVal = current[1] - ReaderTapZoneLayout.minMiddleRatio
            if current[0] <= minVal + tolerance { return -1 }
            if current[0] >= maxVal - tolerance { return 1 }
            return 0
        } else {
            let minVal = current[0] + ReaderTapZoneLayout.minMiddleRatio
            let maxVal = 1.0 - ReaderTapZoneLayout.minBandRatio
            if current[1] <= minVal + tolerance { return -2 }
            if current[1] >= maxVal - tolerance { return 2 }
            return 0
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline)
            GeometryReader { geo in
                let radius = thumbSize / 2
                let usable = max(geo.size.width - thumbSize, 1)
                let current = ReaderTapZoneLayout.normalizedSplits(splits)
                let x0 = radius + CGFloat(current[0]) * usable
                let x1 = radius + CGFloat(current[1]) * usable

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.14))
                        .frame(height: trackHeight)
                        .padding(.horizontal, radius)

                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: max(x1 - x0, 0), height: trackHeight)
                        .offset(x: x0)

                    thumbView(index: 0, centerX: x0, centerY: geo.size.height / 2, value: current[0])
                    thumbView(index: 1, centerX: x1, centerY: geo.size.height / 2, value: current[1])
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .simultaneousGesture(
                    DragGesture(minimumDistance: 4)
                        .updating($dragMode) { drag, state, _ in
                            guard state == .undecided else { return }
                            let translation = drag.translation
                            // 8pt 容差窗：斜起手时不因首帧几 pt 的纵向分量就锁死方向，给横向拖拽留出判定空间。
                            guard hypot(translation.width, translation.height) >= 8 else { return }
                            if abs(translation.width) >= abs(translation.height) {
                                let d0 = abs(drag.startLocation.x - x0)
                                let d1 = abs(drag.startLocation.x - x1)
                                state = .thumb(d0 <= d1 ? 0 : 1)
                            } else {
                                state = .vertical
                            }
                        }
                        .onChanged { drag in
                            let translation = drag.translation
                            let thumb: Int
                            switch dragMode {
                            case .vertical:
                                return
                            case .thumb(let active):
                                thumb = active
                            case .undecided:
                                // 首帧方向判定：横向才接管比例，纵向留给表单滚动；
                                // 使用 @GestureState 确保被 ScrollView/系统取消手势时自动复位，永不卡死。
                                guard hypot(translation.width, translation.height) >= 8 else { return }
                                guard abs(translation.width) >= abs(translation.height) else { return }
                                let d0 = abs(drag.startLocation.x - x0)
                                let d1 = abs(drag.startLocation.x - x1)
                                thumb = d0 <= d1 ? 0 : 1
                            }
                            // 抓握偏移：起手落在滑块附近时按相对位移移动，避免分割线瞬移到手指位置；
                            // 落在轨道空白处才按绝对位置吸附到手指。
                            let thumbCenter = thumb == 0 ? x0 : x1
                            let nearThumb = abs(drag.startLocation.x - thumbCenter) <= thumbSize / 2 + 12
                            if dragAnchorThumb != thumb || dragAnchorValue == nil {
                                dragAnchorThumb = thumb
                                dragAnchorValue = current[thumb]
                                dragAnchorTranslation = translation.width
                            }
                            let raw: Double
                            if nearThumb, let anchorValue = dragAnchorValue {
                                raw = anchorValue + Double((translation.width - dragAnchorTranslation) / usable)
                            } else {
                                raw = Double((drag.location.x - radius) / usable)
                            }
                            updateThumb(thumb, to: raw)
                        }
                        .onEnded { _ in
                            dragAnchorThumb = nil
                            dragAnchorValue = nil
                        }
                )
            }
            .frame(height: 38)
            .appSensoryFeedback(.impact(weight: .light), trigger: activeBoundaryHit) { old, new in
                old != new && new != 0
            }

            HStack(spacing: 0) {
                ForEach(0..<3, id: \.self) { index in
                    Text(formatPercent(ratios[index]))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func thumbView(index: Int, centerX: CGFloat, centerY: CGFloat, value: Double) -> some View {
        let isDragging = activeThumb == index
        return ZStack {
            if isDragging {
                Circle()
                    .fill(Color.accentColor.opacity(0.16))
                    .frame(width: haloSize, height: haloSize)
            }
            Circle()
                .fill(Color.accentColor)
                .frame(width: thumbSize, height: thumbSize)
                .shadow(color: Color.black.opacity(0.15), radius: 2, y: 1)
        }
        .frame(width: haloSize, height: haloSize)
        .position(x: centerX, y: centerY)
        .accessibilityElement()
        .accessibilityLabel("\(title)\(index == 0 ? "第一条分割线" : "第二条分割线")")
        .accessibilityValue(formatPercent(value))
        .accessibilityAdjustableAction { direction in
            let delta = direction == .increment ? 0.05 : -0.05
            updateThumb(index, to: value + delta)
        }
    }

    private func updateThumb(_ thumb: Int, to raw: Double) {
        var next = ReaderTapZoneLayout.normalizedSplits(splits)
        let targetDefault = thumb == 0 ? (1.0 / 3.0) : (2.0 / 3.0)
        let snapped: Double
        if abs(raw - targetDefault) < 0.008 {
            snapped = targetDefault
        } else {
            snapped = (raw * 200).rounded() / 200
        }
        if thumb == 0 {
            let maxVal = next[1] - ReaderTapZoneLayout.minMiddleRatio
            next[0] = min(max(snapped, ReaderTapZoneLayout.minBandRatio), maxVal)
        } else {
            let minVal = next[0] + ReaderTapZoneLayout.minMiddleRatio
            next[1] = min(max(snapped, minVal), 1.0 - ReaderTapZoneLayout.minBandRatio)
        }
        splits = next
    }

    private func formatPercent(_ value: Double) -> String {
        String(format: "%.1f%%", value * 100)
    }
}

public struct ComicTapZoneSettings: View {
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @Environment(AppConfigStore.self) private var config
    private var edge: Double {
        MainActor.assumeIsolated { config[AppConfigKeys.readingEdge] }
    }
    @State private var confirmMerge = false

    public var body: some View {
        Toggle("为漫画单独设置点击区域", isOn: Binding(
            get: { interaction.hasComicOverride },
            set: { if $0 { interaction.setComicOverride(true) } else { confirmMerge = true } }
        ))
        .confirmationDialog("恢复共用点击区域？", isPresented: $confirmMerge, titleVisibility: .visible) {
            Button("恢复共用", role: .destructive) { interaction.setComicOverride(false) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将丢弃漫画独立的九宫格和点击模式，改用电子书设置。电子书设置不会改变。")
        }
        ReaderTapZonePickerRow(preset: $interaction.comicLayout.preset)
        if interaction.comicLayout.preset == .custom {
            ReaderTapZoneGridEditor(layout: $interaction.comicLayout)
            Text(interaction.hasComicOverride ? "仅漫画生效。自定义动作不随日漫方向反转。" : "与电子书共用。自定义动作不随日漫方向反转。")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading) {
                Text("左右边缘各 \(Int((edge * 100).rounded()))% · 宽度与电子书共用").font(.footnote)
                Slider(value: config.binding(AppConfigKeys.readingEdge), in: 0.15...0.4, step: 0.05)
                    .accessibilityLabel("左右翻页区域")
                    .appSliderBoundaryHaptics(value: edge, in: 0.15...0.4)
            }
        }
    }

    public init() {
    }
}
