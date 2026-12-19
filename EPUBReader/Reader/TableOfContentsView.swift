import SwiftUI

struct TableOfContentsView: View {
    @ObservedObject var viewModel: ReaderViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var entries: [TOCEntry] = []
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView()
                } else if entries.isEmpty {
                    Text("本书没有目录")
                        .foregroundStyle(.secondary)
                } else {
                    List(entries) { entry in
                        Button {
                            viewModel.go(to: entry.link)
                            dismiss()
                        } label: {
                            Text(entry.title)
                                .lineLimit(2)
                                .padding(.leading, CGFloat(entry.depth) * 16)
                        }
                        .foregroundStyle(.primary)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .task {
            entries = await viewModel.tableOfContents()
            isLoading = false
        }
    }
}