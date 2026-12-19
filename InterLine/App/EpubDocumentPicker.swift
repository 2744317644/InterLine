import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// UIKit 文档选择器封装：替代 SwiftUI `.fileImporter`（真机 iPhone 上存在无法选中文件的问题）。
/// 使用 `asCopy: true`，系统会把选中的 EPUB 复制到 App 沙盒临时目录，无需安全作用域访问。
struct EpubDocumentPicker: UIViewControllerRepresentable {
    var contentTypes: [UTType] = [.epub]
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: contentTypes,
            asCopy: true
        )
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let parent: EpubDocumentPicker

        init(_ parent: EpubDocumentPicker) {
            self.parent = parent
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first {
                parent.onPick(url)
            } else {
                parent.onCancel()
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onCancel()
        }
    }
}
