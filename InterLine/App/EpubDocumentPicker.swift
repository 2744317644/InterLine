import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// UIKit 文档选择器封装：替代 SwiftUI `.fileImporter`（真机 iPhone 上存在无法选中文件的问题）。
/// 先取得选中的 URL，再由导入队列逐个协调读取，避免系统在回调前先复制整批。
struct EpubDocumentPicker: UIViewControllerRepresentable {
    var contentTypes: [UTType] = [.epub]
    let onPick: ([URL]) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: contentTypes,
            asCopy: false
        )
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = true
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let parent: EpubDocumentPicker

        init(_ parent: EpubDocumentPicker) {
            self.parent = parent
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if urls.isEmpty {
                parent.onCancel()
            } else {
                parent.onPick(urls)
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onCancel()
        }
    }
}
