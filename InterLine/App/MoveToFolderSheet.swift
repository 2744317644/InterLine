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
                        Label("移回书架（移出\(folderLabel)）", systemImage: "tray.and.arrow.up")
                    }
                }

                Section("新建\(folderLabel)") {
                    HStack(spacing: 10) {
                        Image(systemName: "plus.rectangle.on.folder")
                            .foregroundStyle(Color.accentColor)
                        TextField("\(folderLabel)名称", text: $newFolderName)
                            .textFieldStyle(.plain)
                        Button("创建") {
                            guard !trimmedName.isEmpty else { return }
                            onCreate(trimmedName)
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(trimmedName.isEmpty)
                    }
                    .padding(14)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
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
            .navigationTitle(showsRemoveOption ? "移动至" : "移入\(folderLabel)")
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
