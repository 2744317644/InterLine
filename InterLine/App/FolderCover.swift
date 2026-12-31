import SwiftUI
import UIKit
import InterLineCore
import CurlEngine
import ComicFeature
import EpubFeature
import RemoteSources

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
        let hashes = books.filter(\.hasCover).map(\.fileHash).sorted()
        let playback = Playback(
            hashes: hashes,
            active: rotating && phase == .active && !reduceMotion
        )
        let displayed: Cover? = {
            if let cover, hashes.contains(cover.hash) { return cover }
            for hash in hashes {
                if let cached = CoverImages.cached(hash, pixels: 600) {
                    return Cover(hash: hash, image: cached)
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
                            .id(displayed.hash)
                            .transition(.opacity)
                    } else {
                        Image(systemName: "rectangle.stack.fill")
                            .font(.title)
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .task(id: playback) { await play(playback, initial: displayed) }
    }

    @MainActor
    private func play(_ playback: Playback, initial: Cover?) async {
        if let current = cover, !playback.hashes.contains(current.hash) { cover = nil }
        if cover == nil, let initial { cover = initial }
        var cycle = FolderCoverCycle(hashes: playback.hashes, after: cover?.hash)
        while !Task.isCancelled {
            if cover != nil {
                guard playback.active, cycle.hashes.count > 1 else { return }
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
            }
            while let hash = cycle.next, hash != cover?.hash {
                let image = await CoverImages.load(hash, pixels: 600)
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
