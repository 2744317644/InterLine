import SwiftUI

/// 把选中的书籍移入已有系列或新建系列。
struct MoveToFolderSheet: View {
    let folders: [BookFolder]
    let showsRemoveOption: Bool
    var folderLabel: String = "系列"
    let onMove: (BookFolder?) -> Void
    let onCreate: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var newFolderName = ""

    private var trimmedName: String {
        newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            List {
                if showsRemoveOption {
                    Button {
                        onMove(nil)
                        dismiss()
                    } label: {
                        Label("移出\(folderLabel)（放回书架）", systemImage: "tray.and.arrow.up")
                    }
                }

                Section("新建\(folderLabel)") {
                    HStack {
                        TextField("\(folderLabel)名称", text: $newFolderName)
                        Button("创建") {
                            guard !trimmedName.isEmpty else { return }
                            onCreate(trimmedName)
                            dismiss()
                        }
                        .disabled(trimmedName.isEmpty)
                    }
                }

                Section("移入已有\(folderLabel)") {
                    if folders.isEmpty {
                        Text("还没有\(folderLabel)，在上方新建一个吧。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(folders) { folder in
                        Button {
                            onMove(folder)
                            dismiss()
                        } label: {
                            Label(folder.name, systemImage: "rectangle.stack.fill")
                        }
                    }
                }
            }
            .navigationTitle("移入\(folderLabel)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
