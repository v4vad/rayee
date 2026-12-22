//
//  ModelRow.swift
//  Rayee
//
//  One speech model as a Settings row: its name, why to pick it, its size, then its one button.
//

import SwiftUI

enum ModelRowStatus: Equatable {
    case notDownloaded
    case downloading(progress: Double?)  // Percent; nil = not known
    case ready
    case loading
    case error(String)
}

struct ModelRow: View {
    let name: String
    var isRecommended = false
    let description: String
    /// Size, whether it's on this Mac, and so on
    let details: [String]
    /// The exact model, where several share a plain name
    var technicalName: String?
    let isActive: Bool
    let status: ModelRowStatus
    let onUse: () -> Void
    var onCancel: (() -> Void)?
    var onDelete: (() -> Void)?

    var body: some View {
        LabeledContent {
            statusView
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(name)
                    if isRecommended {
                        Text("Recommended")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: .capsule)
                    }
                }
                Group {
                    Text(description)
                    Text(details.joined(separator: " · "))
                    if let technicalName { Text(technicalName).textSelection(.enabled) }
                    if case .error(let message) = status {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.multicolor)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private var statusView: some View {
        switch status {
        case .notDownloaded:
            useButton("Download & Use")

        case .downloading(let progress):
            HStack(spacing: 8) {
                if let progress {
                    ProgressView(value: progress, total: 100)
                        .frame(width: 70)
                    Text("\(Int(progress))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                } else {
                    ProgressView()
                        .controlSize(.small)
                    Text("Downloading…")
                        .foregroundStyle(.secondary)
                }
                if let onCancel {
                    Button("Cancel", action: onCancel)
                        .accessibilityLabel("Cancel downloading \(name)")
                }
            }

        case .ready:
            HStack(spacing: 8) {
                if isActive {
                    Label("In Use", systemImage: "checkmark")
                        .foregroundStyle(.secondary)
                } else {
                    useButton("Use")
                }
                if let onDelete {
                    Button(role: .destructive, action: onDelete) {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("Delete from this Mac")
                    .accessibilityLabel("Delete \(name) from this Mac")
                }
            }

        case .loading:
            ProgressView()
                .controlSize(.small)

        case .error:
            useButton("Try Again")
        }
    }

    private func useButton(_ title: String) -> some View {
        Button(title, action: onUse)
            .accessibilityLabel("\(title), \(name)")
    }
}
