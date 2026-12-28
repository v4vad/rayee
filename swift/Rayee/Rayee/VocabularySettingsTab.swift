//
//  VocabularySettingsTab.swift
//  Rayee
//
//  Settings → Dictionary
//

import SwiftUI

struct VocabularySettingsTab: View {
    @ObservedObject var settings = SettingsManager.shared
    @State private var newVocabularyWord = ""
    @State private var editing: EditedCorrection?

    var body: some View {
        Form {
            correctionsSection

            Section {
                HStack {
                    TextField("Add a word or name", text: $newVocabularyWord)
                        .onSubmit(addWord)
                    Button("Add", action: addWord)
                        .disabled(trimmedWord.isEmpty)
                }
            } header: {
                Text("Words to Listen For")
                Text("Hints for names and technical terms. Only Whisper models use them: Parakeet and Apple's don't.")
            }

            Section {
                if settings.vocabularyList.isEmpty {
                    Text("No words yet")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(settings.vocabularyList, id: \.self) { word in
                        HStack {
                            Text(word)
                            Spacer()
                            Button {
                                settings.removeVocabularyWord(word)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("Remove")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { edited in
            CorrectionSheet(
                title: edited.old == nil ? "Add Correction" : "Edit Correction",
                wrong: edited.old ?? "", right: edited.right
            ) { wrong, right in
                var corrections = settings.corrections
                if let old = edited.old { corrections.remove(wrong: old) }
                corrections.set(wrong: wrong, right: right)
                settings.corrections = corrections
            }
        }
    }

    // MARK: - Corrections

    /// The correction open in the sheet. `old` is its wrong spelling so far, nil for a new one
    private struct EditedCorrection: Identifiable {
        let id = UUID()
        var old: String?
        var right = ""
    }

    private var correctionsSection: some View {
        Section {
            if settings.corrections.groups.isEmpty {
                Text("No corrections yet")
                    .foregroundStyle(.secondary)
            }
            ForEach(settings.corrections.groups) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.right)
                    ForEach(group.wrongs, id: \.self) { wrong in
                        correctionRow(wrong, right: group.right)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Add Correction…") { editing = EditedCorrection() }
            }
        } header: {
            Text("Corrections")
            Text("When Rayee gets a name wrong, tell it what to write instead. Works with every speech model.")
        }
    }

    private func correctionRow(_ wrong: String, right: String) -> some View {
        HStack(spacing: 10) {
            Text("instead of “\(wrong)”")
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                editing = EditedCorrection(old: wrong, right: right)
            } label: {
                Image(systemName: "pencil")
            }
            .help("Edit")
            .accessibilityLabel("Edit “\(wrong)”")
            Button {
                settings.corrections.remove(wrong: wrong)
            } label: {
                Image(systemName: "minus.circle.fill")
            }
            .help("Remove")
            .accessibilityLabel("Remove “\(wrong)”")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
    }

    // MARK: - Words for Whisper

    private var trimmedWord: String {
        newVocabularyWord.trimmingCharacters(in: .whitespaces)
    }

    private func addWord() {
        guard !trimmedWord.isEmpty else { return }
        settings.addVocabularyWord(newVocabularyWord)
        newVocabularyWord = ""
    }
}

#Preview {
    VocabularySettingsTab()
        .frame(width: 540, height: 420)
}
