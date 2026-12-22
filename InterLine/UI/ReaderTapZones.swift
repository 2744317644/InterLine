import Foundation
import SwiftUI

enum ReaderTapAction: String, Codable, CaseIterable, Identifiable {
    case previousPage, toggleMenu, nextPage, none

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .previousPage: return "上一页"
        case .toggleMenu: return "菜单"
        case .nextPage: return "下一页"
        case .none: return "无操作"
        }
    }
}

enum ReaderTapZonePreset: String, Codable, CaseIterable, Identifiable {
    case standard, custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .standard: return "默认"
        case .custom: return "自定义"
        }
    }
}

struct ReaderTapZoneLayout: Codable, Equatable {
    var preset: ReaderTapZonePreset = .standard
    var cells: [ReaderTapAction] = Self.defaultCells

    static let defaultCells: [ReaderTapAction] = [
        .previousPage, .toggleMenu, .nextPage,
        .previousPage, .toggleMenu, .nextPage,
        .previousPage, .toggleMenu, .nextPage,
    ]

    init(preset: ReaderTapZonePreset = .standard, cells: [ReaderTapAction] = Self.defaultCells) {
        self.preset = preset
        self.cells = Self.normalized(cells)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        preset = try container.decodeIfPresent(ReaderTapZonePreset.self, forKey: .preset) ?? .standard
        let decoded = try container.decodeIfPresent([ReaderTapAction].self, forKey: .cells) ?? Self.defaultCells
        cells = Self.normalized(decoded)
    }

    private enum CodingKeys: String, CodingKey {
        case preset, cells
    }

    static func normalized(_ cells: [ReaderTapAction]) -> [ReaderTapAction] {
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

    func action(at point: CGPoint, in size: CGSize) -> ReaderTapAction {
        guard preset == .custom, size.width > 0, size.height > 0 else { return .toggleMenu }
        let column = min(2, max(0, Int(point.x / size.width * 3)))
        let row = min(2, max(0, Int(point.y / size.height * 3)))
        return cells[row * 3 + column]
    }
}

final class ReaderInteractionStore: ObservableObject {
    @Published var layout: ReaderTapZoneLayout {
        didSet { persist() }
    }

    private let defaultsKey = "reader.tapZones.v1"
    private let comicKey = "reader.tapZones.comic.v1"
    private let defaults: UserDefaults
    @Published private var comicOverride: ReaderTapZoneLayout?
    var hasComicOverride: Bool { comicOverride != nil }

    var comicLayout: ReaderTapZoneLayout {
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

    func setComicOverride(_ enabled: Bool) {
        guard enabled != hasComicOverride else { return }
        comicOverride = enabled ? layout : nil
        if enabled { defaults.set(try? JSONEncoder().encode(layout), forKey: comicKey) }
        else { defaults.removeObject(forKey: comicKey) }
    }

    init(defaults: UserDefaults = .standard) {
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

    private func persist() {
        if let data = try? JSONEncoder().encode(layout) {
            defaults.set(data, forKey: defaultsKey)
        }
    }
}

/// 「点击区域」选择行：默认使用左右边缘翻页，自定义使用 3×3 网格。
struct ReaderTapZonePickerRow: View {
    @Binding var preset: ReaderTapZonePreset

    var body: some View {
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
        }
    }
}

/// 3×3 自定义点击区域编辑网格。
struct ReaderTapZoneGridEditor: View {
    @Binding var layout: ReaderTapZoneLayout
    var showsHeader = true

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsHeader {
                HStack(spacing: 8) {
                    Text("自定义点击区域")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                    Spacer(minLength: 8)
                    Button {
                        var updated = layout
                        updated.cells = ReaderTapZoneLayout.defaultCells
                        layout = updated
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .disabled(layout.cells == ReaderTapZoneLayout.defaultCells)
                    .accessibilityLabel("重置点击区域")
                }
            }
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(0..<9, id: \.self) { index in
                    cell(index)
                }
            }
            Text("至少保留一个「菜单」格，用于唤出工具栏。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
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
}

struct ComicTapZoneSettings: View {
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @AppStorage("reading.edge") private var edge = 0.3
    @State private var confirmMerge = false

    var body: some View {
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
                Slider(value: $edge, in: 0.15...0.4, step: 0.05)
                    .accessibilityLabel("左右翻页区域")
            }
        }
    }
}
