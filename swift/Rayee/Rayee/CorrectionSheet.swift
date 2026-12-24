//
//  CorrectionSheet.swift
//  Rayee
//
//  The small window for one correction: what Rayee writes, and what it should write.
//  Settings → Dictionary uses it to add and edit, History to correct a word in a dictation.
//

import SwiftUI

struct CorrectionSheet: View {
    let title: String
    /// The dictation being corrected, if there is one
    var dictation: String?
    @State var wrong = ""
    @State var right = ""
    let onSave: (_ wrong: String, _ right: String) -> Void

    @Environment(\.dismiss) private var dismiss

    private var isUsable: Bool { WordCorrections.isUsable(wrong: wrong, right: right) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            if let dictation {
                ScrollView {
                    Text(dictation)
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 110)
                .fixedSize(horizontal: false, vertical: true)
            }

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text(wrongLabel)
                        .gridColumnAlignment(.trailing)
                    TextField(wrongLabel, text: $wrong, prompt: example("clot code"))
                }
                GridRow {
                    Text(rightLabel)
                    TextField(rightLabel, text: $right, prompt: example("Claude Code"))
                }
            }
            .textFieldStyle(.roundedBorder)
            .labelsHidden()

            Text(note)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(wrong, right)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isUsable)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private var wrongLabel: String { dictation == nil ? "When Rayee writes" : "Rayee wrote" }
    private var rightLabel: String { dictation == nil ? "Write this instead" : "It should be" }

    /// Next to a real dictation, an example could be mistaken for a filled-in answer
    private func example(_ text: String) -> Text { Text(verbatim: dictation == nil ? text : "") }

    private var note: String {
        guard let dictation else { return "Only whole words change. Capitals in the first box don't matter." }
        if isUsable, WordCorrections([wrong: right]).apply(to: dictation) == dictation {
            return "Those words aren't in this dictation, so only future ones will change."
        }
        return "Changes this dictation and future ones."
    }
}

#Preview {
    CorrectionSheet(title: "Correct a Word", dictation: "Open clot code and run it.") { _, _ in }
}
