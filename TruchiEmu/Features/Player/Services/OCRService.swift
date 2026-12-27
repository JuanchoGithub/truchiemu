import Foundation
import Vision
import MetalKit
import AppKit
import CoreGraphics

/// Performs OCR on game frames using Apple's Vision framework.
///
/// All Vision work runs off the MainActor render thread via `Task.detached`; the
/// recognized regions are delivered back on the MainActor.
@MainActor
final class OCRService: ObservableObject {
    static let shared = OCRService()

    private init() {}

    /// Preloads the Vision request pipeline to reduce first-frame recognition latency.
    func prewarm() {
        Task.detached(priority: .background) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["ja-JP"]
            request.usesLanguageCorrection = false

            guard let cgImage = Self.makeDummyCGImage() else { return }
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try? handler.perform([request] as [VNRequest])
        }
    }

    /// Runs OCR on raw pixel data from a game frame and returns detected text regions.
    ///
    /// Bounding boxes are expressed in pixel coordinates with origin top-left.
    /// When `sourceLanguage` is `"auto"`, Vision auto-detects the language;
    /// otherwise OCR is tuned to that language (e.g. `"en-US"`).
    func recognizeText(from data: Data, width: Int, height: Int, pixelFormat: MTLPixelFormat, sourceLanguage: String = "auto") async -> [TranslationTextRegion] {
        guard width > 0, height > 0, !data.isEmpty else {
            #if LOG_DEBUG
            LoggerService.debug(category: "OCR", "OCR skipped: empty data \(width)x\(height)")
            #endif
            return []
        }

        return await Task.detached(priority: .userInitiated) {
            guard let cgImage = Self.cgImage(from: data, width: width, height: height, pixelFormat: pixelFormat) else {
                #if LOG_DEBUG
                LoggerService.debug(category: "OCR", "OCR: unable to create CGImage from pixel data")
                #endif
                return [TranslationTextRegion]()
            }

            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            // When sourceLanguage is "auto", leave recognitionLanguages unset
            // so Vision detects the language automatically. Otherwise tune to
            // the requested language (e.g. "en-US", "ja-JP").
            if sourceLanguage != "auto" {
                request.recognitionLanguages = ["\(sourceLanguage)-\(sourceLanguage.uppercased())"]
            }
            request.usesLanguageCorrection = false

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            var regions: [TranslationTextRegion] = []

            do {
                try handler.perform([request] as [VNRequest])
                let observations = request.results ?? []
                var detectedBoxes: [TranslationTextRegion] = []

                for (index, observation) in observations.enumerated() {
                    guard let candidate = observation.topCandidates(1).first else { continue }

                    let recognizedText = candidate.string
                    let confidence = candidate.confidence

                    // Filter out low-confidence detections.
                    guard confidence >= 0.3 else { continue }

                    // Filter out empty or single-character noise.
                    guard recognizedText.count >= 1 else { continue }

                    // Vision reports bounding boxes normalized with origin bottom-left.
                    // Convert to pixel coordinates, origin top-left.
                    let box = observation.boundingBox
                    let w = CGFloat(width)
                    let h = CGFloat(height)
                    let rect = CGRect(
                        x: box.origin.x * w,
                        y: (1.0 - box.origin.y - box.size.height) * h,
                        width: box.size.width * w,
                        height: box.size.height * h
                    )

                    detectedBoxes.append(TranslationTextRegion(
                        id: index,
                        sourceText: recognizedText,
                        translatedText: "",
                        boundingBox: rect,
                        confidence: Float(confidence)
                    ))
                }

                // Merge boxes that belong to the same dialogue line:
                // boxes that overlap vertically and are close horizontally
                // are combined into a single region.
                regions = Self.mergeBoxes(detectedBoxes)
            } catch {
                #if LOG_DEBUG
                LoggerService.debug(category: "OCR", "OCR request failed: \(error.localizedDescription)")
                #endif
            }

            return regions
        }.value
    }

    // MARK: - Box merging

    /// Merge text boxes that belong to the same dialogue line.
    ///
    /// Two boxes are merged only when they are fragments on the same line:
    /// their heights are similar, they overlap substantially in Y, and they
    /// are separated by a small gap (less than half a text height). Separate
    /// menu columns with wider gaps stay as independent regions so their
    /// translated text does not run across multiple columns.
    private nonisolated static func mergeBoxes(_ boxes: [TranslationTextRegion]) -> [TranslationTextRegion] {
        guard boxes.count > 1 else { return boxes }

        // Sort top-to-bottom, left-to-right within a row.
        let sorted = boxes.sorted { b0, b1 in
            let rowTolerance = max(2.0, min(b0.boundingBox.height, b1.boundingBox.height) * 0.35)
            if abs(b0.boundingBox.midY - b1.boundingBox.midY) <= rowTolerance {
                return b0.boundingBox.minX < b1.boundingBox.minX
            }
            return b0.boundingBox.minY < b1.boundingBox.minY
        }

        var merged: [TranslationTextRegion] = []
        var current = sorted[0]

        for next in sorted.dropFirst() {
            let a = current.boundingBox
            let b = next.boundingBox
            let minH = min(a.height, b.height)
            let maxH = max(a.height, b.height)

            // Real vertical overlap: boxes on the same line overlap strongly.
            let verticalOverlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
            // Require similar heights so a tall box does not swallow small ones.
            let similarHeight = minH > 0 && maxH <= minH * 1.35
            // Small horizontal gap: word/character fragments on one line.
            // Negative gap means the boxes already overlap slightly.
            let horizontalGap = b.minX - a.maxX
            let closeOnLine = minH > 0 && horizontalGap >= -minH * 0.5 && horizontalGap <= minH * 0.5

            if similarHeight && verticalOverlap >= minH * 0.5 && closeOnLine {
                let left = a.minX <= b.minX ? current : next
                let right = a.minX <= b.minX ? next : current
                let union = a.union(b)
                current = TranslationTextRegion(
                    id: left.id,
                    sourceText: left.sourceText + " " + right.sourceText,
                    translatedText: "",
                    boundingBox: union,
                    confidence: max(left.confidence, right.confidence)
                )
            } else {
                merged.append(current)
                current = next
            }
        }
        merged.append(current)

        return merged
    }

    // MARK: - Pixel data -> CGImage conversion (runs off MainActor)

    /// Reads raw pixel bytes and creates a CGImage suitable for Vision.
    /// Returns `nil` for empty data or unsupported pixel formats.
    private nonisolated static func cgImage(from data: Data, width: Int, height: Int, pixelFormat: MTLPixelFormat) -> CGImage? {
        guard width > 0, height > 0 else { return nil }

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        var cgImage: CGImage?
        switch pixelFormat {
        case .bgra8Unorm:
            // Memory layout [B, G, R, A]; force alpha opaque so XRGB cores
            // (alpha = 0) don't premultiply the color channels to zero.
            let bytesPerPixel = 4
            let bytesPerRow = width * bytesPerPixel
            let byteCount = width * height * bytesPerPixel
            guard data.count >= byteCount else { return nil }
            var byteArray = [UInt8](repeating: 0, count: byteCount)
            data.copyBytes(to: &byteArray, count: byteCount)
            var rgba = byteArray
            for i in 0..<(width * height) { rgba[i * 4 + 3] = 0xFF }
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
                .union(.byteOrder32Little)
            cgImage = makeCGImage(bytes: rgba, width: width, height: height, bytesPerRow: bytesPerRow,
                                  colorSpace: colorSpace, bitmapInfo: bitmapInfo)
        case .rgba8Unorm, .rgba8Unorm_srgb:
            // Memory layout [R, G, B, A]; force alpha opaque.
            let bytesPerPixel = 4
            let bytesPerRow = width * bytesPerPixel
            let byteCount = width * height * bytesPerPixel
            guard data.count >= byteCount else { return nil }
            var byteArray = [UInt8](repeating: 0, count: byteCount)
            data.copyBytes(to: &byteArray, count: byteCount)
            var rgba = byteArray
            for i in 0..<(width * height) { rgba[i * 4 + 3] = 0xFF }
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
                .union(.byteOrder32Big)
            cgImage = makeCGImage(bytes: rgba, width: width, height: height, bytesPerRow: bytesPerRow,
                                  colorSpace: colorSpace, bitmapInfo: bitmapInfo)
        case .b5g6r5Unorm:
            // 16-bit RGB565 little-endian: B[4:0] G[5:3] | G[2:0] R[4:0]
            let bytesPerPixel = 2
            let bytesPerRow = width * bytesPerPixel
            let byteCount = width * height * bytesPerPixel
            guard data.count >= byteCount else { return nil }
            var rgba = [UInt8](repeating: 0, count: width * height * 4)
            data.withUnsafeBytes { ptr in
                guard let base = ptr.baseAddress?.assumingMemoryBound(to: UInt16.self) else { return }
                for i in 0..<(width * height) {
                    let pixel = base[i].littleEndian
                    let r = Int((pixel >> 11) & 0x1F) << 3
                    let g = Int((pixel >> 5) & 0x3F) << 2
                    let b = Int(pixel & 0x1F) << 3
                    rgba[i * 4] = UInt8(r)
                    rgba[i * 4 + 1] = UInt8(g)
                    rgba[i * 4 + 2] = UInt8(b)
                    rgba[i * 4 + 3] = 0xFF
                }
            }
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
                .union(.byteOrder32Big)
            cgImage = makeCGImage(bytes: rgba, width: width, height: height, bytesPerRow: width * 4,
                                  colorSpace: colorSpace, bitmapInfo: bitmapInfo)
        case .r8Unorm:
            // 8-bit grayscale
            let bytesPerPixel = 1
            let bytesPerRow = width * bytesPerPixel
            let byteCount = width * height * bytesPerPixel
            guard data.count >= byteCount else { return nil }
            var rgba = [UInt8](repeating: 0, count: width * height * 4)
            data.withUnsafeBytes { ptr in
                guard let base = ptr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                for i in 0..<(width * height) {
                    let gray = base[i]
                    rgba[i * 4] = gray
                    rgba[i * 4 + 1] = gray
                    rgba[i * 4 + 2] = gray
                    rgba[i * 4 + 3] = 0xFF
                }
            }
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
                .union(.byteOrder32Big)
            cgImage = makeCGImage(bytes: rgba, width: width, height: height, bytesPerRow: width * 4,
                                  colorSpace: colorSpace, bitmapInfo: bitmapInfo)
        default:
            // Unsupported format (e.g. 16-bit other than RGB565). Cannot create a CGImage for Vision.
            break
        }
        return cgImage
    }

    private nonisolated static func makeCGImage(bytes: [UInt8], width: Int, height: Int,
                                                bytesPerRow: Int, colorSpace: CGColorSpace,
                                                bitmapInfo: CGBitmapInfo) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: width, height: height,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
            space: colorSpace, bitmapInfo: bitmapInfo,
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    private nonisolated static func makeDummyCGImage() -> CGImage? {
        let width = 1, height = 1, bytesPerRow = 4
        var bytes = [UInt8](repeating: 0, count: 4)
        bytes[3] = 0xFF // opaque white pixel
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: width, height: height,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue).union(.byteOrder32Big),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }
}
