//
//  HistoryView.swift
//  Rayee
//
//  Settings → History: past dictations by day. Search, copy, open and delete them.
//

import SwiftUI

struct HistoryView: View {
    @ObservedObject var historyManager = HistoryManager.shared
    var settings = SettingsManager.shared

    @State private var searchText = ""
    @State private var searchTask: DispatchWorkItem?

    @State private var selection: Set<UUID> = []
    /// Dictations showing their whole text and details
    @State private var opened: Set<UUID> = []
    /// Dictations showing the text from before the old AI clean-up
    @State private var showingOriginal: Set<UUID> = []
    /// Dictations whose button says "Copied" right now
    @State private var copied: Set<UUID> = []
    @State private var copiedReset: Task<Void, Never>?

    /// The dictation open in the "Correct a Word" sheet
    @State private var correcting: TranscriptionRecord?

    @State private var showingClearConfirmation = false
    /// Decides what counts as Today
    @State private var now = Date()

    /// How long a deleted dictation can be brought back
    private static let undoTime: Duration = .seconds(10)

    var body: some View {
        Group {
            if historyManager.transcriptions.isEmpty && !historyManager.isLoadingMore {
                emptyState
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !historyManager.recentlyDeleted.isEmpty { undoBar }
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: "Search history")
        .onChange(of: searchText) { _, newValue in search(newValue) }
        .toolbar {
            ToolbarItem {
                Menu {
                    Button("Clear All History…", role: .destructive) { showingClearConfirmation = true }
                        .disabled(historyManager.totalCount == 0)
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .menuIndicator(.hidden)
            }
        }
        .alert("Clear All History?", isPresented: $showingClearConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Clear All", role: .destructive) {
                historyManager.clearAllHistory()
                searchText = ""
            }
        } message: {
            Text("This deletes every dictation in your history. You can't undo it.")
        }
        .sheet(item: $correcting) { record in
            CorrectionSheet(title: "Correct a Word", dictation: record.text) { wrong, right in
                settings.corrections.set(wrong: wrong, right: right)
                historyManager.correct(record, with: WordCorrections([wrong: right]))
            }
        }
        .onAppear { now = Date() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in
            now = Date()
        }
        .onDisappear { historyManager.forgetDeleted() }
    }

    // MARK: - Empty

    @ViewBuilder
    private var emptyState: some View {
        if searchText.isEmpty {
            ContentUnavailableView(
                "No Dictations Yet", systemImage: "clock.arrow.circlepath",
                description: Text("What you dictate shows up here."))
        } else {
            ContentUnavailableView.search(text: searchText)
        }
    }

    // MARK: - List

    private var list: some View {
        List(selection: $selection) {
            ForEach(HistoryDay.group(historyManager.transcriptions)) { day in
                Section(HistoryDay.title(for: day.id, now: now)) {
                    ForEach(day.records) { row(for: $0) }
                }
            }
            if historyManager.isLoadingMore {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
            }
        }
        .listStyle(.inset)
        // Right-click, or a double-click to open
        .contextMenu(forSelectionType: UUID.self) { ids in
            if !ids.isEmpty {
                Button("Copy") { copy(ids) }
                if ids.count == 1 {
                    Button("Correct a Word…") { correct(ids) }
                        .keyboardShortcut("e", modifiers: .command)
                }
                Button("Delete", role: .destructive) { delete(ids) }
            }
        } primaryAction: { ids in
            ids.forEach(toggle)
        }
        .onKeyPress(.return) {
            guard !selection.isEmpty else { return .ignored }
            selection.forEach(toggle)
            return .handled
        }
        // ⌘E. The shortcut in the right-click menu only works while that menu is open
        .background {
            Button("Correct a Word…") { correct(selection) }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(selection.count != 1)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .onDeleteCommand { delete(selection) }
        .onCopyCommand {
            guard !selection.isEmpty else { return [] }
            showCopied(selection)
            return [NSItemProvider(object: text(of: selection) as NSString)]
        }
    }

    private func row(for record: TranscriptionRecord) -> some View {
        HistoryRow(
            record: record,
            isOpen: opened.contains(record.id),
            showsOriginal: showingOriginal.contains(record.id),
            isCopied: copied.contains(record.id),
            onToggle: { toggle(record.id) },
            onToggleOriginal: { showingOriginal.formSymmetricDifference([record.id]) },
            onCopy: { copy([record.id]) }
        )
        .accessibilityAction(named: "Copy") { copy([record.id]) }
        .accessibilityAction(named: "Correct a Word") { correct([record.id]) }
        .accessibilityAction(named: "Delete") { delete([record.id]) }
        .onAppear {
            if record.id == historyManager.transcriptions.last?.id { historyManager.loadNextPage() }
        }
    }

    // MARK: - Undo

    private var undoBar: some View {
        let count = historyManager.recentlyDeleted.count
        return VStack(spacing: 0) {
            Divider()
            HStack {
                Text(count == 1 ? "Dictation deleted" : "\(count) dictations deleted")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Undo") { historyManager.undoDelete() }
                    .keyboardShortcut("z", modifiers: .command)
                    .help("Bring back (⌘Z)")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(.background)
        // Starts over with every deletion
        .task(id: count) {
            try? await Task.sleep(for: Self.undoTime)
            if !Task.isCancelled { historyManager.forgetDeleted() }
        }
    }

    // MARK: - Actions

    private func search(_ query: String) {
        searchTask?.cancel()
        let task = DispatchWorkItem {
            selection = []
            historyManager.performSearch(query: query)
        }
        searchTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: task)
    }

    private func toggle(_ id: UUID) {
        opened.formSymmetricDifference([id])
        if !opened.contains(id) { showingOriginal.remove(id) }
    }

    /// What these rows show, in the order of the list
    private func text(of ids: Set<UUID>) -> String {
        historyManager.transcriptions.filter { ids.contains($0.id) }
            .map { showingOriginal.contains($0.id) ? $0.originalText ?? $0.text : $0.text }
            .joined(separator: "\n\n")
    }

    private func copy(_ ids: Set<UUID>) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text(of: ids), forType: .string)
        showCopied(ids)
    }

    private func showCopied(_ ids: Set<UUID>) {
        copied = ids
        AccessibilityNotification.Announcement("Copied").post()
        copiedReset?.cancel()
        copiedReset = Task {
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copied = [] }
        }
    }

