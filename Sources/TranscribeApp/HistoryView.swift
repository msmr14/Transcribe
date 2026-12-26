import SwiftUI
import AppKit

@MainActor
private final class HistoryViewModel: ObservableObject {
    @Published var searchText: String = "" {
        didSet {
            debounceSearch()
        }
    }
    @Published var committedSearchText: String = ""
    @Published var selection: Set<UUID> = []
    @Published var showClearConfirmation = false
    private var debounceTask: Task<Void, Never>?

    private func debounceSearch() {
        debounceTask?.cancel()
        let current = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.isEmpty {
            committedSearchText = ""
            return
        }
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.committedSearchText = current
        }
    }
}

struct HistoryView: View {
    @ObservedObject var history: HistoryStore
    let activeItemID: UUID?
    let l10n: L10n
    let onSelect: (TranscriptionHistoryItem) -> Void
    let onCopy: (TranscriptionHistoryItem) -> Void
    let onDeleteActive: (Set<UUID>) -> Void
    let onClearAll: () -> Void

    @StateObject private var viewModel = HistoryViewModel()

    private var filteredItems: [TranscriptionHistoryItem] {
        let query = viewModel.committedSearchText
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
                    .accessibilityElement(children: .combine)
                    .badge(item.format.displayName)
                    .tag(item.id)
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .scrollEdgeEffectStyle(.soft, for: .all)
                .searchable(text: $viewModel.searchText, placement: .sidebar, prompt: l10n.historySearchPlaceholder)
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if ids.count == 1, let id = ids.first, let item = history.items.first(where: { $0.id == id }) {
                        Button(l10n.copy) {
                            onCopy(item)
                        }
                        if let url = item.sourceURL, FileManager.default.fileExists(atPath: url.path) {
                            Button(l10n.revealInFinder) {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                        Divider()
                    }
                    if !ids.isEmpty {
                        Button(l10n.deleteItem, role: .destructive) {
                            deleteItems(ids)
                        }
                    }
                } primaryAction: { ids in
                    if let id = ids.first, let item = history.items.first(where: { $0.id == id }) {
                        onSelect(item)
                    }
                }
                .onChange(of: viewModel.selection) { _, newIDs in
                    guard newIDs.count == 1,
                          let newID = newIDs.first,
                          newID != activeItemID,
                          let item = history.items.first(where: { $0.id == newID }) else { return }
                    onSelect(item)
                }
                .onDeleteCommand {
                    if !viewModel.selection.isEmpty {
                        deleteItems(viewModel.selection)
                    }
                }
                .overlay {
                    if filteredItems.isEmpty && !viewModel.searchText.isEmpty {
                        ContentUnavailableView.search(text: viewModel.searchText)
                    }
                }
                .safeAreaBar(edge: .bottom) {
                    HStack {
                        Text(l10n.historyCount(history.items.count))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Spacer()
                        Button(role: .destructive) {
                            viewModel.showClearConfirmation = true
                        } label: {
                            Label(l10n.clearHistory, systemImage: "trash")
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .accessibilityLabel(l10n.clearHistory)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
        }
        .onAppear {
            viewModel.selection = activeItemID.map { [$0] } ?? []
        }
        .onChange(of: activeItemID) { _, newID in
            let expected: Set<UUID> = newID.map { [$0] } ?? []
            if viewModel.selection.count <= 1 && viewModel.selection != expected {
                viewModel.selection = expected
            }
        }
        .alert(l10n.clearHistoryConfirmTitle, isPresented: $viewModel.showClearConfirmation) {
            Button(l10n.cancel, role: .cancel) {}
            Button(l10n.clearHistory, role: .destructive) {
                history.clearAll()
                viewModel.selection.removeAll()
                onClearAll()
            }
        } message: {
            Text(l10n.clearHistoryConfirmMessage)
        }
    }

    private func deleteItems(_ ids: Set<UUID>) {
        history.delete(ids: ids)
        viewModel.selection.subtract(ids)
        if let activeItemID, ids.contains(activeItemID) {
            onDeleteActive(ids)
        }
    }
}
