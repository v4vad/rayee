//
//  TranscriptionRecord.swift
//  Rayee
//
//  Data model for storing transcription history.
//  Each record represents one completed transcription with metadata.
//

import Foundation

// A single transcription entry in history
// Stores the transcribed text along with when it happened and which AI model was used
struct TranscriptionRecord: Identifiable, Codable, Equatable {
    let id: UUID           // Unique identifier for this record
    let text: String       // The transcribed text (final version, may be transformed)
    let timestamp: Date    // When the transcription was created
    let modelUsed: String  // Which AI model was used (tiny, small, medium, large)
    let originalText: String?           // Original text before transformation (nil if not transformed)
    let transformationsApplied: String? // Comma-separated list of transforms applied

    // Create a new record with current timestamp
    init(text: String, modelUsed: String, originalText: String? = nil, transformationsApplied: String? = nil) {
        self.id = UUID()
        self.text = text
        self.timestamp = Date()
        self.modelUsed = modelUsed
        self.originalText = originalText
        self.transformationsApplied = transformationsApplied
    }

    // Create a record with all fields (used when loading from database)
    init(id: UUID, text: String, timestamp: Date, modelUsed: String,
         originalText: String? = nil, transformationsApplied: String? = nil) {
        self.id = id
        self.text = text
        self.timestamp = timestamp
        self.modelUsed = modelUsed
        self.originalText = originalText
        self.transformationsApplied = transformationsApplied
    }

    /// Whether this transcription was transformed
    var wasTransformed: Bool {
        originalText != nil && !originalText!.isEmpty
    }
}
