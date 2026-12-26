import SwiftUI
import AppKit

/// Equatable lightweight row view: no live relative-date timers, no heavy text diffing.
private struct HistoryRowView: View, Equatable {
    let row: HistoryRowSummary
    let dateLabel: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.fileName)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)

            Text(row.previewText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            Text(dateLabel)
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .combine)
        .badge(row.formatLabel)
    }
}

@MainActor
private final class HistoryViewModel: ObservableObject {
    @Published var searchText: String = ""
    @Published var matchedIDs: Set<UUID>? = nil
    @Published var dateLabels: [UUID: String] = [:]
    @Published var selection: Set<UUID> = []
    @Published var showClearConfirmation = false

    private var searchTask: Task<Void, Never>?
    private let ruFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        f.locale = Locale(identifier: "ru_RU")
        return f
    }()
    private let enFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        f.locale = Locale(identifier: "en_US")
        return f
    }()

    func refreshDateLabels(for rows: [HistoryRowSummary], isRu: Bool) {
        let formatter = isRu ? ruFormatter : enFormatter
        let now = Date()
        var map: [UUID: String] = [:]
        map.reserveCapacity(rows.count)
        for row in rows {
            map[row.id] = formatter.localizedString(for: row.createdAt, relativeTo: now)
        }
        dateLabels = map
    }

    func updateSearch(query: String, history: HistoryStore) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            matchedIDs = nil
            return
        }
        searchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            let ids = await history.searchIDs(query: trimmed)
            guard !Task.isCancelled else { return }
            self?.matchedIDs = ids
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

    private var visibleRows: [HistoryRowSummary] {
        guard let matchedIDs = viewModel.matchedIDs else { return history.rows }
        return history.rows.filter { matchedIDs.contains($0.id) }
    }

    var body: some View {
        Group {
            if history.rows.isEmpty {
                ContentUnavailableView(
                    l10n.historyEmpty,
                    systemImage: "clock.arrow.circlepath"
                )
            } else {
                List(visibleRows, selection: $viewModel.selection) { row in
                    HistoryRowView(
                        row: row,
                        dateLabel: viewModel.dateLabels[row.id] ?? ""
                    )
                    .equatable()
                    .tag(row.id)
                }
                .listStyle(.inset)
                .searchable(text: $viewModel.searchText, placement: .sidebar, prompt: l10n.historySearchPlaceholder)
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if ids.count == 1, let id = ids.first, let item = history.item(id: id) {
                        Button(l10n.copy) {
                            onCopy(item)
                        }
                        if let url = item.sourceURL {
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
                    if let id = ids.first, let item = history.item(id: id) {
                        onSelect(item)
                    }
                }
                .onChange(of: viewModel.searchText) { _, newValue in
                    viewModel.updateSearch(query: newValue, history: history)
                }
                .onChange(of: viewModel.selection) { _, newIDs in
                    guard newIDs.count == 1,
                          let newID = newIDs.first,
                          newID != activeItemID,
                          let item = history.item(id: newID) else { return }
                    onSelect(item)
                }
                .onDeleteCommand {
                    if !viewModel.selection.isEmpty {
                        deleteItems(viewModel.selection)
                    }
                }
                .overlay {
                    if visibleRows.isEmpty && !viewModel.searchText.isEmpty {
                        ContentUnavailableView.search(text: viewModel.searchText)
                    }
                }
                .safeAreaBar(edge: .bottom) {
                    HStack {
                        Text(l10n.historyCount(history.rows.count))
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
            let expected: Set<UUID> = activeItemID.map { [$0] } ?? []
            if viewModel.selection != expected {
                viewModel.selection = expected
            }
            viewModel.refreshDateLabels(for: history.rows, isRu: l10n.isRu)
        }
        .onChange(of: history.rows.count) { _, _ in
            viewModel.refreshDateLabels(for: history.rows, isRu: l10n.isRu)
            if !viewModel.searchText.isEmpty {
                viewModel.updateSearch(query: viewModel.searchText, history: history)
            }
        }
        .onChange(of: l10n.isRu) { _, isRu in
            viewModel.refreshDateLabels(for: history.rows, isRu: isRu)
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
