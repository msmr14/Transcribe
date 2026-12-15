import SwiftUI
import AppKit

@MainActor
private final class HistoryViewModel: ObservableObject {
    @Published var searchText: String = ""
    @Published var selection: UUID?
    @Published var showClearConfirmation = false
}

struct HistoryView: View {
    @ObservedObject var history: HistoryStore
    let activeItemID: UUID?
    let l10n: L10n
    let onSelect: (TranscriptionHistoryItem) -> Void
    let onCopy: (TranscriptionHistoryItem) -> Void

    @StateObject private var viewModel = HistoryViewModel()

    private var filteredItems: [TranscriptionHistoryItem] {
        let query = viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return history.items }
        return history.items.filter { item in
            item.fileName.localizedCaseInsensitiveContains(query)
                || item.text.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        Group {
            if history.items.isEmpty {
                ContentUnavailableView(
                    l10n.historyEmpty,
                    systemImage: "clock.arrow.circlepath"
                )
            } else {
                List(filteredItems, selection: $viewModel.selection) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.fileName)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Text(item.previewText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)

                        Text(item.createdAt, format: .relative(presentation: .named))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .badge(item.format.displayName)
                    .tag(item.id)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            deleteItem(item.id)
                        } label: {
                            Label(l10n.deleteItem, systemImage: "trash")
                        }
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .scrollEdgeEffectStyle(.soft, for: .all)
                .searchable(text: $viewModel.searchText, placement: .sidebar, prompt: l10n.historySearchPlaceholder)
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let id = ids.first, let item = history.items.first(where: { $0.id == id }) {
                        Button(l10n.copy) {
                            onCopy(item)
                        }
                        if let url = item.sourceURL {
                            Button(l10n.revealInFinder) {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                        Divider()
                        Button(l10n.deleteItem, role: .destructive) {
                            deleteItem(item.id)
                        }
                    }
                } primaryAction: { ids in
                    if let id = ids.first, let item = history.items.first(where: { $0.id == id }) {
                        onSelect(item)
                    }
                }
                .onChange(of: viewModel.selection) { _, newID in
                    guard let newID,
                          newID != activeItemID,
                          let item = history.items.first(where: { $0.id == newID }) else { return }
                    onSelect(item)
                }
                .onDeleteCommand {
                    if let id = viewModel.selection {
                        deleteItem(id)
                    }
                }
                .overlay {
                    if filteredItems.isEmpty && !viewModel.searchText.isEmpty {
                        ContentUnavailableView.search(text: viewModel.searchText)
                    }
                }
                .safeAreaBar(edge: .bottom) {
                    HStack {
                        Spacer()
                        Button(role: .destructive) {
                            viewModel.showClearConfirmation = true
                        } label: {
                            Label(l10n.clearHistory, systemImage: "trash")
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
        }
        .onAppear {
            viewModel.selection = activeItemID
        }
        .onChange(of: activeItemID) { _, newID in
            if viewModel.selection != newID {
                viewModel.selection = newID
            }
        }
        .alert(l10n.clearHistoryConfirmTitle, isPresented: $viewModel.showClearConfirmation) {
            Button(l10n.cancel, role: .cancel) {}
            Button(l10n.clearHistory, role: .destructive) {
                history.clearAll()
                viewModel.selection = nil
            }
        } message: {
            Text(l10n.clearHistoryConfirmMessage)
        }
    }

    private func deleteItem(_ id: UUID) {
        history.delete(id: id)
        if viewModel.selection == id {
            viewModel.selection = nil
        }
    }
}
