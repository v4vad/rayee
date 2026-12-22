//
//  RecordingSettingsTab.swift
//  Rayee
//
//  Settings → Recording: live words, Apple's language, and when recording stops by itself.
//

import SwiftUI

struct RecordingSettingsTab: View {
    @ObservedObject var settings = SettingsManager.shared
    @ObservedObject private var languages = LivePreviewLanguages.shared

    /// True when Apple can't recognize the chosen language (checked once the list has loaded)
    private var previewUnsupported: Bool {
        guard languages.hasLoaded else { return false }
        return !languages.isAvailable || !languages.options.contains { $0.id == settings.livePreviewLanguage }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Show words while I speak", isOn: $settings.livePreviewEnabled)
            } footer: {
                Text("See your words in the recorder as you speak. The pasted text still comes from your speech model.")
            }

            Section {
                HStack {
                    Picker("Apple's language", selection: $settings.livePreviewLanguage) {
                        // Keep the saved choice selectable even if it isn't in the list
                        if !languages.options.contains(where: { $0.id == settings.livePreviewLanguage }) {
                            Text(settings.livePreviewLanguage).tag(settings.livePreviewLanguage)
                        }
                        ForEach(languages.options) { option in
                            Text(option.name).tag(option.id)
                        }
                    }
                    if let progress = languages.state.downloadProgress {
                        if progress > 0 {
                            ProgressView(value: progress)
                                .progressViewStyle(.linear)
                                .frame(width: 60)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text("Downloading…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                if previewUnsupported {
                    Text("Apple's recognizer doesn't know this language on this Mac. Whisper models work as usual.")
                } else {
                    Text("What Apple's recognizer listens for: in the live words, and when Apple writes your text. Whisper models find the language by themselves.")
                }
            }

            Section {
                LabeledContent("Stop after silence") {
                    HStack(spacing: 10) {
                        Slider(
                            value: $settings.silenceDuration,
                            in: Config.minSilenceDuration...Config.maxSilenceDuration,
                            step: 5
                        )
                        .labelsHidden()
                        .frame(width: 180)
                        Text("\(Int(settings.silenceDuration)) s")
                            .monospacedDigit()
                            .frame(width: 32, alignment: .trailing)
                    }
                }
                LabeledContent("Longest recording", value: "5 minutes")
            } footer: {
                Text("When you stop talking, recording ends after this many seconds. You can always stop sooner with your shortcut.")
            }

            Section {
                Toggle("Noisy room mode", isOn: $settings.adaptiveVADEnabled)
            } footer: {
                Text("Listens to the room for a moment when you start, so background noise isn't mistaken for speech.")
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .onChange(of: settings.livePreviewLanguage) { _, newValue in
            languages.choose(newValue)
        }
        .task {
            await languages.load()
            languages.choose(settings.livePreviewLanguage)
        }
    }
}