    /// Opens the sheet for one dictation
    private func correct(_ ids: Set<UUID>) {
        guard ids.count == 1 else { return }
        correcting = historyManager.transcriptions.first { ids.contains($0.id) }
    }

    private func delete(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        historyManager.deleteTranscriptions(ids: ids)
        selection.subtract(ids)
        AccessibilityNotification.Announcement("Deleted. Press Command Z to undo.").post()
    }
}

// MARK: - Row

/// One dictation: its words, the time, and Copy. Opened, it also shows which speech model wrote it.
private struct HistoryRow: View {
    let record: TranscriptionRecord
    let isOpen: Bool
    let showsOriginal: Bool
    let isCopied: Bool
    let onToggle: () -> Void
    let onToggleOriginal: () -> Void
    let onCopy: () -> Void

    private var shortened: String? { isOpen ? nil : DictationText.shortened(record.text) }

    private var words: String {
        if showsOriginal, let original = record.originalText { return original }
        return shortened ?? record.text
    }

    private var time: String { record.timestamp.formatted(date: .omitted, time: .shortened) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(words)
                    .fixedSize(horizontal: false, vertical: true)
                if shortened != nil {
                    Button("Show All", action: onToggle)
                        .buttonStyle(.link)
                }
                HStack(spacing: 4) {
                    Text(isOpen ? "\(time) · Written by \(SpeechModelChoice.historyName(record.modelUsed))" : time)
                        .foregroundStyle(.secondary)
                    if isOpen && record.wasTransformed {
                        Text("·").foregroundStyle(.secondary)
                        Button(showsOriginal ? "Show edited" : "Show original", action: onToggleOriginal)
                            .buttonStyle(.link)
                    }
                }
                .font(.subheadline)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onCopy) {
                // Both labels take up room, so the button doesn't change size
                ZStack {
                    Text("Copy").opacity(isCopied ? 0 : 1)
                    Text("Copied").opacity(isCopied ? 1 : 0)
                }
            }
            .controlSize(.small)
            .accessibilityLabel(isCopied ? "Copied" : "Copy")

            Button(action: onToggle) {
                Image(systemName: "chevron.down")
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
                    .frame(width: 16, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(isOpen ? "Hide details" : "Show details")
            .accessibilityLabel(isOpen ? "Hide details" : "Show details")
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }
}

#Preview {
    HistoryView()
        .frame(width: 450, height: 350)
}
