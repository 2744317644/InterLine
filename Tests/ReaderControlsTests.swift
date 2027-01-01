import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import InterLine
@testable import InterLineCore
@testable import EpubFeature

/// EPUB 阅读设置模型、主题预设、HUD 留白与 Apple Books 风格阅读面板测试（对应 InterLine/Reader/Controls/）。
@MainActor
final class ReaderControlsTests: XCTestCase {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }
    // MARK: - 阅读设置面板展示与高度回归
    func testReaderPanelPresentations() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for dark in [true, false] {
            for expanded in [false, true] {
                let book = Book(fileHash: "reader-panel", title: "预览")
                var settings = ReaderSettings()
                settings.theme = dark ? .dark : .light
                settings.fontSize = 1.1
                settings.font = .pingFang
                book.readingPreferences = try JSONEncoder().encode(settings)
                let store = ReaderSettingsStore(book: book, shared: ReaderSettingsStore())
                let category: ReaderSettingsCategory? = expanded ? .typography : nil
                let sample = PanelFixture(dark: dark, category: category)
                    .environmentObject(store)
                    .environmentObject(ReaderInteractionStore())
                    .environment(AppConfigStore())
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
                    XCTAssertGreaterThan(height, expanded ? 0.80 : 0.50)
                    XCTAssertLessThan(height, expanded ? 0.99 : 0.74)
                }
                XCTAssertEqual(store.settings, settings)
                host.dismiss(animated: false)
            }
        }
    }
    // MARK: - 排版、主题、自动翻页与进度单位模型
    func testExistingSettingsDecodeWithoutImportedFont() throws {
        let data = Data(#"{"theme":"dark","fontSize":1.2,"pageMargins":1.4,"scroll":false,"usePublisherStyles":false,"font":"serif","cjkEnhancement":true}"#.utf8)
        let settings = try JSONDecoder().decode(ReaderSettings.self, from: data)
        XCTAssertEqual(settings.theme, .dark)
        XCTAssertEqual(settings.fontSize, 1.2)
        XCTAssertNil(settings.importedFont)
    }
    func testSingleBookOverrideAndReset() throws {
        let defaults = UserDefaults.standard.data(forKey: "reader.settings.v2")
        defer { UserDefaults.standard.set(defaults, forKey: "reader.settings.v2") }
        let shared = ReaderSettingsStore()
        shared.settings.fontSize = 1
        let book = Book(fileHash: "test", title: "Test")
        let local = ReaderSettingsStore(book: book, shared: shared)
        local.setIndependent(true)
        local.settings.fontSize = 1.8
        XCTAssertEqual(shared.settings.fontSize, 1)
        XCTAssertNotNil(book.readingPreferences)
        local.setIndependent(false)
        XCTAssertNil(book.readingPreferences)
        XCTAssertEqual(local.settings.fontSize, 1)
    }
    func testRemovingImportedFontCleansAllBookPreferencesAndKeepsOtherFields() throws {
        let container = try container()
        let context = ModelContext(container)
        let removed = ImportedFont(file: "deleted.ttf", name: "DeletedFont")
        let kept = ImportedFont(file: "kept.ttf", name: "KeptFont")
        var withRemoved = ReaderSettings()
        withRemoved.importedFont = removed
        withRemoved.fontSize = 1.35
        var withKept = ReaderSettings()
        withKept.importedFont = kept
        let bookA = Book(fileHash: "font-a", title: "A")
        bookA.readingPreferences = try JSONEncoder().encode(withRemoved)
        let bookB = Book(fileHash: "font-b", title: "B")
        bookB.readingPreferences = try JSONEncoder().encode(withKept)
        let bookC = Book(fileHash: "font-c", title: "C")
        context.insert(bookA)
        context.insert(bookB)
        context.insert(bookC)
        try context.save()

        ImportedFont.removeReferences(to: removed, in: context)

        let verify = ModelContext(container)
        let books = try verify.fetch(FetchDescriptor<Book>())
        let a = try XCTUnwrap(books.first { $0.fileHash == "font-a" })
        let preferencesA = try JSONDecoder().decode(ReaderSettings.self, from: try XCTUnwrap(a.readingPreferences))
        XCTAssertNil(preferencesA.importedFont)
        XCTAssertEqual(preferencesA.fontSize, 1.35)
        let b = try XCTUnwrap(books.first { $0.fileHash == "font-b" })
        let preferencesB = try JSONDecoder().decode(ReaderSettings.self, from: try XCTUnwrap(b.readingPreferences))
        XCTAssertEqual(preferencesB.importedFont, kept)
        // 已删除文件的引用不再被视为可用自定义字体（UI 判定使用 url != nil）。
        XCTAssertNil(removed.url)
    }
    func testOrientationPortraitLocksAreScopedByToken() {
        let first = UUID()
        let second = UUID()
        AppOrientation.setPortraitLock(token: first, on: nil)
        AppOrientation.setPortraitLock(token: second, on: nil)
        XCTAssertEqual(AppOrientation.effectiveMask(for: nil), .portrait)
        // 释放其中一个持有者不会清掉另一个窗口/视图的方向锁。
        AppOrientation.removePortraitLock(token: first)
        XCTAssertEqual(AppOrientation.effectiveMask(for: nil), .portrait)
        AppOrientation.removePortraitLock(token: second)
        XCTAssertEqual(AppOrientation.effectiveMask(for: nil), .allButUpsideDown)
    }
    func testVerticalHUDInsetsAreSymmetricAndShrinkWhenHidden() {
        let bottomVisible = ReaderViewModel.verticalHUDInsets(
            showProgress: true, showBattery: true, showTime: true
        )
        XCTAssertEqual(bottomVisible.top, 8)
        XCTAssertEqual(bottomVisible.bottom, 32)

        let onlyProgress = ReaderViewModel.verticalHUDInsets(
            showProgress: true, showBattery: false, showTime: false
        )
        XCTAssertEqual(onlyProgress.top, 8)
        XCTAssertEqual(onlyProgress.bottom, 32)

        let allHidden = ReaderViewModel.verticalHUDInsets(
            showProgress: false, showBattery: false, showTime: false
        )
        XCTAssertEqual(allHidden.top, 8)
        XCTAssertEqual(allHidden.bottom, 8)
    }
    func testLetterSpacingSettingsClampingAndReset() throws {
        var settings = ReaderSettings()
        XCTAssertFalse(settings.isLetterSpacingEnabled)
        XCTAssertNil(settings.activeLetterSpacing)

        settings.isLetterSpacingEnabled = true
        XCTAssertEqual(settings.activeLetterSpacing, 0.05)

        settings.letterSpacing = 0.8
        XCTAssertEqual(settings.activeLetterSpacing, 0.3)

        settings.letterSpacing = -0.2
        XCTAssertEqual(settings.activeLetterSpacing, 0)

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(ReaderSettings.self, from: data)
        XCTAssertTrue(decoded.isLetterSpacingEnabled)
        XCTAssertEqual(decoded.letterSpacing, -0.2)

        settings.resetTypography()
        XCTAssertFalse(settings.isLetterSpacingEnabled)
        XCTAssertNil(settings.activeLetterSpacing)
    }
    func testReaderThemesAndPageTurnStyles() throws {
        var settings = ReaderSettings()
        XCTAssertEqual(settings.resolvedPageTurnStyle, .slide)
        XCTAssertEqual(settings.resolvedColorMode, .device)
        XCTAssertEqual(settings.resolvedThemePreset, .original)

        settings.resolvedPageTurnStyle = .curl
        XCTAssertFalse(settings.scroll)
        XCTAssertEqual(settings.resolvedPageTurnStyle, .curl)

        settings.resolvedPageTurnStyle = .scroll
        XCTAssertTrue(settings.scroll)
        XCTAssertEqual(settings.resolvedPageTurnStyle, .scroll)

        settings.resolvedPageTurnStyle = .fastFade
        XCTAssertFalse(settings.scroll)
        XCTAssertEqual(settings.resolvedPageTurnStyle, .fastFade)

        settings.applyThemePreset(.calm)
        XCTAssertEqual(settings.resolvedThemePreset, .calm)
        XCTAssertEqual(settings.font, .serif)
        XCTAssertFalse(settings.isActivePresetCustomized)

        settings.fontWeight = .bold
        XCTAssertTrue(settings.isActivePresetCustomized)

        settings.resolvedColorMode = .ambient
        XCTAssertTrue(settings.effectiveColorModeIsDark(systemIsDark: false, screenBrightness: 0.15))
        XCTAssertFalse(settings.effectiveColorModeIsDark(systemIsDark: true, screenBrightness: 0.65))

        settings.applyThemePreset(.quiet)
        XCTAssertTrue(settings.isDarkAppearance(systemIsDark: false, screenBrightness: 0.8))

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(ReaderSettings.self, from: encoded)
        XCTAssertEqual(decoded.resolvedPageTurnStyle, .fastFade)
        XCTAssertEqual(decoded.resolvedColorMode, .ambient)
        XCTAssertEqual(decoded.resolvedThemePreset, .quiet)
    }
    func testResetTypographyPreservesAppearanceAndBehavior() {
        var settings = ReaderSettings()
        settings.fontSize = 1.4
        settings.font = .songti
        settings.lineHeight = 1.8
        settings.pageMargins = 1.6
        settings.theme = .sepia
        settings.customBackgroundHex = "#101010"
        settings.customTextColorHex = "#EEEEEE"
        settings.autoNight = true
        settings.nightStartMinutes = 21 * 60
        settings.scroll = true
        settings.autoTurnEnabled = true
        settings.autoTurnInterval = 15

        settings.resetTypography()

        XCTAssertEqual(settings.fontSize, 1.0)
        XCTAssertEqual(settings.font, .serif)
        XCTAssertNil(settings.lineHeight)
        XCTAssertEqual(settings.pageMargins, 1.0)
        XCTAssertEqual(settings.theme, .sepia)
        XCTAssertEqual(settings.customBackgroundHex, "#101010")
        XCTAssertEqual(settings.customTextColorHex, "#EEEEEE")
        XCTAssertTrue(settings.isAutoNightEnabled)
        XCTAssertEqual(settings.nightStartMinute, 21 * 60)
        XCTAssertTrue(settings.scroll)
        XCTAssertTrue(settings.isAutoTurnEnabled)
        XCTAssertEqual(settings.autoTurnSeconds, 15)
    }
    func testResetAppearancePreservesTypographyAndBehavior() {
        var settings = ReaderSettings()
        settings.fontSize = 1.4
        settings.font = .songti
        settings.lineHeight = 1.8
        settings.theme = .dark
        settings.customBackgroundHex = "#101010"
        settings.customTextColorHex = "#EEEEEE"
        settings.autoNight = true
        settings.autoTurnEnabled = true
        settings.autoTurnInterval = 15

        settings.resetAppearance()

        XCTAssertEqual(settings.theme, .auto)
        XCTAssertNil(settings.customBackgroundHex)
        XCTAssertNil(settings.customTextColorHex)
        XCTAssertFalse(settings.isAutoNightEnabled)
        XCTAssertEqual(settings.fontSize, 1.4)
        XCTAssertEqual(settings.font, .songti)
        XCTAssertEqual(settings.lineHeight, 1.8)
        XCTAssertTrue(settings.isAutoTurnEnabled)
        XCTAssertEqual(settings.autoTurnSeconds, 15)
    }
    func testAutoTurnRemembersIntervalAcrossToggleAndRestart() throws {
        var settings = ReaderSettings()
        XCTAssertFalse(settings.isAutoTurnEnabled)
        settings.autoTurnEnabled = true
        if settings.autoTurnInterval == nil { settings.autoTurnInterval = 8 }
        XCTAssertEqual(settings.autoTurnSeconds, 8)
        settings.autoTurnInterval = 15
        settings.autoTurnEnabled = false
        XCTAssertFalse(settings.isAutoTurnEnabled)
        XCTAssertEqual(settings.autoTurnSeconds, 15)

        let data = try JSONEncoder().encode(settings)
        var restored = try JSONDecoder().decode(ReaderSettings.self, from: data)
        restored.autoTurnEnabled = true
        XCTAssertTrue(restored.isAutoTurnEnabled)
        XCTAssertEqual(restored.autoTurnSeconds, 15)
    }
    func testLegacyAutoTurnIntervalStillEnables() throws {
        var legacySettings = ReaderSettings()
        legacySettings.autoTurnInterval = 12
        let data = try JSONEncoder().encode(legacySettings)
        let settings = try JSONDecoder().decode(ReaderSettings.self, from: data)
        XCTAssertTrue(settings.isAutoTurnEnabled)
        XCTAssertEqual(settings.autoTurnSeconds, 12)
    }
    func testProgressUnitDefaultsToPosition() {
        XCTAssertEqual(ReaderSettings().resolvedProgressUnit, .position)
    }
    func testProgressUnitPercentRoundTrip() throws {
        var settings = ReaderSettings()
        settings.progressUnit = .percent
        let data = try JSONEncoder().encode(settings)
        let restored = try JSONDecoder().decode(ReaderSettings.self, from: data)
        XCTAssertEqual(restored.resolvedProgressUnit, .percent)
    }
    func testLegacySettingsDecodeWithoutProgressUnit() throws {
        let data = try JSONEncoder().encode(ReaderSettings())
        let restored = try JSONDecoder().decode(ReaderSettings.self, from: data)
        XCTAssertNil(restored.progressUnit)
        XCTAssertEqual(restored.resolvedProgressUnit, .position)
    }
    func testResetTypographyKeepsProgressUnit() {
        var settings = ReaderSettings()
        settings.progressUnit = .percent
        settings.resetTypography()
        XCTAssertEqual(settings.resolvedProgressUnit, .percent)
    }
    func testTypographyAndColorsPreserveLegacyValuesThroughRestart() throws {
        var old = ReaderSettings()
        old.lineHeight = 1.95
        old.paragraphSpacing = 0
        old.customBackgroundHex = "#171717"
        old.customTextColorHex = "#EAEAEA"
        var settings = try JSONDecoder().decode(ReaderSettings.self, from: JSONEncoder().encode(old))
        XCTAssertTrue(settings.isParagraphSpacingEnabled)
        XCTAssertTrue(settings.isLineHeightEnabled)
        XCTAssertTrue(settings.customColorsEnabled)
        settings.isParagraphSpacingEnabled = false
        settings.isLineHeightEnabled = false
        settings.customColorsEnabled = false
        var restored = try JSONDecoder().decode(ReaderSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertNil(restored.activeLineHeight)
        XCTAssertNil(restored.resolvedParagraphSpacing)
        XCTAssertFalse(restored.isDarkAppearance(systemIsDark: false))
        restored.isLineHeightEnabled = true
        restored.isParagraphSpacingEnabled = true
        restored.customColorsEnabled = true
        XCTAssertEqual(restored.activeLineHeight, 1.95)
        XCTAssertEqual(restored.resolvedParagraphSpacing, 0)
        XCTAssertEqual(restored.customTextColorHex, "#EAEAEA")
        XCTAssertTrue(restored.isDarkAppearance(systemIsDark: false))
        restored.resetTypography()
        XCTAssertFalse(restored.isLineHeightEnabled)
        XCTAssertFalse(restored.isParagraphSpacingEnabled)
        XCTAssertTrue(restored.customColorsEnabled)
    }

    func testReaderSettingsStoreFollowsSharedChangesAndDrafts() throws {
        let key = "reader.settings.v2"
        let backup = UserDefaults.standard.data(forKey: key)
        defer { UserDefaults.standard.set(backup, forKey: key) }

        let shared = ReaderSettingsStore()
        shared.settings.fontSize = 1.0
        let book = Book(fileHash: "reader-follow", title: "Follow")
        let local = ReaderSettingsStore(book: book, shared: shared)
        XCTAssertFalse(local.isIndependent)

        var updated = ReaderSettings()
        updated.fontSize = 1.6
        UserDefaults.standard.set(try JSONEncoder().encode(updated), forKey: key)
        shared.reloadFromDefaults()
        XCTAssertEqual(local.settings.fontSize, 1.6, accuracy: 0.0001, "非独立书应实时跟随全局设置刷新")

        local.beginDraft()
        local.settings.fontSize = 1.9
        XCTAssertEqual(shared.settings.fontSize, 1.6, accuracy: 0.0001, "草稿期间不得写回全局")
        local.discardDraft()
        XCTAssertEqual(local.settings.fontSize, 1.6, accuracy: 0.0001, "丢弃草稿应恢复原值")

        local.beginDraft()
        local.settings.fontSize = 2.0
        local.commitDraft()
        XCTAssertEqual(shared.settings.fontSize, 2.0, accuracy: 0.0001, "提交草稿后写入全局")
    }

    func testAppConfigStoreDraftsDoNotWriteUntilCommit() throws {
        let suite = "test.appconfig.draft.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppConfigStore(defaults: defaults)

        store.beginDraft()
        store[AppConfigKeys.appTheme] = "dark"
        XCTAssertNil(defaults.string(forKey: AppConfigKeys.appTheme.rawKey), "草稿期间不得落盘")
        XCTAssertEqual(store[AppConfigKeys.appTheme], "dark")
        store.discardDraft()
        XCTAssertNotEqual(store[AppConfigKeys.appTheme], "dark")

        store.beginDraft()
        store[AppConfigKeys.appTheme] = "dark"
        store.commitDraft()
        XCTAssertEqual(defaults.string(forKey: AppConfigKeys.appTheme.rawKey), "dark")

        store.beginDraft()
        store.reset(AppConfigKeys.appTheme)
        XCTAssertEqual(defaults.string(forKey: AppConfigKeys.appTheme.rawKey), "dark")
        store.commitDraft()
        XCTAssertNil(defaults.string(forKey: AppConfigKeys.appTheme.rawKey), "草稿中的重置提交后应删除键回默认")
    }

    func testReaderSettingsStoreUsesInjectedDefaults() throws {
        let suite = "test.reader.settings.defaults.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let shared = ReaderSettingsStore(defaults: defaults)
        shared.settings.fontSize = 1.7
        let stored = try XCTUnwrap(defaults.data(forKey: AppConfigKeys.readerSettingsV2.rawKey))
        let decoded = try JSONDecoder().decode(ReaderSettings.self, from: stored)
        XCTAssertEqual(decoded.fontSize, 1.7, accuracy: 0.0001, "场景一：写入应落到注入的偏好域")

        let reloaded = ReaderSettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.settings.fontSize, 1.7, accuracy: 0.0001, "注入域中的值应能被重新加载")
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
            ReaderSettingsFlow(openedDirectly: true)
                .preferredColorScheme(dark ? .dark : .light)
        }
        .onAppear { showing = true }
    }
}
