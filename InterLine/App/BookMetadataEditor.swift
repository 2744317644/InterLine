import PhotosUI
import SwiftData
import SwiftUI
import UIKit
import InterLineCore

/// 电子书与漫画共用的元数据编辑面板：封面、书名、作者、系列、出版信息与简介。
struct BookMetadataEditor: View {
    let book: Book

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: Field?

    @State private var draft: BookMetadataDraft
    @State private var existingCover: UIImage?
    @State private var newCover: UIImage?
    @State private var scrapeBaseDraft: BookMetadataDraft?
    @State private var pickerItem: PhotosPickerItem?
    @State private var isLoadingCover = false
    @State private var isSaving = false
    @State private var isScraping = false
    @State private var showDiscardDialog = false
    @State private var errorMessage: String?

    private enum Field: Hashable {
        case title, author, series, seriesIndex, publisher, publishDate, language, isbn, subjects, summary
    }

    init(book: Book) {
        self.book = book
        _draft = State(initialValue: BookMetadataDraft(book: book))
    }

    private var hasChanges: Bool { !draft.matches(book) }
    private var canSave: Bool {
        !draft.trimmedTitle.isEmpty && hasChanges && !isSaving && !isLoadingCover
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemGroupedBackground).ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        heroCard
                        basicCard
                        publishingCard
                        summaryCard
                        fileCard
                        Text("仅更新本机书库中的展示信息，不会修改原始文件。")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .padding(.top, 2)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("编辑元数据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if hasChanges { showDiscardDialog = true } else { dismiss() }
                    }
                        .disabled(isSaving)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        focusedField = nil
                        isScraping = true
                    } label: {
                        Label("Bangumi 刮削", systemImage: "sparkles")
                    }
                    .disabled(isSaving)
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { focusedField = nil }
                }
            }
            .sheet(isPresented: $isScraping) {
                BangumiScraperSheet(
                    initialQuery: draft.trimmedTitle.isEmpty ? book.title : draft.trimmedTitle,
                    currentDraft: draft,
                    hasExistingCover: newCover != nil || existingCover != nil || book.hasCover,
                    parentFolderID: book.folderID
                ) { updated in
                    // CR-406：基于最新 draft 增量合并本次刮削实际修改的字段，不覆盖用户继续输入的内容。
                    mergeScrapedDraft(updated, base: scrapeBaseDraft ?? draft)
                }
                .onAppear {
                    if scrapeBaseDraft == nil { scrapeBaseDraft = draft }
                }
            }
            .onChange(of: isScraping) { _, isPresented in
                if !isPresented { scrapeBaseDraft = nil }
            }
            // CR-407：有未保存修改时取消/返回需二次确认，避免一键丢弃。
            .confirmationDialog("放弃对书籍信息的修改？", isPresented: $showDiscardDialog, titleVisibility: .visible) {
                Button("放弃修改", role: .destructive) { dismiss() }
                Button("继续编辑", role: .cancel) {}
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
                existingCover = await CoverImages.load(book.fileHash, bookID: book.id, pixels: 900)
            }
            .task(id: pickerItem) {
                guard let pickerItem else { return }
                isLoadingCover = true
                defer {
                    // 只有仍是当前这次选择时才复位：被取消的旧任务不能清掉新任务的加载指示器。
                    if self.pickerItem == pickerItem { isLoadingCover = false }
                }
                do {
                    let data = try await pickerItem.loadTransferable(type: Data.self)
                    guard !Task.isCancelled else { return }
                    guard let data, let image = UIImage(data: data),
                          let prepared = BookMetadataChanges.encodeCover(image) else {
                        errorMessage = "无法读取所选图片。"
                        return
                    }
                    newCover = UIImage(data: prepared)
                    draft.coverData = prepared
                } catch {
                    guard !Task.isCancelled else { return }
                    errorMessage = "无法读取所选图片。"
                }
            }
        }
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(hasChanges && !isSaving)
    }

    // MARK: - 卡片

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
                    coverPreview
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更换封面")

                VStack(alignment: .leading, spacing: 6) {
                    Text(draft.trimmedTitle.isEmpty ? "未命名书籍" : draft.trimmedTitle)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                        .foregroundStyle(draft.trimmedTitle.isEmpty ? Color.secondary : Color.primary)
                    Text(draft.trimmedAuthor.isEmpty ? "未知作者" : draft.trimmedAuthor)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if !detailLine.isEmpty {
                        Text(detailLine)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        if book.contentKind == "comic" {
                            badge("漫画", icon: "photo.stack")
                        } else {
                            badge("电子书", icon: "book.closed")
                        }
                        badge(book.fileFormat.uppercased())
                        if book.pageCount > 0 {
                            badge("\(book.pageCount) 页")
                        }
                    }
                    .padding(.top, 2)
                    Spacer(minLength: 8)
                    Label(coverHint, systemImage: draft.coverData != nil ? "checkmark.circle.fill" : "photo.on.rectangle.angled")
                        .font(.caption)
                        .foregroundStyle(draft.coverData != nil ? Color.accentColor : Color.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
        }
        .cardBackground()
    }

    private var basicCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            cardHeader("书籍信息", icon: "book.closed.fill")
            fieldRow("书名", icon: "book.fill", text: $draft.title,
                     field: .title, submit: .next,
                     error: draft.trimmedTitle.isEmpty ? "书名不能为空" : nil)
            rowDivider
            fieldRow("作者", icon: "person.fill", text: $draft.author,
                     field: .author)
            rowDivider
            fieldRow("系列", icon: "rectangle.stack.fill", text: $draft.series,
                     field: .series)
            rowDivider
            fieldRow("系列卷号", icon: "number", text: $draft.seriesIndex,
                     field: .seriesIndex, keyboard: .numbersAndPunctuation,
                     autocapitalization: .never, autocorrectionDisabled: true)
            rowDivider
            fieldRow("出版社", icon: "building.2.fill", text: $draft.publisher,
                     field: .publisher)
        }
        .cardBackground()
    }

    private var publishingCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            cardHeader("出版信息", icon: "calendar")
            fieldRow("出版日期", icon: "calendar", text: $draft.publishDate,
                     field: .publishDate)
            rowDivider
            fieldRow("语言", icon: "globe", text: $draft.language,
                     field: .language, autocapitalization: .never, autocorrectionDisabled: true)
            rowDivider
            fieldRow("ISBN", icon: "barcode", text: $draft.isbn,
                     field: .isbn, keyboard: .numbersAndPunctuation,
                     autocapitalization: .never, autocorrectionDisabled: true)
            rowDivider
            fieldRow("标签分类", icon: "tag.fill", text: $draft.subjects,
                     field: .subjects)
        }
        .cardBackground()
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            cardHeader("内容简介", icon: "text.alignleft")
            TextEditor(text: $draft.summary)
                .focused($focusedField, equals: .summary)
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 120)
                .overlay(alignment: .topLeading) {
                    if draft.summary.isEmpty {
                        Text("暂无简介")
                            .font(.body)
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 5)
                            .padding(.top, 8)
                            .allowsHitTesting(false)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
        .cardBackground()
    }

    private var fileCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            cardHeader("文件信息", icon: "doc.fill")
            infoRow("类型", value: book.contentKind == "comic" ? "漫画" : "电子书")
            rowDivider
            infoRow("格式", value: book.fileFormat.uppercased())
            if book.pageCount > 0 {
                rowDivider
                infoRow("页数", value: "\(book.pageCount)")
            }
            rowDivider
            infoRow("导入时间", value: book.addedAt.formatted(date: .abbreviated, time: .omitted))
        }
        .cardBackground()
    }

    // MARK: - 组件

    private var coverPreview: some View {
        let image = newCover ?? existingCover
        return ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle().fill(Color(.tertiarySystemGroupedBackground))
                VStack(spacing: 6) {
                    Image(systemName: book.contentKind == "comic" ? "photo" : "book.closed")
                        .font(.title3)
                    Text("选择封面")
                        .font(.caption2)
                }
                .foregroundStyle(.secondary)
            }
            if isLoadingCover {
                ProgressView()
                    .padding(8)
                    .background(.ultraThinMaterial, in: Circle())
            }
        }
        .frame(width: 96, height: 138)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "camera.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(.black.opacity(0.6), in: Circle())
                .padding(5)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.14), radius: 6, y: 3)
    }

    private var detailLine: String {
        [draft.series, draft.publisher, draft.publishDate]
            .compactMap(BookMetadataDraft.clean)
            .joined(separator: " · ")
    }

    private var coverHint: String {
        if isLoadingCover { return "正在读取所选图片…" }
        return draft.coverData != nil ? "已选择新封面，保存后生效" : "点按封面从相册更换"
    }

    private func badge(_ text: String, icon: String? = nil) -> some View {
        HStack(spacing: 3) {
            if let icon {
                Image(systemName: icon).font(.caption2)
            }
            Text(text).font(.caption.weight(.medium))
        }
        .foregroundStyle(Color.accentColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.accentColor.opacity(0.12), in: Capsule())
    }

    private func cardHeader(_ title: String, icon: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 6)
    }

    private var rowDivider: some View {
        Divider().padding(.leading, 58)
    }

    private func fieldRow(
        _ label: String,
        icon: String,
        text: Binding<String>,
        field: Field,
        submit: SubmitLabel = .next,
        keyboard: UIKeyboardType = .default,
        autocapitalization: TextInputAutocapitalization = .sentences,
        autocorrectionDisabled: Bool = false,
        error: String? = nil
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 30, height: 30)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("", text: text)
                    .focused($focusedField, equals: field)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .keyboardType(keyboard)
                    .textInputAutocapitalization(autocapitalization)
                    .autocorrectionDisabled(autocorrectionDisabled)
                    .submitLabel(submit)
                    .onSubmit { advance(from: field) }
                if let error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private func infoRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    private func advance(from field: Field) {
        switch field {
        case .title: focusedField = .author
        case .author: focusedField = .series
        case .series: focusedField = .seriesIndex
        case .seriesIndex: focusedField = .publisher
        case .publisher: focusedField = .publishDate
        case .publishDate: focusedField = .language
        case .language: focusedField = .isbn
        case .isbn: focusedField = .subjects
        case .subjects, .summary: focusedField = nil
        }
    }

    // MARK: - 保存

    private func mergeScrapedDraft(_ updated: BookMetadataDraft, base: BookMetadataDraft) {
        var merged = draft
        if updated.title != base.title { merged.title = updated.title }
        if updated.author != base.author { merged.author = updated.author }
        if updated.series != base.series { merged.series = updated.series }
        if updated.seriesIndex != base.seriesIndex { merged.seriesIndex = updated.seriesIndex }
        if updated.publisher != base.publisher { merged.publisher = updated.publisher }
        if updated.publishDate != base.publishDate { merged.publishDate = updated.publishDate }
        if updated.language != base.language { merged.language = updated.language }
        if updated.isbn != base.isbn { merged.isbn = updated.isbn }
        if updated.subjects != base.subjects { merged.subjects = updated.subjects }
        if updated.summary != base.summary { merged.summary = updated.summary }
        if updated.bangumiSubjectID != base.bangumiSubjectID { merged.bangumiSubjectID = updated.bangumiSubjectID }
        draft = merged
        if updated.coverData != base.coverData, let data = updated.coverData, let image = UIImage(data: data) {
            newCover = image
        }
    }

    private func save() {
        guard !draft.trimmedTitle.isEmpty else { return }
        focusedField = nil
        isSaving = true
        let bookID = book.id
        let draft = self.draft
        let container = context.container
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await BookMetadataChanges.waitAndSave(
                    bookID: bookID,
                    draft: draft,
                    in: container,
                    // CR-417：编辑器里清空邦古 ID 时显式解除旧关联。
                    clearBangumiAssociation: draft.bangumiSubjectID == nil
                )
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private extension View {
    func cardBackground() -> some View {
        background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.05), lineWidth: 0.5)
            )
    }
}
