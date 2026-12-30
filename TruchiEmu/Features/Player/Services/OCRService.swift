import Foundation
import Vision
import MetalKit
import AppKit
import CoreGraphics

/// Intermediate pixel analysis of one Vision observation.
private struct OCRPixelAnalysis {
    let minX: Int
    let maxX: Int
    let minY: Int
    let maxY: Int
    /// Empty column runs inside the tight box (absolute x coordinates, inclusive).
    let gaps: [(start: Int, end: Int)]
}

private struct OCRRawObservation {
    let region: TranslationTextRegion
    let candidate: VNRecognizedText
}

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
            guard let rgba = Self.rgbaBytes(from: data, width: width, height: height, pixelFormat: pixelFormat),
                  let cgImage = Self.makeCGImage(rgba: rgba, width: width, height: height) else {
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
                var rawObservations: [OCRRawObservation] = []
                let w = CGFloat(width)
                let h = CGFloat(height)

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
                    let rect = CGRect(
                        x: box.origin.x * w,
                        y: (1.0 - box.origin.y - box.size.height) * h,
                        width: box.size.width * w,
                        height: box.size.height * h
                    )

                    let region = TranslationTextRegion(
                        id: index,
                        sourceText: recognizedText,
                        translatedText: "",
                        boundingBox: rect,
                        confidence: Float(confidence)
                    )
                    rawObservations.append(OCRRawObservation(region: region, candidate: candidate))
                }

                // Tighten each Vision box to the actual text pixels and split
                // wide lines that contain several menu columns.
                let analyses = rawObservations.map { observation -> OCRPixelAnalysis? in
                    Self.analyzeDetection(observation.region, rgba: rgba, width: width, height: height)
                }

                let candidateGapLists = analyses.map { analysis -> [(start: Int, end: Int)] in
                    guard let analysis else { return [] }
                    return Self.candidateGaps(for: analysis)
                }

                // A gap between columns on two different text rows (aligned
                // at the same x) marks a table/menu layout. Split all its
                // column gaps; a single dialogue line keeps its word spaces.
                var isTableRow = Array(repeating: false, count: rawObservations.count)
                for i in rawObservations.indices {
                    guard let analysisI = analyses[i], !candidateGapLists[i].isEmpty else { continue }
                    let heightI = analysisI.maxY - analysisI.minY + 1
                    let centerYI = Double(analysisI.minY + analysisI.maxY) / 2.0
                    for j in rawObservations.indices where j != i && !isTableRow[i] {
                        guard let analysisJ = analyses[j], !candidateGapLists[j].isEmpty else { continue }
                        let heightJ = analysisJ.maxY - analysisJ.minY + 1
                        let centerYJ = Double(analysisJ.minY + analysisJ.maxY) / 2.0
                        let verticalLimit = Double(max(heightI, heightJ)) * 3.0
                        guard abs(centerYI - centerYJ) <= max(verticalLimit, 8.0) else { continue }
                        for gapI in candidateGapLists[i] {
                            let widthI = Double(gapI.end - gapI.start + 1)
                            let centerXI = (Double(gapI.start) + Double(gapI.end) + 1.0) / 2.0
                            for gapJ in candidateGapLists[j] {
                                let widthJ = Double(gapJ.end - gapJ.start + 1)
                                let centerXJ = (Double(gapJ.start) + Double(gapJ.end) + 1.0) / 2.0
                                let tolerance = max(2.5, min(widthI, widthJ) * 0.35)
                                if abs(centerXI - centerXJ) <= tolerance {
                                    isTableRow[i] = true
                                    isTableRow[j] = true
                                    break
                                }
                            }
                            if isTableRow[i] { break }
                        }
                    }
                }

                var finalRegions: [TranslationTextRegion] = []
                for (index, observation) in rawObservations.enumerated() {
                    guard let analysis = analyses[index] else {
                        finalRegions.append(observation.region)
                        continue
                    }

                    let candidateGaps = candidateGapLists[index]
                    let splitGaps: [(start: Int, end: Int)]
                    if isTableRow[index] {
                        splitGaps = candidateGaps
                    } else {
                        let height = Double(analysis.maxY - analysis.minY + 1)
                        splitGaps = candidateGaps.filter {
                            Double($0.end - $0.start + 1) >= height * 0.9
                        }
                    }

                    if splitGaps.isEmpty {
                        let tightBox = CGRect(
                            x: analysis.minX,
                            y: analysis.minY,
                            width: analysis.maxX - analysis.minX + 1,
                            height: analysis.maxY - analysis.minY + 1
                        )
                        let background = Self.dominantColor(
                            rgba, width: width,
                            minX: analysis.minX, maxX: analysis.maxX,
                            minY: analysis.minY, maxY: analysis.maxY
                        )
                        finalRegions.append(TranslationTextRegion(
                            id: observation.region.id,
                            sourceText: observation.region.sourceText,
                            translatedText: "",
                            boundingBox: tightBox,
                            confidence: observation.region.confidence,
                            backgroundColor: background
                        ))
                        continue
                    }

                    let boundaries = splitGaps.map { gap in
                        (Double(gap.start) + Double(gap.end) + 1.0) / 2.0
                    }
                    let charBoxes = Self.characterBoxes(for: observation.candidate, width: width, height: height)
                    let segmentCount = splitGaps.count + 1
                    var segmentStrings = Array(repeating: "", count: segmentCount)
                    var currentSegment = 0

                    for (text, box) in charBoxes {
                        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            segmentStrings[currentSegment].append(text)
                            continue
                        }
                        var segment = currentSegment
                        if let box, box.width > 0 {
                            let centerX = Double(box.midX)
                            segment = 0
                            for (boundaryIndex, boundary) in boundaries.enumerated() where centerX > boundary {
                                segment = boundaryIndex + 1
                            }
                        }
                        if segment >= segmentCount { segment = segmentCount - 1 }
                        segmentStrings[segment].append(text)
                        currentSegment = segment
                    }
                    segmentStrings = segmentStrings.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

                    let segmentRanges: [(minX: Int, maxX: Int)] = (0..<segmentCount).map { segment in
                        let minX = segment == 0 ? analysis.minX : splitGaps[segment - 1].end + 1
                        let maxX = segment == splitGaps.count ? analysis.maxX : splitGaps[segment].start - 1
                        return (minX, maxX)
                    }

                    if segmentStrings.contains(where: { $0.isEmpty }) {
                        let widths = segmentRanges.map { Double(max(0, $0.maxX - $0.minX + 1)) }
                        segmentStrings = Self.fallbackSplit(
                            text: observation.region.sourceText,
                            segmentCount: segmentCount,
                            segmentWidths: widths
                        )
                    }

                    for segment in 0..<segmentCount {
                        let range = segmentRanges[segment]
                        guard range.minX <= range.maxX, !segmentStrings[segment].isEmpty else { continue }

                        let tight = Self.tightBox(
                            minX: range.minX, maxX: range.maxX,
                            minY: analysis.minY, maxY: analysis.maxY,
                            rgba: rgba, width: width
                        ) ?? (range.minX, range.maxX, analysis.minY, analysis.maxY)
                        let box = CGRect(
                            x: tight.0,
                            y: tight.2,
                            width: tight.1 - tight.0 + 1,
                            height: tight.3 - tight.2 + 1
                        )
                        let background = Self.dominantColor(
                            rgba, width: width,
                            minX: tight.0, maxX: tight.1,
                            minY: tight.2, maxY: tight.3
                        )
                        finalRegions.append(TranslationTextRegion(
                            id: observation.region.id,
                            sourceText: segmentStrings[segment],
                            translatedText: "",
                            boundingBox: box,
                            confidence: observation.region.confidence,
                            backgroundColor: background
                        ))
                    }
                }

                // Merge remaining word fragments on the same line, then give
                // deterministic reading-order ids.
                regions = Self.mergeBoxes(finalRegions).enumerated().map { newId, region in
                    TranslationTextRegion(
                        id: newId,
                        sourceText: region.sourceText,
                        translatedText: region.translatedText,
                        boundingBox: region.boundingBox,
                        confidence: region.confidence,
                        backgroundColor: region.backgroundColor
                    )
                }
            } catch {
                #if LOG_DEBUG
                LoggerService.debug(category: "OCR", "OCR request failed: \(error.localizedDescription)")
                #endif
            }

            return regions
        }.value
    }

    // MARK: - Pixel analysis

    /// Converts any supported core pixel format to RGBA8888 bytes.
    private nonisolated static func rgbaBytes(from data: Data, width: Int, height: Int, pixelFormat: MTLPixelFormat) -> [UInt8]? {
        guard width > 0, height > 0 else { return nil }
        let pixelCount = width * height
        var rgba = [UInt8](repeating: 0, count: pixelCount * 4)

        switch pixelFormat {
        case .bgra8Unorm:
            let byteCount = pixelCount * 4
            guard data.count >= byteCount else { return nil }
            data.withUnsafeBytes { ptr in
                guard let base = ptr.bindMemory(to: UInt8.self).baseAddress else { return }
                for i in 0..<pixelCount {
                    let j = i * 4
                    rgba[j] = base[j + 2]
                    rgba[j + 1] = base[j + 1]
                    rgba[j + 2] = base[j]
                    rgba[j + 3] = 0xFF
                }
            }
        case .rgba8Unorm, .rgba8Unorm_srgb:
            let byteCount = pixelCount * 4
            guard data.count >= byteCount else { return nil }
            data.copyBytes(to: &rgba, count: byteCount)
            for i in 0..<pixelCount { rgba[i * 4 + 3] = 0xFF }
        case .b5g6r5Unorm:
            let byteCount = pixelCount * 2
            guard data.count >= byteCount else { return nil }
            data.withUnsafeBytes { ptr in
                guard let base = ptr.baseAddress?.assumingMemoryBound(to: UInt16.self) else { return }
                for i in 0..<pixelCount {
                    let pixel = base[i].littleEndian
                    rgba[i * 4] = UInt8(Int((pixel >> 11) & 0x1F) << 3)
                    rgba[i * 4 + 1] = UInt8(Int((pixel >> 5) & 0x3F) << 2)
                    rgba[i * 4 + 2] = UInt8(Int(pixel & 0x1F) << 3)
                    rgba[i * 4 + 3] = 0xFF
                }
            }
        case .r8Unorm:
            guard data.count >= pixelCount else { return nil }
            data.withUnsafeBytes { ptr in
                guard let base = ptr.bindMemory(to: UInt8.self).baseAddress else { return }
                for i in 0..<pixelCount {
                    let gray = base[i]
                    rgba[i * 4] = gray
                    rgba[i * 4 + 1] = gray
                    rgba[i * 4 + 2] = gray
                    rgba[i * 4 + 3] = 0xFF
                }
            }
        default:
            return nil
        }
        return rgba
    }

    private nonisolated static func makeCGImage(rgba: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(
            width: width, height: height,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue).union(.byteOrder32Big),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    private nonisolated static func isInk(_ rgba: [UInt8], pixelIndex: Int,
                                         bgR: Double, bgG: Double, bgB: Double) -> Bool {
        let j = pixelIndex * 4
        let dr = abs(Double(rgba[j]) - bgR)
        let dg = abs(Double(rgba[j + 1]) - bgG)
        let db = abs(Double(rgba[j + 2]) - bgB)
        return dr + dg + db > 75.0
    }

    /// Finds the dominant (most frequent) RGB color in a pixel rectangle.
    private nonisolated static func dominantColor(_ rgba: [UInt8], width: Int,
                                                   minX: Int, maxX: Int,
                                                   minY: Int, maxY: Int) -> TranslationRGBColor {
        guard minX <= maxX, minY <= maxY else { return .black }
        var counts: [Int: Int] = [:]
        var sumR: [Int: Int] = [:]
        var sumG: [Int: Int] = [:]
        var sumB: [Int: Int] = [:]
        for y in minY...maxY {
            let rowBase = y * width * 4
            for x in minX...maxX {
                let j = rowBase + x * 4
                let r = Int(rgba[j])
                let g = Int(rgba[j + 1])
                let b = Int(rgba[j + 2])
                let key = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3)
                counts[key, default: 0] += 1
                sumR[key, default: 0] += r
                sumG[key, default: 0] += g
                sumB[key, default: 0] += b
            }
        }
        guard let best = counts.max(by: { $0.value < $1.value })?.key,
              let count = counts[best], count > 0 else { return .black }
        return TranslationRGBColor(
            red: Float(sumR[best, default: 0]) / Float(count) / 255.0,
            green: Float(sumG[best, default: 0]) / Float(count) / 255.0,
            blue: Float(sumB[best, default: 0]) / Float(count) / 255.0
        )
    }

    /// Tightens a Vision observation to the text's ink pixels and finds empty
    /// vertical gaps between character/column strokes.
    private nonisolated static func analyzeDetection(_ region: TranslationTextRegion,
                                                     rgba: [UInt8], width: Int, height: Int) -> OCRPixelAnalysis? {
        let rect = region.boundingBox
        let x0 = max(0, Int(floor(rect.minX)))
        let x1 = min(width - 1, Int(ceil(rect.maxX)) - 1)
        let y0 = max(0, Int(floor(rect.minY)))
        let y1 = min(height - 1, Int(ceil(rect.maxY)) - 1)
        guard x0 <= x1, y0 <= y1 else { return nil }

        let bg = dominantColor(rgba, width: width, minX: x0, maxX: x1, minY: y0, maxY: y1)
        let bgR = Double(bg.red) * 255.0
        let bgG = Double(bg.green) * 255.0
        let bgB = Double(bg.blue) * 255.0

        // Pick the text row band with the most ink inside the Vision box.
        // Vision boxes for adjacent lines can overlap; this keeps only the
        // line that belongs to this observation.
        var rowCounts = [Int](repeating: 0, count: y1 - y0 + 1)
        for y in y0...y1 {
            var count = 0
            for x in x0...x1 {
                if isInk(rgba, pixelIndex: y * width + x, bgR: bgR, bgG: bgG, bgB: bgB) {
                    count += 1
                }
            }
            rowCounts[y - y0] = count
        }

        var rowRuns: [(start: Int, end: Int, total: Int)] = []
        var runStart: Int?
        var lastNonEmpty = -1
        var runTotal = 0
        for y in y0...y1 {
            let count = rowCounts[y - y0]
            if count > 0 {
                if let start = runStart {
                    // A single completely empty pixel row separates adjacent
                    // text lines (tight line spacing in menu panels).
                    if y - lastNonEmpty > 1 {
                        rowRuns.append((start, lastNonEmpty, runTotal))
                        runStart = y
                        runTotal = 0
                    }
                } else {
                    runStart = y
                    runTotal = 0
                }
                runTotal += count
                lastNonEmpty = y
            }
        }
        if let start = runStart {
            rowRuns.append((start, lastNonEmpty, runTotal))
        }
        guard let band = rowRuns.max(by: { $0.total < $1.total }) else { return nil }

        // Find the tight horizontal ink range inside that row band.
        var colInk = [Bool](repeating: false, count: x1 - x0 + 1)
        for x in x0...x1 {
            for y in band.start...band.end {
                if isInk(rgba, pixelIndex: y * width + x, bgR: bgR, bgG: bgG, bgB: bgB) {
                    colInk[x - x0] = true
                    break
                }
            }
        }
        guard let firstInk = colInk.firstIndex(of: true),
              let lastInk = colInk.lastIndex(of: true) else { return nil }
        let minX = x0 + firstInk
        let maxX = x0 + lastInk

        var gaps: [(start: Int, end: Int)] = []
        var gapStart: Int?
        for x in minX...maxX {
            let hasInk = colInk[x - x0]
            if !hasInk {
                if gapStart == nil { gapStart = x }
            } else if let start = gapStart {
                gaps.append((start, x - 1))
                gapStart = nil
            }
        }
        if let start = gapStart, start <= maxX {
            gaps.append((start, maxX))
        }

        return OCRPixelAnalysis(minX: minX, maxX: maxX, minY: band.start, maxY: band.end, gaps: gaps)
    }

    /// Returns the tight ink bounding box within the given pixel rectangle.
    private nonisolated static func tightBox(minX: Int, maxX: Int, minY: Int, maxY: Int,
                                             rgba: [UInt8], width: Int) -> (Int, Int, Int, Int)? {
        guard minX <= maxX, minY <= maxY else { return nil }
        let bg = dominantColor(rgba, width: width, minX: minX, maxX: maxX, minY: minY, maxY: maxY)
        let bgR = Double(bg.red) * 255.0
        let bgG = Double(bg.green) * 255.0
        let bgB = Double(bg.blue) * 255.0
        var inkMinX = Int.max
        var inkMaxX = Int.min
        var inkMinY = Int.max
        var inkMaxY = Int.min
        for y in minY...maxY {
            for x in minX...maxX {
                if isInk(rgba, pixelIndex: y * width + x, bgR: bgR, bgG: bgG, bgB: bgB) {
                    inkMinX = min(inkMinX, x)
                    inkMaxX = max(inkMaxX, x)
                    inkMinY = min(inkMinY, y)
                    inkMaxY = max(inkMaxY, y)
                }
            }
        }
        guard inkMinX <= inkMaxX, inkMinY <= inkMaxY else { return nil }
        return (inkMinX, inkMaxX, inkMinY, inkMaxY)
    }

    private nonisolated static func candidateGaps(for analysis: OCRPixelAnalysis) -> [(start: Int, end: Int)] {
        let height = Double(analysis.maxY - analysis.minY + 1)
        let minimumWidth = max(3.0, height * 0.35)
        return analysis.gaps.filter {
            Double($0.end - $0.start + 1) >= minimumWidth
        }
    }

    private nonisolated static func characterBoxes(for candidate: VNRecognizedText,
                                                   width: Int, height: Int) -> [(String, CGRect?)] {
        let text = candidate.string
        let w = CGFloat(width)
        let h = CGFloat(height)
        var boxes: [(String, CGRect?)] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            let range = index..<next
            let piece = String(text[range])
            var pixelBox: CGRect?
            if let rectObservation = try? candidate.boundingBox(for: range) {
                let box = rectObservation.boundingBox
                if box.width > 0, box.height > 0 {
                    pixelBox = CGRect(
                        x: box.minX * w,
                        y: (1.0 - box.maxY) * h,
                        width: box.width * w,
                        height: box.height * h
                    )
                }
            }
            boxes.append((piece, pixelBox))
            index = next
        }
        return boxes
    }

    private nonisolated static func fallbackSplit(text: String, segmentCount: Int,
                                                  segmentWidths: [Double]) -> [String] {
        let tokens = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if tokens.count == segmentCount { return tokens }

        let characters = Array(text.filter { !$0.isWhitespace })
        guard !characters.isEmpty else {
            return Array(repeating: "", count: segmentCount)
        }
        let totalWidth = segmentWidths.reduce(0, +)
        var result = Array(repeating: "", count: segmentCount)
        var characterIndex = 0
        for segment in 0..<segmentCount {
            let count: Int
            if segment == segmentCount - 1 {
                count = characters.count - characterIndex
            } else if totalWidth > 0 {
                count = Int((segmentWidths[segment] / totalWidth * Double(characters.count)).rounded())
            } else {
                count = characters.count / segmentCount
            }
            let end = min(characters.count, characterIndex + max(0, count))
            if characterIndex < end {
                result[segment] = String(characters[characterIndex..<end])
            }
            characterIndex = end
        }
        return result
    }

    // MARK: - Box merging

    /// Merge text boxes that are fragments of the same word/phrase on one line.
    ///
    /// Gaps larger than about a third of the text height are kept separate so
    /// menu columns stay independent regions.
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
            let horizontalGap = b.minX - a.maxX
            let closeOnLine = minH > 0 && horizontalGap >= -minH * 0.5 && horizontalGap <= minH * 0.35

            // Segments split from the same Vision observation must stay apart.
            let differentSource = current.id != next.id
            if differentSource && similarHeight && verticalOverlap >= minH * 0.5 && closeOnLine {
                let left = a.minX <= b.minX ? current : next
                let right = a.minX <= b.minX ? next : current
                let union = a.union(b)
                current = TranslationTextRegion(
                    id: left.id,
                    sourceText: left.sourceText + " " + right.sourceText,
                    translatedText: "",
                    boundingBox: union,
                    confidence: max(left.confidence, right.confidence),
                    backgroundColor: left.backgroundColor
                )
            } else {
                merged.append(current)
                current = next
            }
        }
        merged.append(current)

        return merged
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
