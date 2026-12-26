import Foundation
import CoreGraphics

/// A single region of text detected on a game frame, with its recognized
/// Japanese source text and the screen-space bounding box (in texture pixels,
/// origin top-left).
struct TranslationTextRegion: Identifiable, Sendable {
    let id: Int
    /// Recognized Japanese source text.
    let sourceText: String
    /// Translated text (populated after translation).
    var translatedText: String
    /// Bounding box in texture pixel coordinates, origin top-left.
    let boundingBox: CGRect
    /// Confidence score (0...1).
    let confidence: Float
}

/// Result of a full OCR + translate pass for one frame.
struct TranslationFrameResult: Sendable {
    /// All detected text regions on this frame.
    let regions: [TranslationTextRegion]
    /// Source frame dimensions (what OCR ran on, e.g. 256×224 for NES).
    let frameSize: CGSize
    /// Destination/drawable dimensions (what the overlay renders on, e.g. window size).
    let drawableSize: CGSize
}
