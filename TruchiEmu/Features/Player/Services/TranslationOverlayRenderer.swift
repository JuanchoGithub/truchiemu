import Foundation
import MetalKit
import CoreGraphics
import CoreText
import AppKit

/// Metal-based renderer for the translation overlay.
///
/// Takes a source game frame (`MTLTexture`) and a list of
/// `TranslationTextRegion`s (with `translatedText` populated) and produces
/// a composited texture where each text region is erased and translated text
/// is drawn over it.
///
/// The overlay is composited at source-frame resolution BEFORE the active
/// Metal shader runs. The shader then transforms the translated frame with
/// the same geometry (curvature, overscan) and CRT effects (scanlines, tint,
/// vignette, mask) as the game picture.
@MainActor
final class TranslationOverlayRenderer: ObservableObject {
    static let shared = TranslationOverlayRenderer()

    private var pipelineState: MTLRenderPipelineState?
    private var samplerState: MTLSamplerState?
    private var textSamplerState: MTLSamplerState?
    /// Blank transparent texture bound to texture slot 1 when no text mask exists,
    /// so Metal's validation doesn't complain about an unbound declared texture.
    private var blankTexture: MTLTexture?
    /// Pixel format the current pipeline was built for.
    private var pipelinePixelFormat: MTLPixelFormat = .bgra8Unorm

    /// Source-space rectangles for one translated region: the tight erase
    /// rect and the wider text layout rect (expanded into free space beside
    /// the original text so translations do not wrap unnecessarily).
    private struct RegionLayout {
        let region: TranslationTextRegion
        let eraseRect: CGRect
        let textRect: CGRect
    }

    private init() {}

    // MARK: - Preparation

    /// Pre-creates the render pipeline and sampler state. Call once before
    /// `renderOverlay` (or let `renderOverlay` build them lazily on first
    /// use).
    func prepare(device: MTLDevice) {
        guard pipelineState == nil else { return }
        buildPipeline(device: device, pixelFormat: .rgba8Unorm)
        buildSampler(device: device)
        buildTextSampler(device: device)
        buildBlankTexture(device: device)

        LoggerService.info(category: "TranslationOverlay", "Prepared Metal renderer (device=\(device.name))")
    }

    private func buildBlankTexture(device: MTLDevice) {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .private
        blankTexture = device.makeTexture(descriptor: descriptor)
    }

