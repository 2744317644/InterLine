import SwiftUI
import UIKit
import XCTest
@testable import InterLine

/// 只使用本地示例，覆盖真实 sheet 的导航栏、读者配色和两档高度。
@MainActor
final class ReaderPanelTests: XCTestCase {
    func testReaderPanelPresentations() async throws {
        let defaults = UserDefaults.standard
        let key = "reading.settings.expanded"
        let saved = defaults.object(forKey: key)
        defer { defaults.set(saved, forKey: key) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for dark in [true, false] {
            for expanded in [false, true] {
                defaults.set(expanded, forKey: key)
                let book = Book(fileHash: "reader-panel", title: "预览")
                var settings = ReaderSettings()
                settings.theme = dark ? .dark : .light
                settings.fontSize = 1.1
                settings.font = .pingFang
                book.readingPreferences = try JSONEncoder().encode(settings)
                let store = ReaderSettingsStore(book: book, shared: ReaderSettingsStore())
                let category: ReaderSettingsCategory? = dark && expanded ? .typography : nil
                let sample = PanelFixture(dark: dark, category: category)
                    .environmentObject(store)
                    .environmentObject(ReaderInteractionStore())
                let host = UIHostingController(rootView: sample)
                let window = UIWindow(windowScene: scene)
                window.rootViewController = host
                window.isHidden = false
                defer { window.isHidden = true }
                let deadline = ContinuousClock.now + .seconds(10)
                while host.presentedViewController == nil && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(100))
                }
                let sheet = try XCTUnwrap(host.presentedViewController)
                try await Task.sleep(for: .milliseconds(900))
                window.layoutIfNeeded()
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "ReadingPanel-\(dark ? "dark" : "light")-\(expanded ? "large" : "medium")"
                attachment.lifetime = .keepAlways
                add(attachment)
                XCTAssertTrue(sheet.view.bounds.width > 0)
                if #available(iOS 26.0, *), window.traitCollection.userInterfaceIdiom == .phone,
                   window.traitCollection.verticalSizeClass == .regular,
                   !UIAccessibility.isReduceTransparencyEnabled {
                    let height = sheet.view.bounds.height / window.bounds.height
                    XCTAssertGreaterThan(height, expanded ? 0.74 : 0.50)
                    XCTAssertLessThan(height, expanded ? 0.92 : 0.74)
                }
                XCTAssertEqual(store.settings, settings)
                host.dismiss(animated: false)
            }
        }
    }
}

private struct PanelFixture: View {
    let dark: Bool
    let category: ReaderSettingsCategory?
    @State private var showing = false

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            Text(String(repeating: "窗外的风吹动了树叶，灯光照在书页上。远处传来一声车铃，街灯一盏盏亮起来。\n", count: 25))
                .font(.title3).lineSpacing(8).padding(24)
            ReaderControls(isVisible: true, onBack: {}, trailingLabel: "添加书签", trailingIcon: "bookmark") {
                HStack {
                    ReadingCircleButton(label: "目录与书签", icon: "list.bullet") {}
                    Spacer()
                    ReadingCircleButton(label: "阅读设置", icon: "ellipsis") {}
                }
            }
        }
        .preferredColorScheme(dark ? .dark : .light)
        .sheet(isPresented: $showing) {
            ReaderSettingsFlow(initialCategory: category)
                .preferredColorScheme(dark ? .dark : .light)
        }
        .onAppear { showing = true }
    }
}
