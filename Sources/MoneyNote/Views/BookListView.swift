import SwiftUI

// MARK: - 账本列表
/// 展示全部账本、切换当前账本、新建、左滑删除（最后一个 / 当前账本由 Store 拦截）。
struct BookListView: View {
    @Environment(Store.self) private var store

    @State private var showAddAlert = false
    @State private var newBookName = ""
    @State private var pendingDeleteBook: Book?

    private var deleteConfirmationPresented: Binding<Bool> {
        Binding(
            get: { pendingDeleteBook != nil },
            set: { isPresented in
                if !isPresented { pendingDeleteBook = nil }
            }
        )
    }

    private func canDelete(_ book: Book) -> Bool {
        store.books.count > 1 && book.id != store.currentBookId
    }

    var body: some View {
        List {
            Section {
                ForEach(store.books) { book in
                    Button {
                        store.switchBook(book.id)
                    } label: {
                        HStack(spacing: Theme.Spacing.s) {
                            Image(systemName: book.icon)
                                .foregroundStyle(Theme.accent)
                                .frame(width: 24)
                                .accessibilityHidden(true)
                            Text(book.name)
                                .foregroundStyle(.primary)
                            Spacer()
                            if book.id == store.currentBookId {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Theme.accent)
                                    .accessibilityLabel("当前账本")
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if canDelete(book) {
                            Button(role: .destructive) {
                                pendingDeleteBook = book
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            } footer: {
                Text("点击账本即可切换，当前账本右侧显示对勾。仅非当前账本且至少保留一个账本时可左滑删除。")
            }
        }
        .navigationTitle("账本")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    newBookName = ""
                    showAddAlert = true
                } label: {
                    Image(systemName: "plus")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("新建账本")
            }
        }
        .confirmationDialog(
            "删除账本？",
            isPresented: deleteConfirmationPresented,
            titleVisibility: .visible,
            presenting: pendingDeleteBook
        ) { book in
            Button("删除", role: .destructive) {
                pendingDeleteBook = nil
                store.deleteBook(book.id)
            }
            Button("取消", role: .cancel) {
                pendingDeleteBook = nil
            }
        } message: { book in
            Text("将删除「\(book.name)」及其全部流水、预算和周期规则。此操作不可撤销。")
        }
        .alert("新建账本", isPresented: $showAddAlert) {
            TextField("账本名称", text: $newBookName)
            Button("取消", role: .cancel) {}
            Button("创建") {
                let name = newBookName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                store.addBook(Book(id: UUID().uuidString, name: name, icon: "book.fill"))
            }
            .disabled(newBookName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("为账本取一个名字，例如「旅行账」。")
        }
    }
}

#Preview {
    NavigationStack {
        BookListView()
            .environment(Store(fileURL: URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("preview-books.json")))
    }
}
