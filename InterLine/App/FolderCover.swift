import SwiftUI
import UIKit

/// 只保存封面标识，不把 SwiftData 模型传给后台读图任务。
struct FolderCoverCycle {
    private(set) var hashes: [String]
    private var index: Int

    init(hashes: [String], after current: String? = nil) {
        self.hashes = hashes
        index = current.flatMap { hashes.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
    }

    var next: String? {
        hashes.isEmpty ? nil : hashes[index % hashes.count]
    }

    mutating func advance(loaded: Bool) {
        guard !hashes.isEmpty else { return }
        index %= hashes.count
        if loaded {
            index += 1
        } else {
            // 备份缺图或文件损坏时跳过，避免在同一轮换中反复读取。
            hashes.remove(at: index)
        }
    }
}

struct FolderCover: View {
    let books: [Book]
    let rotating: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cover: Cover?

    private struct Cover {
        let hash: String
        let image: UIImage
    }

    private struct Playback: Equatable {
        let hashes: [String]
        let active: Bool
    }

    var body: some View {
        let playback = Playback(
            hashes: books.filter(\.hasCover).map(\.fileHash).sorted(),
            active: rotating && phase == .active && !reduceMotion
        )
        Color.accentColor.opacity(0.12).overlay {
            ZStack {
                if let cover {
                    Image(uiImage: cover.image)
                        .resizable()
                        .scaledToFill()
                        .id(cover.hash)
                        .transition(.opacity)
                } else {
                    Image(systemName: "folder.fill")
                        .font(.title)
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: 4) {
                Image(systemName: "folder.fill")
                Text("\(books.count)").monospacedDigit()
            }
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: Capsule())
            .padding(5)
        }
        .task(id: playback) { await play(playback) }
    }

    @MainActor
    private func play(_ playback: Playback) async {
        if let current = cover, !playback.hashes.contains(current.hash) { cover = nil }
        var cycle = FolderCoverCycle(hashes: playback.hashes, after: cover?.hash)
        while !Task.isCancelled {
            if cover != nil {
                guard playback.active, cycle.hashes.count > 1 else { return }
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
            }
            while let hash = cycle.next, hash != cover?.hash {
                let image = await Self.load(hash)
                guard !Task.isCancelled else { return }
                cycle.advance(loaded: image != nil)
                if let image {
                    withAnimation(cover == nil || !playback.active ? nil : .easeInOut(duration: 0.5)) {
                        cover = Cover(hash: hash, image: image)
                    }
                    break
                }
            }
            if cover == nil || cycle.hashes.count <= 1 { return }
        }
    }

    private nonisolated static func load(_ hash: String) async -> UIImage? {
        BookStorage.coverImage(forHash: hash)
    }
}
