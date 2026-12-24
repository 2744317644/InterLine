import SwiftUI
import UIKit
import XCTest
@testable import InterLine

@MainActor
final class ShelfCardLayoutTests: XCTestCase {
    private func size<V: View>(_ view: V, width: CGFloat) -> CGSize {
        let controller = UIHostingController(rootView: view)
        return controller.sizeThatFits(in: CGSize(width: width, height: 2000))
    }

    func testBookFolderAndComicCardsHaveTheSameHeight() {
        let originalStyle = UserDefaults.standard.object(forKey: "shelf.style")
        defer { UserDefaults.standard.set(originalStyle, forKey: "shelf.style") }
        for style in ["标准", "紧凑", "大图"] {
            UserDefaults.standard.set(style, forKey: "shelf.style")
            let width = AppAppearance.width(style)
            let short = Book(fileHash: "short", title: "短标题")
            let long = Book(fileHash: "long", title: "我的女性朋友意外地有求必应 01",
                            author: "镜游", totalProgression: 0.5)
            let folder = BookFolder(name: "败犬女主太多了！")
            let expected = size(ShelfBookCell(book: short), width: width)
            XCTAssertEqual(expected.height, width * 1.45, accuracy: 0.5)
            XCTAssertEqual(size(ShelfBookCell(book: long), width: width).height, expected.height, accuracy: 0.5)
            XCTAssertEqual(size(FolderCell(folder: folder, books: [], rotating: false), width: width).height,
                           expected.height, accuracy: 0.5)
            let comic = Book(fileHash: "comic", title: "我的女性朋友意外地有求必应 01",
                             totalProgression: 0.5, contentKind: "comic")
            XCTAssertEqual(size(ShelfBookCell(book: comic), width: width).height, expected.height, accuracy: 0.5)
            comic.pageCount = 100
            XCTAssertEqual(size(ShelfBookCell(book: comic), width: width).height, expected.height, accuracy: 0.5)
        }
    }

    func testListDetailsKeepNaturalTitleHeight() {
        let short = size(ShelfCardDetails(title: "短标题", subtitle: ""), width: 200)
        let long = size(ShelfCardDetails(title: "第一行\n第二行", subtitle: ""), width: 200)
        XCTAssertGreaterThan(long.height, short.height)
    }

    func testGridColumnsAlignToTop() {
        for style in ["标准", "紧凑", "大图"] {
            XCTAssertEqual(AppAppearance.columns(style).first?.alignment, .top)
        }
    }
}
