import SwiftUI

/// 把选中的书籍移入已有书夹或新建书夹。
struct MoveToFolderSheet: View {
    let folders: [BookFolder]
    let showsRemoveOption: Bool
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
                        Label("移出书夹（放回书架）", systemImage: "tray.and.arrow.up")
                    }
                }

                Section("选择书夹") {
                    if folders.isEmpty {
                        Text("还没有书夹，在下方新建一个吧。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(folders) { folder in
                        Button {
                            onMove(folder)
                            dismiss()
                        } label: {
                            Label(folder.name, systemImage: "folder.fill")
                        }
                    }
                }

                Section("新建书夹") {
                    HStack {
                        TextField("书夹名称", text: $newFolderName)
                        Button("创建") {
                            guard !trimmedName.isEmpty else { return }
                            onCreate(trimmedName)
                            dismiss()
                        }
                        .disabled(trimmedName.isEmpty)
                    }
                }
            }
            .navigationTitle("移入书夹")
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
