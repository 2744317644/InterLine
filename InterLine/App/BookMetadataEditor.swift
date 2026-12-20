import PhotosUI
import SwiftData
import SwiftUI
import UIKit

/// 电子书与漫画共用的元数据编辑面板：书名、作者与封面。
struct BookMetadataEditor: View {
    let book: Book

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: Field?

    @State private var title: String
    @State private var author: String
    @State private var existingCover: UIImage?
    @State private var pickerItem: PhotosPickerItem?
    @State private var newCover: UIImage?
    @State private var isLoadingCover = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    private enum Field { case title, author }

    init(book: Book) {
        self.book = book
        _title = State(initialValue: book.title)
        _author = State(initialValue: book.author)
    }

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedAuthor: String { author.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasChanges: Bool {
        trimmedTitle != book.title || trimmedAuthor != book.author || newCover != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
                            coverPicker
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("更换封面")
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    Text(isLoadingCover ? "正在读取所选图片…" : "点按封面可从相册选择新图片")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }

                Section("书籍信息") {
                    TextField("书名", text: $title)
                        .focused($focusedField, equals: .title)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .author }
                    TextField("作者", text: $author)
                        .focused($focusedField, equals: .author)
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                    if trimmedTitle.isEmpty {
                        Text("书名不能为空").font(.footnote).foregroundStyle(.red)
                    }
                }

                Section("文件信息") {
                    LabeledContent("类型", value: book.contentKind == "comic" ? "漫画" : "电子书")
                    LabeledContent("格式", value: book.fileFormat.uppercased())
                    if book.pageCount > 0 {
                        LabeledContent("页数", value: "\(book.pageCount)")
                    }
                    LabeledContent("导入时间", value: book.addedAt.formatted(date: .abbreviated, time: .omitted))
                }
            }
            .navigationTitle("编辑元数据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(!hasChanges || trimmedTitle.isEmpty || isSaving || isLoadingCover)
                }
            }
            .alert("保存失败", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .task {
                guard newCover == nil, book.hasCover, existingCover == nil else { return }
                existingCover = await CoverImages.load(book.fileHash, pixels: 900)
            }
            .task(id: pickerItem) {
                guard let pickerItem else { return }
                isLoadingCover = true
                defer { isLoadingCover = false }
                do {
                    let data = try await pickerItem.loadTransferable(type: Data.self)
                    guard !Task.isCancelled else { return }
                    guard let data, let image = UIImage(data: data),
                          let prepared = BookMetadataChanges.encodeCover(image) else {
                        errorMessage = "无法读取所选图片。"
                        return
                    }
                    newCover = UIImage(data: prepared)
                } catch {
                    guard !Task.isCancelled else { return }
                    errorMessage = "无法读取所选图片。"
                }
            }
        }
    }

    private var coverPicker: some View {
        let image = newCover ?? existingCover
        return ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle().fill(Color(.secondarySystemBackground))
                VStack(spacing: 8) {
                    Image(systemName: book.contentKind == "comic" ? "photo" : "book.closed")
                        .font(.title2)
                    Text("选择封面")
                        .font(.footnote)
                }
                .foregroundStyle(.secondary)
            }
            if isLoadingCover {
                ProgressView()
                    .padding(8)
                    .background(.ultraThinMaterial, in: Circle())
            }
        }
        .frame(width: 120, height: 174)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "camera.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(.black.opacity(0.55), in: Circle())
                .padding(6)
        }
        .shadow(radius: 2, y: 1)
    }

    private func save() {
        guard !trimmedTitle.isEmpty else { return }
        focusedField = nil
        isSaving = true
        defer { isSaving = false }
        var coverData: Data?
        if let newCover {
            guard let encoded = BookMetadataChanges.encodeCover(newCover) else {
                errorMessage = "无法处理所选封面图片。"
                return
            }
            coverData = encoded
        }
        do {
            try BookMetadataChanges.save(
                bookID: book.id,
                title: trimmedTitle,
                author: trimmedAuthor,
                coverData: coverData,
                in: context.container
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
