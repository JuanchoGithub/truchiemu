import Foundation
import CoreGraphics

/// An RGB color in the source frame, normalized to 0...1.
struct TranslationRGBColor: Sendable {
    var red: Float
    var green: Float
    var blue: Float

    static let black = TranslationRGBColor(red: 0, green: 0, blue: 0)
}

/// A single region of text detected on a game frame, with its recognized
/// source text and the screen-space bounding box (in texture pixels,
/// origin top-left).
struct TranslationTextRegion: Identifiable, Sendable {
    let id: Int
    /// Recognized source text.
    let sourceText: String
    /// Translated text (populated after translation).
    var translatedText: String
    /// Bounding box in texture pixel coordinates, origin top-left.
    let boundingBox: CGRect
    /// Confidence score (0...1).
    let confidence: Float
    /// Dominant local background color behind the source text, used to erase
    /// the original glyphs before drawing the translation.
    var backgroundColor: TranslationRGBColor = .black
}

/// Result of a full OCR + translate pass for one frame.
struct TranslationFrameResult: Sendable {
    /// All detected text regions on this frame.
    let regions: [TranslationTextRegion]
    /// Source frame dimensions (what OCR ran on, e.g. 256×224 for NES).
    let frameSize: CGSize
}
