import SwiftUI
import UIKit
import UniformTypeIdentifiers
import InterLineCore
import CurlEngine
import ComicFeature
import EpubFeature
import RemoteSources

/// 由当前窗口直接展示系统选择器，避免在 SwiftUI sheet 关闭时丢失回调。
struct EpubDocumentPicker: UIViewControllerRepresentable {
    struct Request {
        let section: ShelfSection
        let asCopy: Bool
    }

    @Binding var request: Request?
    let onPick: ([URL], ShelfSection) -> Void

    func makeUIViewController(context: Context) -> Presenter { Presenter() }

    func updateUIViewController(_ presenter: Presenter, context: Context) {
        guard let request else { return }
        presenter.show(request) { urls in
            self.request = nil
            if !urls.isEmpty { onPick(urls, request.section) }
        }
    }

    final class Presenter: UIViewController, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        private var completion: (([URL]) -> Void)?

        func show(_ request: Request, completion: @escaping ([URL]) -> Void) {
            guard self.completion == nil else { return }
            self.completion = completion
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: request.section.contentTypes,
                                                        asCopy: request.asCopy)
            picker.allowsMultipleSelection = true
            picker.delegate = self
            picker.modalPresentationStyle = .fullScreen
            DispatchQueue.main.async {
                guard self.view.window != nil else { self.finish([]); return }
                self.present(picker, animated: true)
                picker.presentationController?.delegate = self
            }
        }

        private func finish(_ urls: [URL]) {
            let callback = completion
            completion = nil
            callback?(urls)
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish([]) }
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finish([]) }
    }
}
