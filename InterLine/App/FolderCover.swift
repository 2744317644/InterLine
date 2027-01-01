import SwiftUI
import UIKit
import InterLineCore

/// 只保存封面标识，不把 SwiftData 模型传给后台读图任务。
struct FolderCoverCycle {
    struct Item: Hashable {
        let hash: String
        let bookID: UUID
    }

    private(set) var items: [Item]
    private var index: Int

    init(items: [Item], after current: UUID? = nil) {
        self.items = items
        index = current.flatMap { id in items.firstIndex { $0.bookID == id } }.map { $0 + 1 } ?? 0
    }

    var next: Item? {
        items.isEmpty ? nil : items[index % items.count]
    }

    mutating func advance(loaded: Bool) {
        guard !items.isEmpty else { return }
        index %= items.count
        if loaded {
            index += 1
        } else {
            // 备份缺图或文件损坏时跳过，避免在同一轮换中反复读取。
            items.remove(at: index)
        }
    }
}

struct FolderCover: View {
    let books: [Book]
    let rotating: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cover: Cover?
    @State private var revision = 0

    private struct Cover {
        let hash: String
        let bookID: UUID
        let image: UIImage
    }

    private struct Playback: Equatable {
        let items: [FolderCoverCycle.Item]
        let active: Bool
        let revision: Int
    }

    var body: some View {
        let items = books.filter(\.hasCover)
            .map { FolderCoverCycle.Item(hash: $0.fileHash, bookID: $0.id) }
            .sorted { $0.bookID.uuidString < $1.bookID.uuidString }
        let playback = Playback(
            items: items,
            active: rotating && phase == .active && !reduceMotion,
            revision: revision
        )
        let displayed: Cover? = {
            if let cover, items.contains(where: { $0.bookID == cover.bookID && $0.hash == cover.hash }) { return cover }
            for item in items {
                if let cached = CoverImages.cached(item.hash, bookID: item.bookID, pixels: 600) {
                    return Cover(hash: item.hash, bookID: item.bookID, image: cached)
                }
            }
            return nil
        }()
        Color(.secondarySystemBackground)
            .overlay { Color.accentColor.opacity(0.12) }
            .overlay {
                ZStack {
                    if let displayed {
                        Image(uiImage: displayed.image)
                            .resizable()
                            .scaledToFill()
                            .id(displayed.bookID)
                            .transition(.opacity)
                    } else {
                        Image(systemName: "rectangle.stack.fill")
                            .font(.title)
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .task(id: playback) { await play(playback, initial: displayed) }
            .onReceive(NotificationCenter.default.publisher(for: CoverImages.didInvalidate)) { note in
                let invalidatedHash = note.object as? String
                if invalidatedHash == nil || cover?.hash == invalidatedHash {
                    cover = nil
                }
                revision &+= 1
            }
    }

    @MainActor
    private func play(_ playback: Playback, initial: Cover?) async {
        if let current = cover, !playback.items.contains(where: { $0.bookID == current.bookID && $0.hash == current.hash }) { cover = nil }
        if cover == nil, let initial { cover = initial }
        var cycle = FolderCoverCycle(items: playback.items, after: cover?.bookID)
        while !Task.isCancelled {
            if cover != nil {
                guard playback.active, cycle.items.count > 1 else { return }
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
            }
            while let item = cycle.next, item.bookID != cover?.bookID || item.hash != cover?.hash {
                let image = await CoverImages.load(item.hash, bookID: item.bookID, pixels: 600)
                guard !Task.isCancelled else { return }
                cycle.advance(loaded: image != nil)
                if let image {
                    withAnimation(cover == nil || !playback.active ? nil : .easeInOut(duration: 0.5)) {
                        cover = Cover(hash: item.hash, bookID: item.bookID, image: image)
                    }
                    break
                }
            }
            if cover == nil || cycle.items.count <= 1 { return }
        }
    }
}

/// 文件夹封面的左上角数量角标：与单本书籍左上角的格式角标对齐，避免与底部书名叠层冲突。
struct FolderCountBadge: View {
    let count: Int

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "rectangle.stack.fill")
            Text("\(count)").monospacedDigit()
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.primary)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
        .padding(5)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
