//
//  SimpleMenuView.swift
//  Rayee
//
//  The menu-bar menu: a warning only when something is wrong, then Record, Copy Last
//  Dictation, History, Settings, updates and Quit.
//

import SwiftUI

struct SimpleMenuView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject private var status = SystemStatusMonitor.shared
    @ObservedObject var history = HistoryManager.shared
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Group {
            if let problem = status.problems.first(where: \.isBlocking) {
                Button("⚠︎ \(problem.title) — Fix…") {
                    openSettingsWindow(section: .general)
                }
                Divider()
            }

            Button(action: {
                if appState.status == .recording {
                    appState.stopRecording()
                } else {
                    appState.startTranscription(autoPaste: true)
                }
            }) {
                HStack {
                    Text(recordButtonText)
                    Spacer()
                    Text(SettingsManager.shared.hotkeyConfig.displayString)
                        .foregroundColor(.secondary)
                }
            }
            .disabled(!canRecord)

            Divider()

            Button(action: copyLastDictation) {
                Text("Copy Last Dictation")
                // The menu shows a second text as a smaller line underneath
                if let newest = history.newest { Text(DictationText.firstWords(newest.text)) }
            }
            .disabled(history.newest == nil)

            Button("History…") {
                openSettingsWindow(section: .history)
            }

            Button("Settings…") {
                openSettingsWindow(section: nil)
            }
            .keyboardShortcut(",", modifiers: .command)

            Button("Check for Updates…") {
                UpdateManager.shared.checkForUpdates()
            }
            .disabled(!UpdateManager.shared.canCheckForUpdates)

            Divider()

            Button("Quit Rayee") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        .onAppear { status.refresh() }
    }

    // MARK: - Computed Properties

    private var recordButtonText: String {
        switch appState.status {
        case .ready, .error: return "Record"
        case .recording: return "Stop Recording"
        case .transcribing: return "Transcribing..."
        }
    }

    private var canRecord: Bool {
        appState.status != .transcribing
    }

    // MARK: - Helper Methods

    private func copyLastDictation() {
        guard let newest = history.newest else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(newest.text, forType: .string)
    }

    private func openSettingsWindow(section: SettingsSection?) {
        if let section {
            UserDefaults.standard.set(section.rawValue, forKey: "settingsTab")
            NotificationCenter.default.post(name: .openSettingsSection, object: nil)
        }
        openSettings()
        NSApp.activate()
    }
}
