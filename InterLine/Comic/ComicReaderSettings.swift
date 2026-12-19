import Combine
import Foundation

enum ComicLayoutMode: String, Codable, CaseIterable, Identifiable {
    case single
    case doublePage
    case vertical

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .single: return "单页"
        case .doublePage: return "双页对开"
        case .vertical: return "连续纵向"
        }
    }
}

struct ComicReaderSettings: Codable, Equatable {
    var layout: ComicLayoutMode = .vertical
    /// true = RTL（日漫从右到左）。
    var rightToLeft: Bool = false
    /// 双页模式下封面单独一页。
    var coverAlone: Bool = true
}

final class ComicSettingsStore: ObservableObject {
    @Published var settings: ComicReaderSettings {
        didSet { persist() }
    }

    private let defaultsKey = "comic.settings.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let stored = try? JSONDecoder().decode(ComicReaderSettings.self, from: data) {
            settings = stored
        } else {
            settings = ComicReaderSettings()
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}