    private func buildPipeline(device: MTLDevice, pixelFormat: MTLPixelFormat) {
        // The Metal source is embedded here so the renderer stays a single
        // self-contained file (no separate .metal file to maintain).
        let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct TranslationRegion {
            float2 min;       // bounding-box origin in source-frame pixel space
            float2 max;       // bounding-box origin + size
            float4 backgroundColor; // dominant local background color
        };

        struct VertexOut {
            float4 position [[position]];
            float2 texCoord;
        };

        // Per-frame uniform: translation enabled flag
        struct FrameUniforms {
            float translationEnabled;
        };

        vertex VertexOut overlayVertex(uint vid [[vertex_id]]) {
            const float2 positions[4] = {
                float2(-1.0, -1.0), float2( 1.0, -1.0),
                float2(-1.0,  1.0), float2( 1.0,  1.0)
            };
            const float2 coords[4] = {
                float2(0.0, 1.0), float2(1.0, 1.0),
                float2(0.0, 0.0), float2(1.0, 0.0)
            };
            VertexOut out;
            out.position = float4(positions[vid], 0.0, 1.0);
            out.texCoord = coords[vid];
            return out;
        }

        fragment float4 overlayFragment(
            VertexOut in [[stage_in]],
            texture2d<float, access::sample> sourceTexture [[texture(0)]],
            texture2d<float, access::sample> textMask [[texture(1)]],
            sampler sourceSampler [[sampler(0)]],
            sampler textSampler [[sampler(1)]],
            device const TranslationRegion* regions [[buffer(0)]],
            device const uint& regionCount [[buffer(1)]],
            device const float& translationEnabled [[buffer(2)]]
        ) {
            const uint sw = sourceTexture.get_width();
            const uint sh = sourceTexture.get_height();
            if (sw == 0 || sh == 0) { return float4(0.0, 0.0, 0.0, 1.0); }

            // Fragment location in source texture pixel space (origin top-left).
            const float2 srcPix = in.texCoord * float2(float(sw), float(sh));

            // Default: pass the source frame through untouched.
            float4 color = sourceTexture.sample(sourceSampler, in.texCoord);

            // Corner indicator: small box in top-right when translation is on.
            // The overlay is rendered at source resolution before the shader,
            // so size the indicator relative to the source height.
            if (translationEnabled > 0.5) {
                const float boxSize = max(2.0, floor(float(sh) * 0.014));
                const float margin = max(1.0, floor(boxSize / 3.0));
                const float2 iMin = float2(float(sw) - margin - boxSize, margin);
                const float2 iMax = float2(float(sw) - margin, margin + boxSize);
                const bool insideIndicator =
                    srcPix.x >= iMin.x && srcPix.x < iMax.x &&
                    srcPix.y >= iMin.y && srcPix.y < iMax.y;
                if (insideIndicator) {
                    // Pulsing teal box
                    color = float4(0.0, 0.8, 0.8, 0.9);
                } else if (srcPix.x >= iMin.x && srcPix.x < iMax.x &&
                           srcPix.y >= iMin.y - 2.0 && srcPix.y < iMin.y) {
                    // Bottom edge slightly brighter
                    color = float4(0.0, 1.0, 1.0, 0.9);
                }
            }

            // Fade covered source glyphs toward the region's local background
            // color. The 50% mix keeps large boxes from hiding the game art
            // behind them while still reducing the original text contrast.
            for (uint i = 0; i < regionCount; ++i) {
                device const TranslationRegion& r = regions[i];
                const bool inside =
                    srcPix.x >= r.min.x && srcPix.x < r.max.x &&
                    srcPix.y >= r.min.y && srcPix.y < r.max.y;
                if (!inside) { continue; }
                const float eraseOpacity = 0.5;
                color = float4(mix(color.rgb, r.backgroundColor.rgb, eraseOpacity), 1.0);
                break;
            }

            // Composite the premultiplied text mask over the background.
            const float4 mask = textMask.sample(textSampler, in.texCoord);
            if (mask.a > 0.0) {
                color.rgb = mask.rgb + color.rgb * (1.0 - mask.a);
                color.a = 1.0;
            }

            return color;
        }
        """

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: source, options: nil)
        } catch {
            LoggerService.error(category: "TranslationOverlay", "Metal library compile error: \(error.localizedDescription)")
            return
        }
        guard let vertexFunction = library.makeFunction(name: "overlayVertex"),
              let fragmentFunction = library.makeFunction(name: "overlayFragment") else {
            LoggerService.error(category: "TranslationOverlay", "Failed to find overlay shader functions")
            return
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertexFunction
        desc.fragmentFunction = fragmentFunction
        desc.colorAttachments[0].pixelFormat = pixelFormat

        do {
            pipelineState = try device.makeRenderPipelineState(descriptor: desc)
            pipelinePixelFormat = pixelFormat
            LoggerService.info(category: "TranslationOverlay", "Built overlay render pipeline (pixelFormat=\(pixelFormat.rawValue))")
        } catch {
            LoggerService.error(category: "TranslationOverlay", "Failed to build overlay render pipeline: \(error)")
        }
    }

    private func buildSampler(device: MTLDevice) {
        let desc = MTLSamplerDescriptor()
        desc.minFilter = .nearest
        desc.magFilter = .nearest
        desc.mipFilter = .nearest
        desc.sAddressMode = .clampToEdge
        desc.tAddressMode = .clampToEdge
        desc.rAddressMode = .clampToEdge
        samplerState = device.makeSamplerState(descriptor: desc)
    }

    private func buildTextSampler(device: MTLDevice) {
        let desc = MTLSamplerDescriptor()
        desc.minFilter = .linear
        desc.magFilter = .linear
        desc.mipFilter = .linear
        desc.sAddressMode = .clampToEdge
        desc.tAddressMode = .clampToEdge
        desc.rAddressMode = .clampToEdge
        textSamplerState = device.makeSamplerState(descriptor: desc)
    }

    /// Computes the erase rect and horizontally expanded text layout rect for
    /// each region in source-frame coordinates.
    private func makeRegionLayouts(regions: [TranslationTextRegion], sourceSize: CGSize) -> [RegionLayout] {
        let bounds = CGRect(origin: .zero, size: sourceSize)
        return regions.enumerated().map { index, region in
            let bb = region.boundingBox
            let padX = max(1.5, bb.width * 0.02)
            let padY = max(1.5, bb.height * 0.10)
            let eraseRect = CGRect(
                x: bb.minX - padX,
                y: bb.minY - padY,
                width: bb.width + padX * 2,
                height: bb.height + padY * 2
            ).intersection(bounds)

            let centerX = bb.midX
            var leftBound: CGFloat = 0
            var rightBound: CGFloat = sourceSize.width
            for (otherIndex, other) in regions.enumerated() where otherIndex != index {
                let ob = other.boundingBox
                let overlap = min(bb.maxY, ob.maxY) - max(bb.minY, ob.minY)
                let minHeight = min(bb.height, ob.height)
                guard minHeight > 0, overlap >= minHeight * 0.5 else { continue }
                if ob.midX < centerX {
                    leftBound = max(leftBound, (ob.maxX + bb.minX) / 2)
                } else if ob.midX > centerX {
                    rightBound = min(rightBound, (bb.maxX + ob.minX) / 2)
                }
            }

            // Keep a clear gutter between columns on the same row so
            // neighboring translations never touch.
            let gutter = max(1.5, bb.height * 0.2)
            let baseHalf = bb.width / 2 + padX
            let availableLeft = max(0, centerX - leftBound - gutter)
            let availableRight = max(0, rightBound - centerX - gutter)
            let halfWidth = max(baseHalf, min(availableLeft, availableRight))
            let textRect = CGRect(
                x: centerX - halfWidth,
                y: eraseRect.minY,
                width: halfWidth * 2,
                height: eraseRect.height
            ).intersection(bounds)
            return RegionLayout(region: region, eraseRect: eraseRect, textRect: textRect)
        }
    }

    /// Renders all translated text regions to a single mask texture at `size`.
    /// Uses CoreGraphics so fonts, kerning, and wrapping are handled by the OS.
    ///
    /// - Parameters:
    ///   - layouts: Precomputed region layouts (only regions with non-empty
    ///     translatedText are drawn).
    ///   - sourceSize: Dimensions of the OCR source frame.
    ///   - gameRect: Rect in destination pixels where the source frame is presented.
    ///   - size: Destination texture size.
    ///   - device: Metal device (used to create the texture from the CGImage).
    /// - Returns: An MTLTexture with the rendered text, or nil if rendering fails.
    private func renderTextMask(
        layouts: [RegionLayout],
        sourceSize: CGSize,
        gameRect: CGRect,
        size: CGSize,
        device: MTLDevice
    ) -> MTLTexture? {
        let width = Int(size.width)
        let height = Int(size.height)
        guard width > 0, height > 0,
              sourceSize.width > 0, sourceSize.height > 0 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bytesPerRow = width * 4
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Clear to fully transparent.
        context.clear(CGRect(origin: .zero, size: size))

        // Flip Y: CoreGraphics origin is bottom-left, Metal origin is top-left.
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)

        let scaleX = gameRect.width / sourceSize.width
        let scaleY = gameRect.height / sourceSize.height

        for layout in layouts {
            let region = layout.region
            guard !region.translatedText.isEmpty else { continue }

            let textRect = layout.textRect
            let destTextRect = CGRect(
                x: gameRect.minX + textRect.minX * scaleX,
                y: gameRect.minY + textRect.minY * scaleY,
                width: textRect.width * scaleX,
                height: textRect.height * scaleY
            )

            // Clamp to the game picture.
            let clampedRect = destTextRect.intersection(gameRect)
            guard clampedRect.width > 0, clampedRect.height > 0 else { continue }

            // Pick a contrasting text color from the erased background using
            // sRGB relative luminance (black has more contrast above ~0.179).
            let background = region.backgroundColor
            func linearize(_ value: Float) -> Double {
                let v = Double(max(0, min(1, value)))
                return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            let relativeLuminance = 0.2126 * linearize(background.red)
                + 0.7152 * linearize(background.green)
                + 0.0722 * linearize(background.blue)
            let useDarkText = relativeLuminance > 0.179

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byWordWrapping

            // Choose the largest font size whose wrapped text fits completely
            // inside the box, so long translations never extend past the
            // original text slot. Verified with a real CoreText frame (the
            // visible range must cover the whole string), not a width estimate.
            let maxFontSize = min(clampedRect.height * 0.9, 48.0)
            let minFontSize: CGFloat = 5.0
            var fontSize = maxFontSize
            var fittedSize: CGSize?
            var finalFontSize: CGFloat?
            while fontSize >= minFontSize {
                let candidateFont = CTFontCreateWithName("Menlo" as CFString, fontSize, nil)
                let probe = NSAttributedString(
                    string: region.translatedText,
                    attributes: [.font: candidateFont, .paragraphStyle: paragraph]
                )
                let probeFramesetter = CTFramesetterCreateWithAttributedString(probe)
                var fitRange = CFRange()
                let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
                    probeFramesetter,
                    CFRangeMake(0, 0),
                    nil,
                    CGSize(width: clampedRect.width, height: .greatestFiniteMagnitude),
                    &fitRange
                )
                if suggested.width <= clampedRect.width + 0.5,
                   suggested.height <= clampedRect.height + 0.5 {
                    let path = CGPath(rect: CGRect(origin: .zero, size: clampedRect.size), transform: nil)
                    let probeFrame = CTFramesetterCreateFrame(probeFramesetter, CFRangeMake(0, 0), path, nil)
                    if CTFrameGetVisibleStringRange(probeFrame).length >= probe.length {
                        fittedSize = suggested
                        finalFontSize = fontSize
                        break
                    }
                }
                fontSize -= 1.0
            }

            let drawFontSize = finalFontSize ?? minFontSize
            let font = CTFontCreateWithName("Menlo" as CFString, drawFontSize, nil)

            let shadow = NSShadow()
            shadow.shadowOffset = CGSize(width: 2, height: 2)
            shadow.shadowBlurRadius = 2.0
            shadow.shadowColor = useDarkText
                ? NSColor.white.withAlphaComponent(0.85)
                : NSColor.black.withAlphaComponent(0.9)

            let attrString = NSAttributedString(
                string: region.translatedText,
                attributes: [
                    .font: font,
                    .foregroundColor: useDarkText ? NSColor(calibratedWhite: 0.08, alpha: 1.0) : NSColor.white,
                    .shadow: shadow,
                    .paragraphStyle: paragraph
                ]
            )

            // Vertically center the text block inside the box.
            let textHeight = min(fittedSize?.height ?? clampedRect.height, clampedRect.height)
            let frameRect = CGRect(
                x: clampedRect.minX,
                y: clampedRect.minY + (clampedRect.height - textHeight) / 2,
                width: clampedRect.width,
                height: textHeight
            )
            let framesetter = CTFramesetterCreateWithAttributedString(attrString)
            let path = CGPath(rect: frameRect, transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, nil)

            // Draw the frame upright and left-to-right inside the box. The
            // context has a global Y-flip (Metal top-left origin), so flip Y
            // around the frame center to cancel it. Clip to the text rect so
            // glyph overhang never leaks onto neighboring UI.
            context.saveGState()
            context.clip(to: clampedRect)
            context.translateBy(x: frameRect.midX, y: frameRect.midY)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: -frameRect.midX, y: -frameRect.midY)
            CTFrameDraw(frame, context)
            context.restoreGState()
        }

        guard let cgImage = context.makeImage() else { return nil }

        // Create MTLTexture directly from the CGImage's pixel data.
        // CGContext with premultipliedLast alpha produces RGBA8888 data.
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }

        guard let provider = cgImage.dataProvider,
              let data = CFDataGetBytePtr(provider.data) else { return nil }

        let region = MTLRegionMake2D(0, 0, width, height)
        texture.replace(region: region, mipmapLevel: 0,
                        withBytes: data, bytesPerRow: bytesPerRow)

        return texture
    }

    // MARK: - Rendering

    /// Renders the translation overlay into `drawableTexture`.
    ///
    /// - Parameters:
    ///   - drawableTexture: Destination texture. The composited result is
    ///     written here and also returned.
    ///   - sourceTexture: The game frame to composite from.
    ///   - regions: Detected text regions. Only regions with non-empty
    ///     `translatedText` are processed.
    ///   - commandBuffer: All Metal commands are encoded into this buffer.
    ///   - device: The Metal device, used to (re)build resources if needed.
    ///   - translationEnabled: Whether translation is currently enabled.
    ///     When true, draws a small corner indicator so the user can see
    ///     the feature is active even before OCR detects text.
    ///   - sourceSize: The size of the source frame that OCR ran on
    ///     (e.g. 256×224 for NES).
    ///   - gameRect: Rect in destination pixels where the source frame is
    ///     presented (the viewport used to draw the game). Region bounding
    ///     boxes are mapped from sourceSize through this rect so they land on
    ///     the actual game picture, not the full drawable (which may include
    ///     letterbox bars).
    /// - Returns: The composited texture (`drawableTexture`).
    func renderOverlay(
        into drawableTexture: MTLTexture,
        sourceTexture: MTLTexture,
        regions: [TranslationTextRegion],
        commandBuffer: MTLCommandBuffer,
        device: MTLDevice,
        translationEnabled: Bool = false,
        sourceSize: CGSize,
        gameRect: CGRect
    ) -> MTLTexture {
        // (Re)build the pipeline if it is missing or the drawable's pixel
        // format changed.
        if pipelineState == nil || pipelinePixelFormat != drawableTexture.pixelFormat {
            buildPipeline(device: device, pixelFormat: drawableTexture.pixelFormat)
        }
        guard let pipelineState = pipelineState,
              let samplerState = samplerState,
              drawableTexture.width > 0, drawableTexture.height > 0,
              sourceTexture.width > 0, sourceTexture.height > 0 else {
            LoggerService.info(category: "TranslationOverlay", "Renderer not ready or empty texture; passing through unchanged")
            return drawableTexture
        }

        // Only regions with translated text are processed.
        let textRegions = regions.filter { !$0.translatedText.isEmpty }
        let regionCount = textRegions.count

        LoggerService.info(category: "TranslationOverlay", "renderOverlay: \(regionCount) text region(s) with translated text out of \(regions.count) total, texture \(drawableTexture.width)x\(drawableTexture.height), gameRect \(gameRect)")

        // Map OCR source-space to destination drawable-space through the game
        // presentation rect (top-left origin, y down).
        guard sourceSize.width > 0, sourceSize.height > 0 else {
            return drawableTexture
        }
        let scaleX = gameRect.width / sourceSize.width
        let scaleY = gameRect.height / sourceSize.height

        // Metal cannot read from and write to the same texture in one render
        // pass. When source and destination are the same drawable, copy into a
        // temporary texture first, then render from the temp into the drawable.
        let sourceForRender: MTLTexture
        if sourceTexture === drawableTexture {
            let tempDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: drawableTexture.pixelFormat,
                width: drawableTexture.width,
                height: drawableTexture.height,
                mipmapped: false
            )
            tempDesc.usage = [.shaderRead, .renderTarget]
            tempDesc.storageMode = .private
            guard let tempTex = device.makeTexture(descriptor: tempDesc) else {
                LoggerService.info(category: "TranslationOverlay", "Failed to allocate temp texture; passing through unchanged")
                return drawableTexture
            }
            let blit = commandBuffer.makeBlitCommandEncoder()
            blit?.copy(from: sourceTexture, to: tempTex)
            blit?.endEncoding()
            sourceForRender = tempTex
        } else {
            sourceForRender = sourceTexture
        }

        // Precompute erase and text layout rects (source space) from all
        // regions, so neighboring translated regions never overlap.
        let layouts = makeRegionLayouts(regions: regions, sourceSize: sourceSize)
        let textLayouts = layouts.filter { !$0.region.translatedText.isEmpty }

        // Render translated text to a mask texture (white text on transparent).
        // CoreGraphics uses bottom-left origin; Metal uses top-left, so we flip Y.
        let textMaskTexture = renderTextMask(
            layouts: textLayouts,
            sourceSize: sourceSize,
            gameRect: gameRect,
            size: CGSize(width: drawableTexture.width, height: drawableTexture.height),
            device: device
        )

        // Layout must match the `TranslationRegion` struct in the Metal
        // shader exactly (float2, float2, float4 = 32 bytes, 16-byte aligned).
        struct Region {
            var min: SIMD2<Float>
            var max: SIMD2<Float>
            var backgroundColor: SIMD4<Float>
        }
        let stride = MemoryLayout<Region>.stride

        let buffers: [Region] = textLayouts.map { layout in
            let erase = layout.eraseRect
            let minX = max(gameRect.minX, gameRect.minX + erase.minX * scaleX)
            let minY = max(gameRect.minY, gameRect.minY + erase.minY * scaleY)
            let maxX = min(gameRect.maxX, gameRect.minX + erase.maxX * scaleX)
            let maxY = min(gameRect.maxY, gameRect.minY + erase.maxY * scaleY)
            let bg = layout.region.backgroundColor
            return Region(
                min: SIMD2<Float>(Float(minX), Float(minY)),
                max: SIMD2<Float>(Float(maxX), Float(maxY)),
                backgroundColor: SIMD4<Float>(bg.red, bg.green, bg.blue, 1)
            )
        }

        // Always bind buffer 0 (even when empty) because the shader declares
        // `device const TranslationRegion* regions [[buffer(0)]]` and Metal
        // requires all declared buffers to be bound.
        let regionBuffer: MTLBuffer
        if buffers.isEmpty {
            guard let emptyBuf = device.makeBuffer(length: stride, options: .storageModeShared) else {
                LoggerService.info(category: "TranslationOverlay", "Failed to allocate empty region buffer; passing through unchanged")
                return drawableTexture
            }
            regionBuffer = emptyBuf
        } else {
            guard let buf = device.makeBuffer(length: buffers.count * stride, options: .storageModeShared) else {
                LoggerService.info(category: "TranslationOverlay", "Failed to allocate region buffer; passing through unchanged")
                return drawableTexture
            }
            let ptr = buf.contents().bindMemory(to: Region.self, capacity: buffers.count)
            for (index, entry) in buffers.enumerated() {
                ptr[index] = entry
            }
            regionBuffer = buf
        }

        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = drawableTexture
        descriptor.colorAttachments[0].loadAction = .load
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return drawableTexture
        }
        encoder.label = "Translation Overlay"
        encoder.setRenderPipelineState(pipelineState)
        encoder.setViewport(
            MTLViewport(
                originX: 0, originY: 0,
                width: Double(drawableTexture.width), height: Double(drawableTexture.height),
                znear: 0, zfar: 1
            )
        )
        encoder.setFragmentTexture(sourceForRender, index: 0)
        encoder.setFragmentTexture(textMaskTexture ?? blankTexture, index: 1)
        encoder.setFragmentSamplerState(samplerState, index: 0)
        encoder.setFragmentSamplerState(textSamplerState, index: 1)
        encoder.setFragmentBuffer(regionBuffer, offset: 0, index: 0)
        var regionCountUint = UInt32(regionCount)
        encoder.setFragmentBytes(&regionCountUint, length: MemoryLayout<UInt32>.stride, index: 1)

        // Frame uniform: translation enabled flag (plain Float, matches shader buffer(2))
        var translationEnabledFloat: Float = translationEnabled ? 1.0 : 0.0
        encoder.setFragmentBytes(&translationEnabledFloat, length: MemoryLayout<Float>.stride, index: 2)

        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()

        #if LOG_DEBUG
        LoggerService.debug(category: "TranslationOverlay", "Rendered \(regionCount) text region(s) into \(drawableTexture.width)x\(drawableTexture.height)")
        #endif

        return drawableTexture
    }
}
