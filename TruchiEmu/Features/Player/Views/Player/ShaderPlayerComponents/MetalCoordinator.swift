import Cocoa
import SwiftUI
import MetalKit
import CoreMedia
import CoreVideo

// MARK: - Metal Coordinator

@MainActor
class MetalCoordinator: NSObject, MTKViewDelegate {
    let runner: EmulatorRunner
    private var commandQueue: MTLCommandQueue?
    private var pipelineCache: [String: MTLRenderPipelineState] = [:]
    private var forceAlphaPipelineCache: MTLRenderPipelineState?
    private var innerDrawCount = 0
    // 5-frame temporal buffer for CRT phosphor persistence (T-1, T-2, T-3, T-4, plus current frame passed directly to texture(0))
    private var temporalTextures: [MTLTexture?] = [nil, nil, nil, nil, nil]
    private var temporalIndex: Int = 0 // Cycles 0-4, points to "current" frame
    /// Number of valid frames stored in the temporal ring (0...4). Shaders that
    /// read the ring must not use uninitialised slots on the first frames.
    private var temporalHistoryCount: Int = 0
    private var frameCounter: UInt32 = 0

    /// `lightPositionIndex == 9` in a preset means "Random". The concrete
    /// position is picked once per game window (so every launch looks a little
    /// different) and re-rolled whenever the user switches to Random.
    private var randomLightPosition: Float = Float(Int.random(in: 0...8))
    private var lastLightPositionSetting: Float = .nan
    /// Timestamp of the previous slang frame, used to feed `FrametimeDelta`.
    private var lastSlangFrameTime: CFTimeInterval = 0
    // Intermediate targets for the Pittman CRTSim chain (MinorKeyGames CRTSim
    // port): composite + previous-composite at source size (even/odd RTT
    // ping-pong in the original), screen + upsample at full size, Poisson
    // downsample at full/16. Rebuilt when sizes change.
    private var pittmanCompTex: MTLTexture?
    private var pittmanPrevTex: MTLTexture?
    private var pittmanScreenTex: MTLTexture?
    private var pittmanDownTex: MTLTexture?
    private var pittmanUpTex: MTLTexture?
    private var pittmanSrcSize: (w: Int, h: Int) = (0, 0)
    private var pittmanFullSize: (w: Int, h: Int) = (0, 0)
    // False until the first composite has been fed back, so a preset switch
    // or resize never trails one stale frame of an older image.
    private var pittmanPrevReady = false
    // CRTSim 3D meshes (screen.m3d cabinet screen, frame.m3d cabinet).
    // Pre-warm Metal resources at app launch to eliminate initialization overhead during game launch
    static func preWarmMetal() {
        let device = MTLCreateSystemDefaultDevice()
        if device != nil {
            // Create a command queue - this is the most expensive part of Metal initialization
            let _ = device?.makeCommandQueue()
        }
    }


    // Loaded once per coordinator; depth target rebuilt on resize.
    private var pittmanScreenMesh: PittmanMesh?
    private var pittmanFrameMesh: PittmanMesh?
    private var pittmanDepthTex: MTLTexture?
    private var pittmanDepthSize: (w: Int, h: Int) = (0, 0)
    private var pittmanMeshPipelines: [String: MTLRenderPipelineState] = [:]
    // Intermediate targets for the crt-shader port: horizontal reconstruction
    // at (game width x source height), then vertical reconstruction at the
    // game-rect size. The final optics pass renders to the drawable.
    private var crtShaderHorizontalTex: MTLTexture?
    private var crtShaderVerticalTex: MTLTexture?
    private var crtShaderSrcSize: (w: Int, h: Int) = (0, 0)
    private var crtShaderOutSize: (w: Int, h: Int) = (0, 0)
    // Fragment shader names that require the post-encode temporal-feedback
    // blit copy (rolling history copy of the source frame into T-1's slot).
    // O(1) membership test used per-frame in draw(); replaces a four-way
    // string equality chain.
    private static let temporalFeedbackShaders: Set<String> = [
        "fragment8BitGBC",
        "fragmentGBAShader",
        "fragmentPSPShader",
        "fragmentCRTMultipass",
        "fragmentMorphCRT",
    ]

    // Cached "is runner.rom?.systemID a known system in SystemDatabase" —
    // used by the per-frame viewport safety clamp (which caps targetAspect
    // at 1.6 when the system is recognized AND the runtime targetAspect is
    // wider than 1.7). `rom` is a `@MainActor @Published var` on EmulatorRunner
    // assigned at launch and constant for the rest of the session, so we
    // resolve this once on first frame after `rom` becomes non-nil and read
    // the cached bool thereafter. Eliminates a linear scan of SystemDatabase
    // per draw call on the hot path.
    private var systemRecognizedCache: (systemID: String, recognized: Bool)?

    // Cached shader uniform snapshot. Only re-fetched from ShaderParameterStore
    // when its generation bumps (writer mutation: live shader edit slider tick
    // or preset activation). During normal gameplay the writer never mutates
    // after launch, so after the first frame the renderer pays zero dict-copy
    // cost and reads the cached reference for 183 uniform subscripts per frame.
    // See ShaderParameterStore.getSnapshotIfChanged and ShaderManager.
    // .getUniformSnapshotIfChanged for the generation protocol.
    private var cachedUniformSnapshot: [String: Float] = [:]
    private var cachedUniformGeneration: UInt64 = 0

    // Viewport debouncing to prevent warping during resize
    private var stableViewportSize: CGSize = .zero
    private var resizeTimer: Timer?
    private let resizeSettleInterval: TimeInterval = 0.15 // 150ms

    // Recording support: a CoreVideo texture cache that lets us bind a
    // pool-allocated IOSurface-backed CVPixelBuffer (handed out by
    // StreamRecordingService) as a Metal texture; the GPU blits or
    // render-converts into that texture, and `appendVideoFrame` then passes
    // the same pixel buffer straight to `AVAssetWriterInputPixelBufferAdaptor`
    // (or raw-bytes to the ffmpeg pipe). No `getBytes`, no `[UInt8]` allocation,
    // no main-thread hop. The cache persists across frames but is invalidated
    // and rebuilt when the underlying MTLDevice or its contents change.
    private var recordingTextureCache: CVMetalTextureCache?
    // Cached pipeline used by the render-convert path when the source frame's
    // pixel format isn't directly blittable into a `.bgra8Unorm` pool texture
    // (e.g. `.a1bgr5Unorm`, `.b5g6r5Unorm`, `.r8Unorm` core frame textures).
    // The Metal passthrough shader samples texture(0) directly so this works
    // for any source pixel format Metal can read.
    private var recordingPassthroughPipeline: MTLRenderPipelineState?
    private var recordingFrameCount: Int64 = 0
    private var recordingStartTime: CFTimeInterval = 0
    // Track the previous frame's isRecording state so we can detect a fresh
    // recording session (e.g., after RollingVideoBufferService rotates a
    // chunk) and re-anchor the video PTS to the new session start. Without
    // this, video PTS keeps advancing from the first recording ever started,
    // making it diverge from the audio side which gets a fresh anchor at each
    // startRecording() call.
    private var wasRecordingFlag: Bool = false

    // Screenshot capture support: shared-mode textures for GPU readback
    private var screenshotDisplayTexture: MTLTexture?
    private var screenshotNativeTexture: MTLTexture?
    private var pendingDisplayURL: URL?
    private var pendingNativeURL: URL?
    private var pendingWantsNative: Bool = false
    private var pendingOnComplete: (([URL]) -> Void)?

    /// Source-sized offscreen texture used as the slang chain's render
    /// target when the active chain's final pass explicitly declares
    /// `scale_type = source` on both axes and no earlier pass is
    /// viewport/absolute-scaled (see
    /// `SlangPreset.needsSourceSizedIntermediate`). The chain renders into
    /// this texture and the result is bilinearly letterboxed into the
    /// drawable, matching RetroArch's composite-then-upscale path.
    private var slangSourceSizedTexture: MTLTexture?
    private var slangSourceSizedTextureWidth: Int = 0
    private var slangSourceSizedTextureHeight: Int = 0
    private var slangSourceSizedTextureFormat: MTLPixelFormat = .invalid
    /// Cached render pipeline for the source-sized → drawable letterbox
    /// blit (vertexPassthrough + fragmentLetterboxBlit, bilinear sampler).
    /// Keyed by drawable pixel format so a window-resize format change
    /// produces a fresh pipeline on next use.
    private var slangLetterboxBlitPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]

    /// Throttles the "slang path: no current frame texture" error log so it
    /// fires once per null-frame run instead of spamming 60 Hz while the
    /// libretro core has not yet produced its first frame.
    private var hasLoggedSlangNullFrame: Bool = false

    // MARK: - Translation pipeline state

    /// Standardized RGBA8888 texture for OCR. Every core format is converted
    /// here once per frame so OCR always reads the same format regardless of
    /// what the core outputs. This is the raw unshadered core frame (before
    /// scanlines/CRT effects), which is ideal for OCR.
    private var translationFrameTexture: MTLTexture?
    /// Pipeline for converting any core frame format to RGBA8888 for OCR.
    private var translationBlitPipeline: MTLRenderPipelineState?

    /// The most recent OCR + translation result, kept until replaced so the
    /// overlay can render every frame while OCR runs on a throttle.
    private var pendingTranslationResult: TranslationFrameResult?
    /// The last stable result that is currently displayed on screen.
    /// Used to prevent flicker when OCR detects slightly different boxes
    /// on each run.
    private var stableTranslationResult: TranslationFrameResult?
    /// Set while an OCR+translate task is in flight. New frames skip OCR
    /// while this is true, so we never queue up multiple frames.
    private var isProcessingOCR = false
    /// Frame counter used to throttle OCR. Set to 1 for per-frame processing.
    private var translationOcrFrameCounter: Int = 0
    /// How many frames between OCR runs. 1 = every frame (~60 fps).
    private let translationOcrInterval: Int = 1
    /// Number of consecutive OCR runs that must agree before switching to a
    /// new result. The first result displays immediately; subsequent changes
    /// require 2 matching runs (~33ms at 60 fps).
    private let translationStabilityThreshold: Int = 2
    /// Candidate result being evaluated for promotion to stable (prevents OCR jitter flicker).
    private var candidateTranslationResult: TranslationFrameResult?
    /// How many consecutive OCR runs have produced the same candidate.
    private var candidateStabilityCount: Int = 0
    /// The viewport used to draw the current game frame, in drawable pixels
    /// (top-left origin). The translation overlay maps OCR source coordinates
    /// through this rect so text lands on the actual game picture instead of
    /// the full drawable (which includes letterbox bars).
    private var currentGameViewport: MTLViewport?

    init(runner: EmulatorRunner) {
        self.runner = runner
    }

    func cleanup() {
        temporalTextures = [nil, nil, nil, nil, nil]
        pittmanCompTex = nil
        pittmanPrevTex = nil
        pittmanScreenTex = nil
        pittmanDownTex = nil
        pittmanUpTex = nil
        pittmanSrcSize = (0, 0)
        pittmanFullSize = (0, 0)
        pittmanPrevReady = false
        pittmanScreenMesh = nil
        pittmanFrameMesh = nil
        pittmanDepthTex = nil
        pittmanDepthSize = (0, 0)
        pittmanMeshPipelines.removeAll()
        pipelineCache.removeAll()
        forceAlphaPipelineCache = nil
        commandQueue = nil
        resizeTimer?.invalidate()
        resizeTimer = nil
        frameCounter = 0
        lastSlangFrameTime = 0
        innerDrawCount = 0
        recordingTextureCache = nil
        recordingPassthroughPipeline = nil
        screenshotDisplayTexture = nil
        screenshotNativeTexture = nil
        pendingDisplayURL = nil
        pendingNativeURL = nil
        pendingOnComplete = nil
        slangSourceSizedTexture = nil
        slangSourceSizedTextureWidth = 0
        slangSourceSizedTextureHeight = 0
        slangSourceSizedTextureFormat = .invalid
        slangLetterboxBlitPipelines.removeAll()
        pendingTranslationResult = nil
        stableTranslationResult = nil
        candidateTranslationResult = nil
        candidateStabilityCount = 0
        isProcessingOCR = false
        translationOcrFrameCounter = 0
        translationFrameTexture = nil
        translationBlitPipeline = nil
        currentGameViewport = nil
    }

    /// Ensures the translation blit pipeline exists for converting any core
    /// frame format to RGBA8888 for OCR.
    private func ensureTranslationBlitPipeline(device: MTLDevice) {
        guard translationBlitPipeline == nil else { return }
        let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct VertexOut {
            float4 position [[position]];
            float2 texCoord;
        };

        vertex VertexOut blitVertex(uint vid [[vertex_id]]) {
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

        fragment float4 blitFragment(
            VertexOut in [[stage_in]],
            texture2d<float, access::sample> inTex [[texture(0)]],
            sampler s [[sampler(0)]]
        ) {
            return inTex.sample(s, in.texCoord);
        }
        """
        guard let library = try? device.makeLibrary(source: source, options: nil),
              let vertex = library.makeFunction(name: "blitVertex"),
              let fragment = library.makeFunction(name: "blitFragment") else {
            LoggerService.error(category: "TranslationOverlay", "Failed to build translation blit pipeline")
            return
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertex
        desc.fragmentFunction = fragment
        desc.colorAttachments[0].pixelFormat = .rgba8Unorm
        do {
            translationBlitPipeline = try device.makeRenderPipelineState(descriptor: desc)
            LoggerService.info(category: "TranslationOverlay", "Built translation blit pipeline (RGBA8888)")
        } catch {
            LoggerService.error(category: "TranslationOverlay", "Failed to create translation blit pipeline: \(error)")
        }
    }

    /// Ensures `translationFrameTexture` exists and is filled with a
    /// RGBA8888 copy of `frameTex`. This standardizes every core output
    /// format to a single format OCR can always read.
    private func ensureTranslationFrameTexture(frameTex: MTLTexture, device: MTLDevice, commandBuffer: MTLCommandBuffer) {
        guard let pipe = translationBlitPipeline else { return }
        if translationFrameTexture == nil ||
           translationFrameTexture!.width != frameTex.width ||
           translationFrameTexture!.height != frameTex.height {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm,
                width: frameTex.width,
                height: frameTex.height,
                mipmapped: false
            )
            desc.usage = [.shaderRead, .shaderWrite, .renderTarget]
            desc.storageMode = .shared
            translationFrameTexture = device.makeTexture(descriptor: desc)
        }
        guard let ocrTex = translationFrameTexture else { return }

        let sampler = MTLSamplerDescriptor()
        sampler.minFilter = .nearest
        sampler.magFilter = .nearest
        let ss = device.makeSamplerState(descriptor: sampler)

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = ocrTex
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else { return }
        enc.setRenderPipelineState(pipe)
        enc.setFragmentTexture(frameTex, index: 0)
        enc.setFragmentSamplerState(ss, index: 0)
        enc.setViewport(MTLViewport(originX: 0, originY: 0,
                                    width: Double(ocrTex.width), height: Double(ocrTex.height),
                                    znear: 0, zfar: 1))
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
    }

    /// Request a screenshot capture on the next drawn frame.
    /// - Parameters:
    ///   - displayURL: URL for the shader-applied (drawable) capture.
    ///   - nativeURL: Optional URL for the raw native frame capture.
    ///   - onComplete: Called on an arbitrary queue with the saved file URLs (subset of display/native that were requested).
    func requestScreenshotCapture(displayURL: URL,
                                  nativeURL: URL?,
                                  onComplete: @escaping ([URL]) -> Void) {
        pendingDisplayURL = displayURL
        pendingNativeURL = nativeURL
        pendingWantsNative = (nativeURL != nil)
        pendingOnComplete = onComplete
    }

    private func ensureTemporalTextures(width: Int, height: Int, device: MTLDevice, sourceFormat: MTLPixelFormat) {
        // Check if all textures are valid and match
        var allValid = true
        for tex in temporalTextures {
            if tex == nil || tex!.width != width || tex!.height != height || tex!.pixelFormat != sourceFormat {
                allValid = false
                break
            }
        }
        if allValid { return }

        // Create all 5 temporal textures
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: sourceFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private

        temporalTextures = [nil, nil, nil, nil, nil]
        for i in 0..<5 {
            if let newTex = device.makeTexture(descriptor: descriptor) {
                temporalTextures[i] = newTex
            }
        }
        temporalIndex = 0
        temporalHistoryCount = 0
        #if LOG_DEBUG
        LoggerService.debug(category: "Shaders", "Created 5-frame temporal buffer: \(width)x\(height) format:\(sourceFormat)")
        #endif
    }

    private func getTemporalTexture(at index: Int) -> MTLTexture? {
        return temporalTextures[index]
    }

    private func advanceTemporalIndex() {
        temporalIndex = (temporalIndex + 1) % 5
    }

    /// Ensure the Pittman chain's intermediate targets exist for the current
    /// source and game sizes. Composite/prev run at source size; screen,
    /// upsample, and depth run at the GAME-RECT size (not the drawable:
    /// the main encoder letterboxes into the game rect, so game-sized
    /// targets map 1:1 with no squeeze); the Poisson downsample runs at
    /// game/16 like the original's dst/16 RTT. Targets are always
    /// `.bgra8Unorm` so the shared `.bgra8Unorm` pipelines match
    /// regardless of core format.
    private func ensurePittmanTextures(frameW: Int, frameH: Int,
                                      gameW: Int, gameH: Int, device: MTLDevice) {
        let downW = max(1, gameW / 16)
        let downH = max(1, gameH / 16)
        if pittmanCompTex != nil, pittmanPrevTex != nil,
           pittmanScreenTex != nil, pittmanDownTex != nil, pittmanUpTex != nil,
           pittmanSrcSize.w == frameW, pittmanSrcSize.h == frameH,
           pittmanFullSize.w == gameW, pittmanFullSize.h == gameH {
            return
        }
        func makeTarget(w: Int, h: Int) -> MTLTexture? {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
            desc.usage = [.renderTarget, .shaderRead, .shaderWrite]
            desc.storageMode = .private
            return device.makeTexture(descriptor: desc)
        }
        pittmanCompTex = makeTarget(w: frameW, h: frameH)
        pittmanPrevTex = makeTarget(w: frameW, h: frameH)
        pittmanScreenTex = makeTarget(w: gameW, h: gameH)
        pittmanDownTex = makeTarget(w: downW, h: downH)
        pittmanUpTex = makeTarget(w: gameW, h: gameH)
        if pittmanDepthTex == nil || pittmanDepthSize.w != gameW || pittmanDepthSize.h != gameH {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .depth32Float, width: gameW, height: gameH, mipmapped: false)
            desc.usage = [.renderTarget]
            desc.storageMode = .private
            pittmanDepthTex = device.makeTexture(descriptor: desc)
            pittmanDepthSize = (gameW, gameH)
        }
        pittmanSrcSize = (frameW, frameH)
        pittmanFullSize = (gameW, gameH)
        pittmanPrevReady = false
    }

    /// Ensure the crt-shader reconstruction targets exist. The horizontal
    /// pass is game-width by source-height. The vertical pass is game-sized.
    /// Both use `.bgra8Unorm`, matching the shared pipeline format.
    private func ensureCRTShaderTextures(frameW: Int, frameH: Int,
                                         outW: Int, outH: Int, device: MTLDevice) {
        if crtShaderHorizontalTex != nil, crtShaderVerticalTex != nil,
           crtShaderSrcSize.w == frameW, crtShaderSrcSize.h == frameH,
           crtShaderOutSize.w == outW, crtShaderOutSize.h == outH {
            return
        }
        func makeTarget(w: Int, h: Int) -> MTLTexture? {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: max(1, w), height: max(1, h),
                mipmapped: false)
            desc.usage = [.renderTarget, .shaderRead, .shaderWrite]
            desc.storageMode = .private
            return device.makeTexture(descriptor: desc)
        }
        crtShaderHorizontalTex = makeTarget(w: outW, h: frameH)
        crtShaderVerticalTex = makeTarget(w: outW, h: outH)
        crtShaderSrcSize = (frameW, frameH)
        crtShaderOutSize = (outW, outH)
    }

    private func crtShaderPassDescriptor(target: MTLTexture) -> MTLRenderPassDescriptor {
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = target
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rpd.colorAttachments[0].storeAction = .store
        return rpd
    }

    /// Build the uniform block for the crt-shader passes. Source width and
    /// height always describe the prepared input, not an intermediate target.
    private func crtShaderUniforms(snapshot: [String: Float],
                                   frameTex: MTLTexture,
                                   outputOrigin: CGPoint,
                                   outputW: Float, outputH: Float) -> CRTShaderUniforms {
        func getUniform(_ name: String, fallback: Float) -> Float {
            return snapshot[name] ?? fallback
        }
        return CRTShaderUniforms(
            spread: getUniform("spread", fallback: 0.64),
            bleed: getUniform("bleed", fallback: 0.48),
            gamma: getUniform("gamma", fallback: 2.2),
            beam: getUniform("beam", fallback: 0.24),
            bloom: getUniform("bloom", fallback: 0.16),
            glow: getUniform("glow", fallback: 0.10),
            focus: getUniform("focus", fallback: 0.08),
            mask: getUniform("mask", fallback: 0.10),
            exposure: getUniform("exposure", fallback: 1.12),
            outputGamma: getUniform("outputGamma", fallback: 0.0),
            cameraBlur: getUniform("cameraBlur", fallback: 0.0),
            blackLevel: getUniform("blackLevel", fallback: 0.0),
            redGain: getUniform("redGain", fallback: 1.0),
            greenGain: getUniform("greenGain", fallback: 1.0),
            blueGain: getUniform("blueGain", fallback: 1.0),
            maskPitch: getUniform("maskPitch", fallback: 0.0),
            maskPhase: getUniform("maskPhase", fallback: 0.0),
            slot: getUniform("slot", fallback: 0.0),
            slotPhase: getUniform("slotPhase", fallback: 0.0),
            maskSlant: getUniform("maskSlant", fallback: 0.0),
            beamTilt: getUniform("beamTilt", fallback: 0.0),
            maskWarp: getUniform("maskWarp", fallback: 0.0),
            rg: getUniform("rg", fallback: 0.0),
            rb: getUniform("rb", fallback: 0.0),
            gr: getUniform("gr", fallback: 0.0),
            gb: getUniform("gb", fallback: 0.0),
            br: getUniform("br", fallback: 0.0),
            bg: getUniform("bg", fallback: 0.0),
            sourceW: Float(frameTex.width),
            sourceH: Float(frameTex.height),
            outputW: outputW,
            outputH: outputH,
            outputOriginX: Float(outputOrigin.x),
            outputOriginY: Float(outputOrigin.y)
        )
    }

    /// Run the horizontal and vertical crt-shader reconstruction passes into
    /// intermediate targets before the main drawable encoder. The final
    /// optics pass runs in the shared switch below.
    private func runCRTShaderIntermediatePasses(device: MTLDevice,
                                               commandBuffer: MTLCommandBuffer,
                                               frameTex: MTLTexture,
                                               viewSize: CGSize) {
        let rotated = (runner.currentFrameRotation == 1 || runner.currentFrameRotation == 3)
        let targetAspect = computeTargetAspect(
            frameTex: frameTex, isRotated: rotated, systemID: runner.rom?.systemID)
        let outputVP = computeViewport(targetAspect: targetAspect, viewSize: viewSize)
        let outW = max(1, Int(outputVP.width))
        let outH = max(1, Int(outputVP.height))
        ensureCRTShaderTextures(frameW: frameTex.width, frameH: frameTex.height,
                                outW: outW, outH: outH, device: device)
        guard let horizontalTex = crtShaderHorizontalTex,
              let verticalTex = crtShaderVerticalTex,
              let horizontalPipe = pipelineState(for: "fragmentCRTShaderHorizontal", device: device),
              let verticalPipe = pipelineState(for: "fragmentCRTShaderVertical", device: device) else {
            return
        }

        let snapshot = ShaderManager.getUniformSnapshot()
        var u = crtShaderUniforms(snapshot: snapshot, frameTex: frameTex,
                                  outputOrigin: .zero,
                                  outputW: Float(outW), outputH: Float(outH))

        func runPass(pipe: MTLRenderPipelineState, target: MTLTexture,
                     input: MTLTexture, uniforms: inout CRTShaderUniforms) {
            guard let enc = commandBuffer.makeRenderCommandEncoder(
                descriptor: crtShaderPassDescriptor(target: target)) else { return }
            enc.setViewport(MTLViewport(originX: 0, originY: 0,
                                        width: Double(target.width),
                                        height: Double(target.height),
                                        znear: 0.0, zfar: 1.0))
            enc.setRenderPipelineState(pipe)
            enc.setFragmentTexture(input, index: 0)
            enc.setFragmentBytes(&uniforms,
                                 length: MemoryLayout<CRTShaderUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            enc.endEncoding()
        }

        runPass(pipe: horizontalPipe, target: horizontalTex,
                input: frameTex, uniforms: &u)
        runPass(pipe: verticalPipe, target: verticalTex,
                input: horizontalTex, uniforms: &u)
    }

    private func pittmanPassDescriptor(target: MTLTexture) -> MTLRenderPassDescriptor {
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = target
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rpd.colorAttachments[0].storeAction = .store
        return rpd
    }

    /// Interleaved mesh layout from M3DMeshLoader: pos3 + norm3 + color4 +
    /// uv2 + blend1 = 13 floats, stride 52.
    private func pittmanMeshVertexDescriptor() -> MTLVertexDescriptor {
        let vd = MTLVertexDescriptor()
        let attrs: [(MTLVertexFormat, Int)] = [
            (.float3, 0), (.float3, 12), (.float4, 24), (.float2, 40), (.float, 48),
        ]
        for (i, (format, offset)) in attrs.enumerated() {
            vd.attributes[i].format = format
            vd.attributes[i].offset = offset
            vd.attributes[i].bufferIndex = 0
        }
        vd.layouts[0].stride = 52
        vd.layouts[0].stepFunction = .perVertex
        return vd
    }

    /// Depth-tested pipeline for a Pittman mesh fragment function. Cached
    /// separately: mesh pipelines carry a vertex descriptor and a depth
    /// attachment the shared cache entries lack.
    private func pittmanMeshPipeline(for fragmentName: String, device: MTLDevice) -> MTLRenderPipelineState? {
        if let cached = pittmanMeshPipelines[fragmentName] { return cached }
        guard let library = loadShaderLibrary(device: device),
              let vertexFunction = library.makeFunction(name: "pittmanVertexMesh"),
              let fragmentFunction = library.makeFunction(name: fragmentName) else {
            LoggerService.error(category: "Pittman", "Missing mesh shader function '\(fragmentName)'")
            return nil
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexDescriptor = pittmanMeshVertexDescriptor()
        desc.vertexFunction = vertexFunction
        desc.fragmentFunction = fragmentFunction
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.depthAttachmentPixelFormat = .depth32Float
        // NOTE: face culling is encoder state, not pipeline state: the mesh
        // encoder sets .back culling to match D3D CULL_CW (clockwise-wound
        // triangles culled, counter-clockwise fronts kept).
        do {
            let pipeline = try device.makeRenderPipelineState(descriptor: desc)
            pittmanMeshPipelines[fragmentName] = pipeline
            return pipeline
        } catch {
            LoggerService.error(category: "Pittman", "Mesh pipeline build failed '\(fragmentName)': \(error)")
            return nil
        }
    }

    private func ensurePittmanMeshes(device: MTLDevice) -> Bool {
        if pittmanScreenMesh == nil {
            pittmanScreenMesh = M3DMeshLoader.load(name: "screen", device: device)
        }
        if pittmanFrameMesh == nil {
            pittmanFrameMesh = M3DMeshLoader.load(name: "frame", device: device)
        }
        return pittmanScreenMesh != nil && pittmanFrameMesh != nil
    }

    private func pittmanUniforms(snapshot: [String: Float], frameTex: MTLTexture,
                                 vpW: Float, vpH: Float) -> CRTPittmanUniforms {
        func get(_ name: String, fallback: Float) -> Float { snapshot[name] ?? fallback }
        // Legacy "bloomSpread" key feeds the downsample spread so saved
        // overrides keep working after the down/up split.
        let downSpread = snapshot["bloomDownspread"] ?? snapshot["bloomSpread"] ?? 0.025
        return CRTPittmanUniforms(
            tuningSharp: get("tuningSharp", fallback: 0.8),
            persistR: get("persistR", fallback: 0.7),
            persistG: get("persistG", fallback: 0.525),
            persistB: get("persistB", fallback: 0.42),
            tuningBleed: get("tuningBleed", fallback: 0.5),
            tuningArtifacts: get("tuningArtifacts", fallback: 0.5),
            ntscStable: get("ntscStable", fallback: 0.0),
            bloomDownspread: downSpread,
            bloomUpspread: snapshot["bloomUpspread"] ?? downSpread,
            bloomPower: get("bloomPower", fallback: 2.0),
            bloomIntensity: get("bloomIntensity", fallback: 0.25),
            tuningSatur: get("tuningSatur", fallback: 1.35),
            maskBrightness: get("maskBrightness", fallback: 0.45),
            maskOpacity: get("maskOpacity", fallback: 1.0),
            overscan: get("overscan", fallback: 1.0),
            barrel: get("barrel", fallback: -0.115),
            pixelRatio: get("pixelRatio", fallback: 8.0 / 7.0),
            dimming: get("dimming", fallback: 0.5),
            time: 0,
            texSizeX: Float(frameTex.width),
            texSizeY: Float(frameTex.height),
            outputWidth: vpW,
            outputHeight: vpH,
            frameIndex: Float(frameCounter),
            padding: 0
        )
    }

    private func pittmanLighting(snapshot: [String: Float]) -> PittmanMeshLighting {
        func get(_ name: String, fallback: Float) -> Float { snapshot[name] ?? fallback }
        // Tuning_LightPos (-10, -5, 10), Tuning_FrameColor 0.06 gray,
        // Tuning_ReflScalar 0.3 from Parameters.cpp.
        let frameGray = get("pittmanFrameColor", fallback: 0.06)
        return PittmanMeshLighting(
            diffBrightness: get("pittmanDiff", fallback: 0.5),
            specBrightness: get("pittmanSpec", fallback: 0.35),
            specPower: get("pittmanSpecPower", fallback: 50.0),
            fresBrightness: get("pittmanFres", fallback: 1.0),
            frameColor: SIMD4<Float>(frameGray, frameGray, frameGray, 1.0),
            reflScalar: get("pittmanReflScalar", fallback: 0.3),
            dimming: get("dimming", fallback: 0.5),
            pad: 0)
    }

    /// Draw the curved screen mesh then the cabinet frame mesh into
    /// screenTex with depth testing, exactly like Main.cpp steps 2A/2B.
    /// Mesh vertex colors carry dimming; the cabinet reflects the picture
    /// via its blend weights. Lighting/material values mirror the HLSL.
    private func runPittmanMeshPasses(commandBuffer: MTLCommandBuffer,
                                     compTex: MTLTexture,
                                     screenTex: MTLTexture,
                                     depthTex: MTLTexture,
                                     screenMesh: PittmanMesh,
                                     frameMesh: PittmanMesh,
                                     screenMeshPipe: MTLRenderPipelineState,
                                     frameMeshPipe: MTLRenderPipelineState,
                                     uniforms: UnsafeRawPointer,
                                     uniformsLength: Int,
                                     snapshot: [String: Float]) {
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = screenTex
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rpd.colorAttachments[0].storeAction = .store
        rpd.depthAttachment.texture = depthTex
        rpd.depthAttachment.loadAction = .clear
        rpd.depthAttachment.clearDepth = 1.0
        rpd.depthAttachment.storeAction = .dontCare
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else { return }
        enc.setViewport(MTLViewport(originX: 0, originY: 0,
                                    width: Double(screenTex.width), height: Double(screenTex.height),
                                    znear: 0.0, zfar: 1.0))
        // Match D3D CULL_CW: cull clockwise-wound (back) faces.
        enc.setCullMode(.back)
        enc.setFrontFacing(.counterClockwise)
        let aspect = Float(screenTex.width) / Float(max(1, screenTex.height))
        let (wvp, camPos, _) = PittmanCamera.wvp(aspect: aspect)
        // Tuning_LightPos is a snapshot uniform; the camera helper only
        // supplies the view matrix and eye position.
        let lightPos = SIMD4<Float>(snapshot["lightPosX"] ?? -10,
                                    snapshot["lightPosY"] ?? -5,
                                    snapshot["lightPosZ"] ?? 10, 0)
        var mats = PittmanMeshUniforms(wvpMat: wvp, worldMat: matrix_identity_float4x4,
                                       camPos: camPos, lightPos: lightPos)
        var light = pittmanLighting(snapshot: snapshot)
        enc.setFragmentTexture(compTex, index: 0)
        withUnsafeBytes(of: &mats) { rawMats in
            withUnsafeBytes(of: &light) { rawLight in
                enc.setVertexBytes(rawMats.baseAddress!,
                                   length: MemoryLayout<PittmanMeshUniforms>.stride, index: 1)
                // Curved screen first (writes depth), then the cabinet.
                enc.setRenderPipelineState(screenMeshPipe)
                enc.setVertexBuffer(screenMesh.vertexBuffer, offset: 0, index: 0)
                enc.setFragmentBytes(uniforms, length: uniformsLength, index: 0)
                enc.setFragmentBytes(rawLight.baseAddress!,
                                     length: MemoryLayout<PittmanMeshLighting>.stride, index: 2)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: screenMesh.indexCount,
                                          indexType: .uint16, indexBuffer: screenMesh.indexBuffer,
                                          indexBufferOffset: 0)
                enc.setRenderPipelineState(frameMeshPipe)
                enc.setVertexBuffer(frameMesh.vertexBuffer, offset: 0, index: 0)
                enc.setFragmentBytes(uniforms, length: uniformsLength, index: 0)
                enc.setFragmentBytes(rawLight.baseAddress!,
                                     length: MemoryLayout<PittmanMeshLighting>.stride, index: 2)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: frameMesh.indexCount,
                                          indexType: .uint16, indexBuffer: frameMesh.indexBuffer,
                                          indexBufferOffset: 0)
            }
        }
        enc.endEncoding()
    }

    /// Encode the Pittman composite + 3D screen/cabinet + downsample +
    /// upsample passes into intermediate targets. Runs before the main
    /// drawable encoder; the main `fragmentPittmanPresent` case then
    /// blends screen and upsample to the screen. Previous-composite
    /// feedback mirrors the original even/odd RTT ping-pong (first
    /// frames fall back to the live frame).
    private func runPittmanIntermediatePasses(device: MTLDevice,
                                             commandBuffer: MTLCommandBuffer,
                                             frameTex: MTLTexture,
                                             viewSize: CGSize) {
        // Game-rect size (what the main encoder letterboxes into): mesh
        // targets are game-sized so the final present maps 1:1 with no
        // squeeze; the camera fits the cabinet to this rect.
        let gameRotated = (runner.currentFrameRotation == 1 || runner.currentFrameRotation == 3)
        let gameAspect = computeTargetAspect(
            frameTex: frameTex, isRotated: gameRotated, systemID: runner.rom?.systemID)
        let gameVP = computeViewport(targetAspect: gameAspect, viewSize: viewSize)
        let gameW = max(1, Int(gameVP.width)), gameH = max(1, Int(gameVP.height))
        ensurePittmanTextures(frameW: frameTex.width, frameH: frameTex.height,
                              gameW: gameW, gameH: gameH,
                              device: device)
        guard let compTex = pittmanCompTex, let prevTex = pittmanPrevTex,
              let screenTex = pittmanScreenTex,
              let downTex = pittmanDownTex, let upTex = pittmanUpTex,
              let compPipe = pipelineState(for: "fragmentPittmanComposite", device: device),
              let blurPipe = pipelineState(for: "fragmentPittmanBlur", device: device) else {
            return
        }
        let snapshot = ShaderManager.getUniformSnapshot()
        // TV cabinet toggle (new; the source always renders its meshes).
        // Off falls back to the flat screen pass: same picture, no cabinet.
        let useCabinet = (snapshot["useCabinet"] ?? 1.0) > 0.5
        var screenMeshPipe: MTLRenderPipelineState?
        var frameMeshPipe: MTLRenderPipelineState?
        var screenMesh: PittmanMesh?
        var frameMesh: PittmanMesh?
        var depthTex: MTLTexture?
        var flatScreenPipe: MTLRenderPipelineState?
        if useCabinet {
            guard ensurePittmanMeshes(device: device),
                  let sm = pittmanScreenMesh, let fm = pittmanFrameMesh,
                  let dt = pittmanDepthTex,
                  let smp = pittmanMeshPipeline(for: "fragmentPittmanScreenMesh", device: device),
                  let fmp = pittmanMeshPipeline(for: "fragmentPittmanFrameMesh", device: device) else {
                return
            }
            screenMesh = sm; frameMesh = fm; depthTex = dt
            screenMeshPipe = smp; frameMeshPipe = fmp
        } else {
            guard let fsp = pipelineState(for: "fragmentPittmanScreen", device: device) else {
                return
            }
            flatScreenPipe = fsp
        }
        let u = pittmanUniforms(snapshot: snapshot, frameTex: frameTex,
                                vpW: Float(viewSize.width), vpH: Float(viewSize.height))
        // First frames have no previous composite yet; the live frame means
        // "no trail" instead of garbage, matching a cleared RTT.
        let prevSrc: MTLTexture = pittmanPrevReady ? prevTex : frameTex

        func viewport(for tex: MTLTexture) -> MTLViewport {
            MTLViewport(originX: 0, originY: 0,
                        width: Double(tex.width), height: Double(tex.height),
                        znear: 0.0, zfar: 1.0)
        }
        func runPass(pipe: MTLRenderPipelineState, target: MTLTexture,
                     tex0: MTLTexture, tex1: MTLTexture? = nil,
                     setBytes: (MTLRenderCommandEncoder) -> Void) {
            guard let enc = commandBuffer.makeRenderCommandEncoder(
                descriptor: pittmanPassDescriptor(target: target)) else { return }
            enc.setViewport(viewport(for: target))
            enc.setRenderPipelineState(pipe)
            enc.setFragmentTexture(tex0, index: 0)
            if let tex1 = tex1 { enc.setFragmentTexture(tex1, index: 1) }
            setBytes(enc)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            enc.endEncoding()
        }

        var uu = u
        withUnsafeBytes(of: &uu) { raw in
            let ptr = raw.baseAddress!
            let len = MemoryLayout<CRTPittmanUniforms>.stride
            runPass(pipe: compPipe, target: compTex, tex0: frameTex, tex1: prevSrc) { enc in
                enc.setFragmentBytes(ptr, length: len, index: 0)
            }
            // Feed this frame's composite back for the next frame.
            if let blit = commandBuffer.makeBlitCommandEncoder() {
                blit.copy(from: compTex, to: prevTex)
                blit.endEncoding()
            }
            if useCabinet {
                runPittmanMeshPasses(commandBuffer: commandBuffer, compTex: compTex,
                                     screenTex: screenTex, depthTex: depthTex!,
                                     screenMesh: screenMesh!, frameMesh: frameMesh!,
                                     screenMeshPipe: screenMeshPipe!, frameMeshPipe: frameMeshPipe!,
                                     uniforms: ptr, uniformsLength: len, snapshot: snapshot)
            } else if let flatScreenPipe {
                runPass(pipe: flatScreenPipe, target: screenTex, tex0: compTex) { enc in
                    enc.setFragmentBytes(ptr, length: len, index: 0)
                }
            }
        }
        pittmanPrevReady = true
        // Poisson downsample then upsample (post.fx), kernels circular in
        // each render target's pixels via the aspect term.
        var bDown = PittmanBlurUniforms(
            spread: u.bloomDownspread,
            aspect: Float(downTex.height) / Float(max(1, downTex.width)),
            swapXY: 0.0, pad: 0.0)
        withUnsafeBytes(of: &bDown) { raw in
            runPass(pipe: blurPipe, target: downTex, tex0: screenTex) { enc in
                enc.setFragmentBytes(raw.baseAddress!,
                                     length: MemoryLayout<PittmanBlurUniforms>.stride, index: 0)
            }
        }
        var bUp = PittmanBlurUniforms(
            spread: u.bloomUpspread,
            aspect: Float(upTex.height) / Float(max(1, upTex.width)),
            swapXY: 1.0, pad: 0.0)
        withUnsafeBytes(of: &bUp) { raw in
            runPass(pipe: blurPipe, target: upTex, tex0: downTex) { enc in
                enc.setFragmentBytes(raw.baseAddress!,
                                     length: MemoryLayout<PittmanBlurUniforms>.stride, index: 0)
            }
        }
    }

    /// Resolve `SystemDatabase.system(forID: systemID) != nil`, cached per
    /// systemID for the lifetime of the running ROM session. `rom` is bound
    /// once at launch and the systemID is constant for the session, so the
    /// first call resolves and caches; subsequent calls bypass the linear
    /// scan over `SystemDatabase.systems`.
    private func systemRecognized(forSystemID systemID: String) -> Bool {
        if let cached = systemRecognizedCache,
           cached.systemID == systemID {
            return cached.recognized
        }
        let recognized = SystemDatabase.system(forID: systemID) != nil
        systemRecognizedCache = (systemID: systemID, recognized: recognized)
        return recognized
    }

    /// Computes the target aspect ratio for the current frame, given the
    /// libretro core's reported aspect (preferred) or the frame texture's
    /// pixel dimensions (fallback). Caps the result at 16:10 when the ROM's
    /// system is recognized in SystemDatabase but the computed ratio is
    /// wider than the user's screen.
    ///
    /// Shared between the slang path and the built-in-shader path so the two
    /// can't drift.
    private func computeTargetAspect(frameTex: MTLTexture, isRotated: Bool, systemID: String?) -> CGFloat {
        let frameW = CGFloat(frameTex.width)
        let frameH = CGFloat(frameTex.height)
        var targetAspect: CGFloat

        let coreAspect = XPCBridgeAdapter.shared.aspectRatio()
        if coreAspect > 0.0 {
            targetAspect = isRotated ? (1.0 / CGFloat(coreAspect)) : CGFloat(coreAspect)
        } else if let systemID = systemID, let info = SystemDatabase.system(forID: systemID) {
            // Use the system's declared display aspect ratio (defaults to 4:3)
            // rather than the raw frame pixel dimensions: frameW/frameH is the
            // pixel aspect ratio, not the display aspect (e.g. NES is 256x240
            // pixels but displays at 4:3). Without this, systems whose pixel
            // aspect is wider than 4:3 (e.g. Genesis 320x224 = 1.43) render
            // widescreen instead of their correct display aspect.
            targetAspect = isRotated ? (1.0 / info.displayAspectRatio) : info.displayAspectRatio
        } else {
            targetAspect = isRotated ? (frameH / frameW) : (frameW / frameH)
        }

        if targetAspect > 1.7, let systemID = systemID, systemRecognized(forSystemID: systemID) {
            #if LOG_EXTREME
            LoggerService.extreme(category: "Metal", "[Aspect Ratio] Core/pixel ratio \(String(format: "%.3f", targetAspect)) is wider than the macbook screen. Forcing aspect ratio to 16:10")
            #endif
            targetAspect = 1.6
        }
        return targetAspect
    }

    /// Letterboxes the given target aspect ratio inside the drawable, returning
    /// a centered `MTLViewport` that preserves the aspect.
    @inline(__always)
    private func computeViewport(targetAspect: CGFloat, viewSize: CGSize) -> MTLViewport {
        var drawWidth = viewSize.width
        var drawHeight = viewSize.width / targetAspect
        if drawHeight > viewSize.height {
            drawHeight = viewSize.height
            drawWidth = viewSize.height * targetAspect
        }
        let x = (viewSize.width - drawWidth) / 2.0
        let y = (viewSize.height - drawHeight) / 2.0
        return MTLViewport(originX: Double(x), originY: Double(y),
                           width: Double(drawWidth), height: Double(drawHeight),
                           znear: 0.0, zfar: 1.0)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // Apply CATransform3D layer rotation so rotated games display upright
        let rotation = runner.currentFrameRotation
        let angle: Double
        switch rotation {
        case 1: angle = .pi / 2.0      // 90° CW
        case 2: angle = .pi             // 180°
        case 3: angle = -.pi / 2.0     // 270° CW (= -90°)
        default: angle = 0.0
        }
        view.layer?.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
    }

    private func getFragmentFunctionName() -> String {
        return ShaderManager.getCurrentFragmentFunctionName()
    }

    private func getPipelineState(device: MTLDevice) -> MTLRenderPipelineState? {
        pipelineState(for: getFragmentFunctionName(), device: device)
    }

    /// Pipeline for an explicit fragment function. Multi-pass chains (Pittman)
    /// use this for their intermediate passes; the cache is shared.
    private func pipelineState(for fragmentName: String, device: MTLDevice) -> MTLRenderPipelineState? {
        if let cached = pipelineCache[fragmentName] {
            return cached
        }

        // Create new pipeline
        guard let library = loadShaderLibrary(device: device) else {
            #if LOG_DEBUG
            LoggerService.debug(category: "Shaders", "ERROR: Could not create shader library.")
            #endif
            return nil
        }

        guard let vertexFunction = library.makeFunction(name: "vertexPassthrough"),
              let fragmentFunction = library.makeFunction(name: fragmentName) else {
            #if LOG_DEBUG
            LoggerService.debug(category: "Shaders", "ERROR: Could not find shader function '\(fragmentName)'")
            #endif
            #if LOG_DEBUG
            LoggerService.debug(category: "Shaders", "Available functions: \(library.functionNames.joined(separator: ", "))")
            #endif
            return nil
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.vertexFunction = vertexFunction
        desc.fragmentFunction = fragmentFunction

        do {
            let pipeline = try device.makeRenderPipelineState(descriptor: desc)
            pipelineCache[fragmentName] = pipeline
            #if LOG_DEBUG
            LoggerService.debug(category: "Shaders", "Created pipeline for '\(fragmentName)'")
            #endif
            return pipeline
        } catch {
            #if LOG_DEBUG
            LoggerService.debug(category: "Shaders", "ERROR: Failed to create pipeline '\(fragmentName)': \(error)")
            #endif
            return nil
        }
    }

    func draw(in view: MTKView) {
        // Reset mouse deltas at start of each frame
        XPCBridgeAdapter.shared.resetMouseDeltas()

        guard let device = view.device,
              let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor else {
            return
        }

        // Transparent background (alpha 0) so bezel shows through
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        descriptor.colorAttachments[0].storeAction = .store

        if commandQueue == nil {
            #if LOG_DEBUG
            LoggerService.debug(category: "Metal", "Initializing Command Queue...")
            #endif
            commandQueue = device.makeCommandQueue()
        }

        guard let cmdQueue = commandQueue,
              let cmdBuffer = cmdQueue.makeCommandBuffer() else {
            #if LOG_DEBUG
            LoggerService.debug(category: "Metal", "Failed to create command buffer")
            #endif
            return
        }

        let fragmentName = getFragmentFunctionName()

        // Early path for slang shaders - use librashader filter chain
        if fragmentName == "slang" {
            guard let frameTex = runner.currentFrameTexture else {
                if !hasLoggedSlangNullFrame {
                    hasLoggedSlangNullFrame = true
                    LoggerService.error(category: "Slang", "draw: slang branch skipped — runner.currentFrameTexture is nil (core has not produced a frame yet)")
                }
                cmdBuffer.present(drawable)
                cmdBuffer.commit()
                return
            }
            hasLoggedSlangNullFrame = false

            let isRotated = (runner.currentFrameRotation == 1 || runner.currentFrameRotation == 3)
            let targetAspect = computeTargetAspect(
                frameTex: frameTex,
                isRotated: isRotated,
                systemID: runner.rom?.systemID
            )

            // The `AspectRatio` slang uniform describes the core's output,
            // not the host letterbox or the 16:10 display cap. Use the raw
            // core aspect when the core reports one.
            let coreAspect = XPCBridgeAdapter.shared.aspectRatio()
            let slangAspect: Float = coreAspect > 0.0
                ? coreAspect
                : Float(frameTex.width) / Float(max(frameTex.height, 1))

            let coreFPS = XPCBridgeAdapter.shared.fps()
            let slangFPS: Float = coreFPS > 0 ? Float(coreFPS) : 60

            let now = CACurrentMediaTime()
            let frametimeDeltaMs: UInt32 = lastSlangFrameTime > 0
                ? UInt32(min(max(now - lastSlangFrameTime, 0), 1.0) * 1000.0)
                : 0
            lastSlangFrameTime = now

            let frameDirection: Int32 = runner.isRewindingStorage ? -1 : 1

            // Two viewport strategies depending on the chain's final-pass
            // scale type (parsed from the .slangp at activation time and
            // cached on SlangCompilerService):
            //
            // - scale_type = "viewport" (default for plain CRT presets):
            //   pre-letterbox the host viewport to the input's aspect.
            //   The chain scales its output to fill that letterbox.
            //
            // - scale_type = "absolute" (self-adapting bezel presets like
            //   `Mega_Bezel`, koko-aio): the chain outputs a fixed-size
            //   outer frame regardless of the viewport. Pass the full
            //   drawable and the input's aspect; the chain itself handles
            //   its outer-bezel layout and inner aspect-correct picture
            //   placement. Fixed-layout border presets (`border/sgb`,
            //   `border/gameboy-player`) take the artwork-sized offscreen
            //   route below instead.
            let slangVP: MTLViewport
            if SlangCompilerService.shared.finalPassIsAbsolute {
                slangVP = MTLViewport(originX: 0, originY: 0,
                                      width: Double(view.drawableSize.width),
                                      height: Double(view.drawableSize.height),
                                      znear: 0.0, zfar: 1.0)
            } else {
                slangVP = computeViewport(targetAspect: targetAspect, viewSize: view.drawableSize)
            }

            // One source-sized route remains:
            //
            // - `needsSourceSizedIntermediate`: the final pass explicitly
            //   declares `scale_type = source` on both axes and every pass is
            //   source-scaled. Rendering this chain at its declared output
            //   size keeps the final pass's `params.OutputSize` correct,
            //   matching the RetroArch composite-then-upscale path. A final
            //   pass with no declared scale is NOT in this group: librashader
            //   renders it directly to the full output.
            //
            //   The intermediate is not always input-sized: a source-scaled
            //   pass multiplies the running size (e.g. the scalefx presets
            //   scale 3x before the final pass), so apply
            //   `sourceSizedIntermediateScale` to the input dimensions.
            //
            // Final-pass feedback no longer needs a host route. The patched
            // runtime (`scripts/build_librashader.sh`) renders the feedback
            // intermediate into its own FBO extent instead of the host
            // viewport, so the scissor rect no longer overflows.
            //
            // librashader's Metal runtime compiles its per-pass pipelines
            // against a fixed `MTLPixelFormatBGRA8Unorm` color attachment
            // (independent of the chain output we hand at frame time), but
            // allocates intermediate pass textures in the format of the
            // chain output we provide. Mismatching the two trips Metal's
            // `setRenderPipelineState` validation abort. The
            // `needsSourceSizedIntermediate` route must therefore use
            // `.bgra8Unorm`.
            let intermediateScale = SlangCompilerService.shared.sourceSizedIntermediateScale
            let intermediateWidth = min(16384, max(1, Int((Double(frameTex.width) * Double(intermediateScale.x)).rounded())))
            let intermediateHeight = min(16384, max(1, Int((Double(frameTex.height) * Double(intermediateScale.y)).rounded())))

            // Fixed-layout border chains (`border/sgb`,
            // `border/gameboy-player`, `border/handheld-nebula`) draw their
            // artwork at an absolute size and then scale later passes with
            // `scale_type = viewport`. librashader resolves `viewport`
            // against the **output texture**, so rendering straight into the
            // window turns a 608x448 border into `windowWidth x 448` and
            // stretches the artwork. Render the chain into an artwork-sized
            // offscreen texture instead, so `viewport` resolves to the
            // authored size, then present that texture letterboxed at the
            // artwork's own aspect.
            if let borderLayout = SlangCompilerService.shared.borderLayout,
               let chainOutput = ensureSlangSourceSizedTexture(
                width: borderLayout.outputWidth,
                height: borderLayout.outputHeight,
                format: .bgra8Unorm,
                device: device
               ) {
                let chainVP = MTLViewport(originX: 0, originY: 0,
                                          width: Double(borderLayout.outputWidth),
                                          height: Double(borderLayout.outputHeight),
                                          znear: 0.0, zfar: 1.0)
                SlangCompilerService.shared.renderFrame(
                    commandBuffer: cmdBuffer,
                    inputTexture: frameTex,
                    outputTexture: chainOutput,
                    frameCount: UInt64(frameCounter),
                    viewport: chainVP,
                    aspectRatio: slangAspect,
                    frameDirection: frameDirection,
                    framesPerSecond: slangFPS,
                    frametimeDelta: frametimeDeltaMs
                )
                blitSlangOutputToDrawable(
                    device: device,
                    commandBuffer: cmdBuffer,
                    drawable: drawable,
                    descriptor: descriptor,
                    sourceTexture: chainOutput,
                    drawableSize: view.drawableSize,
                    targetAspect: CGFloat(borderLayout.width) / CGFloat(borderLayout.height)
                )
            } else if SlangCompilerService.shared.needsSourceSizedIntermediate,
               let chainOutput = ensureSlangSourceSizedTexture(
                width: intermediateWidth,
                height: intermediateHeight,
                format: .bgra8Unorm,
                device: device
               ) {
                let chainVP = MTLViewport(originX: 0, originY: 0,
                                          width: Double(intermediateWidth),
                                          height: Double(intermediateHeight),
                                          znear: 0.0, zfar: 1.0)
                SlangCompilerService.shared.renderFrame(
                    commandBuffer: cmdBuffer,
                    inputTexture: frameTex,
                    outputTexture: chainOutput,
                    frameCount: UInt64(frameCounter),
                    viewport: chainVP,
                    aspectRatio: slangAspect,
                    frameDirection: frameDirection,
                    framesPerSecond: slangFPS,
                    frametimeDelta: frametimeDeltaMs
                )
                blitSlangOutputToDrawable(
                    device: device,
                    commandBuffer: cmdBuffer,
                    drawable: drawable,
                    descriptor: descriptor,
                    sourceTexture: chainOutput,
                    drawableSize: view.drawableSize,
                    targetAspect: targetAspect
                )
            } else {
                SlangCompilerService.shared.renderFrame(
                    commandBuffer: cmdBuffer,
                    inputTexture: frameTex,
                    outputTexture: drawable.texture,
                    frameCount: UInt64(frameCounter),
                    viewport: slangVP,
                    aspectRatio: slangAspect,
                    frameDirection: frameDirection,
                    framesPerSecond: slangFPS,
                    frametimeDelta: frametimeDeltaMs
                )

                // librashader's slang chain clears each render pass with clearColor
                // alpha=0 and the slang fragment programs do not write alpha, so the
                // drawable texture exits `renderFrame` with every pixel's alpha
                // channel set to 0. With the window's transparent clearColor, the
                // macOS compositor drops the fully transparent window and the user
                // sees only the desktop behind it (or, in your screenshot test,
                // pixel-perfect `(0, 0, 0, 0)`). Run a one-fragment pass that
                // overwrites the alpha channel to 1 while preserving RGB.
                forceAlphaOntoDrawable(device: device, commandBuffer: cmdBuffer,
                                       drawable: drawable, descriptor: descriptor)
            }

            // Recording / rolling-buffer capture: built-in-shader path
            // runs in the enc-scope block below; the slang path early-
            // returns, so we capture here. Shares the helper with the
            // built-in path so slang presets also produce a recorded
            // stream (and the centered-sub-rect crop applies the same way,
            // removing the alpha=0 black bars from the encoded frame).
            let isRecording = StreamRecordingService.shared.isRecording
            let needFrameCapture = isRecording || RollingVideoBufferService.shared.isEnabled
            if needFrameCapture {
                if isRecording && !wasRecordingFlag {
                    recordingStartTime = CACurrentMediaTime()
                    recordingFrameCount = 0
                }
                wasRecordingFlag = isRecording
                recordingFrameCount += 1
                performFrameCapture(
                    commandBuffer: cmdBuffer,
                    device: device,
                    drawableTexture: drawable.texture,
                    frameTex: frameTex
                )
            } else {
                recordingStartTime = 0
                wasRecordingFlag = false
            }

            // Screenshot capture: built-in-shader path runs in the enc
            // block below; the slang path early-returns, so we capture
            // here using the same helper so slang presets also produce a
            // saved PNG on screenshot hotkey/menu.
            if pendingDisplayURL != nil {
                let displayURL = pendingDisplayURL
                let nativeURL = pendingNativeURL
                performScreenshotCapture(
                    commandBuffer: cmdBuffer,
                    device: device,
                    drawable: drawable.texture,
                    sourceNative: frameTex,
                    displayURL: displayURL,
                    nativeURL: nativeURL
                )
                pendingDisplayURL = nil
                pendingNativeURL = nil
                pendingWantsNative = false
                let cb = pendingOnComplete
                pendingOnComplete = nil
                if let cb = cb {
                    cmdBuffer.addCompletedHandler { _ in
                        var saved: [URL] = []
                        if let u = displayURL { saved.append(u) }
                        if let u = nativeURL { saved.append(u) }
                        cb(saved)
                    }
                }
            }
            frameCounter &+= 1
            cmdBuffer.present(drawable)
            cmdBuffer.commit()
            return
        }

        let pipeline = getPipelineState(device: device)
        if let pipeline = pipeline {
            if let frameTex = runner.currentFrameTexture {
                // Pittman CRTSim chain: encode composite + blur passes into
                // intermediate targets before the main drawable encoder. The
                // final present runs in the shared switch below.
                if fragmentName == "fragmentPittmanPresent" {
                    runPittmanIntermediatePasses(device: device, commandBuffer: cmdBuffer,
                                                frameTex: frameTex, viewSize: view.drawableSize)
                }
                if fragmentName == "fragmentCRTShaderOptics" {
                    runCRTShaderIntermediatePasses(device: device, commandBuffer: cmdBuffer,
                                                   frameTex: frameTex, viewSize: view.drawableSize)
                }
                if let enc = cmdBuffer.makeRenderCommandEncoder(descriptor: descriptor) {
                    // ASPECT RATIO — multi-tier fallback resolved by
                    // computeTargetAspect (preferred source:
                    // retro_system_av_info aspect; fallback to frame pixel
                    // dimensions; optionally clamped to 16:10).
                    let isRotated = (runner.currentFrameRotation == 1 || runner.currentFrameRotation == 3)
                    let targetAspect = computeTargetAspect(
                        frameTex: frameTex,
                        isRotated: isRotated,
                        systemID: runner.rom?.systemID
                    )
                    let viewport = computeViewport(targetAspect: targetAspect, viewSize: view.drawableSize)
                    currentGameViewport = viewport
                    enc.setViewport(viewport)

                    let fw = Float(frameTex.width)
                    let fh = Float(frameTex.height)
                    let vpW = Float(view.drawableSize.width)
                    let vpH = Float(view.drawableSize.height)
                    let time = Float(CACurrentMediaTime().truncatingRemainder(dividingBy: 100))

                    // Helper: read a uniform from a per-coordinator cached
                    // snapshot. The previous implementation called
                    // getUniformSnapshot() (NSLock + full dictionary copy) on
                    // every getUniform() call — ~30-40 lock+copy operations per
                    // frame for CRT shaders, ~1800-2400/sec at 60 fps, all
                    // wasted because the snapshot cannot change between adjacent
                    // lookups within the same draw() invocation. The first
                    // per-frame refresh also re-checks the store's generation:
                    // if the writer (live shader editor or preset activation)
                    // has not bumped it since the last frame, we keep the same
                    // cached dict and pay zero copy cost. Normal gameplay hits
                    // zero dict copies per frame after the first frame.
                    if let result = ShaderManager.getUniformSnapshotIfChanged(cachedGeneration: cachedUniformGeneration),
                       result.didChange {
                        cachedUniformSnapshot = result.snapshot
                        cachedUniformGeneration = result.generation
                    }
                    let uniformSnapshot = cachedUniformSnapshot
                    func getUniform(_ name: String, fallback: Float) -> Float {
                        return uniformSnapshot[name] ?? fallback
                    }

                    enc.setRenderPipelineState(pipeline)
                    enc.setFragmentTexture(frameTex, index: 0)

                    switch fragmentName {
                    case "fragmentCRT", "fragmentPassthrough":
                        // Use preset defaults for all uniforms - no ROMSettings fallback
                        // Genesis bleeding is quite noticeable.
                        let scanInt = getUniform("scanlineIntensity", fallback: 0.6)
                        let barrelAmt = getUniform("barrelAmount", fallback: 0.05)
                        let colorB = getUniform("colorBoost", fallback: 1.1)
                        var u = CRTUniforms(
                            scanlineIntensity: scanInt,
                            barrelAmount: barrelAmt,
                            colorBoost: colorB,
                            time: time,
                            bleedAmount: getUniform("bleedAmount", fallback: 0.0),
                            texSizeX: Float(frameTex.width),
                            texSizeY: Float(frameTex.height),
                            vignetteStrength: getUniform("vignetteStrength", fallback: 0.45),
                            flickerStrength: getUniform("flickerStrength", fallback: 0.005),
                            bloomStrength: getUniform("bloomStrength", fallback: 1.3),
                            chromaAmount: getUniform("chromaAmount", fallback: 0.0012),
                            softnessAmount: getUniform("softnessAmount", fallback: 0.0008),
                            bezelRounding: getUniform("bezelRounding", fallback: 0.04),
                            bezelGlow: getUniform("bezelGlow", fallback: 0.35),
                            bezelReflectionBlur: getUniform("bezelReflectionBlur", fallback: 0.02),
                            tintR: getUniform("tintR", fallback: 0.96),
                            tintG: getUniform("tintG", fallback: 1.04),
                            tintB: getUniform("tintB", fallback: 0.95),
                            useDistort: getUniform("useDistort", fallback: 1.0),
                            useScan: getUniform("useScan", fallback: 1.0),
                            useBleed: getUniform("useBleed", fallback: 1.0),
                            useSoft: getUniform("useSoft", fallback: 1.0),
                            useChroma: getUniform("useChroma", fallback: 1.0),
                            useWhite: getUniform("useWhite", fallback: 1.0),
                            useVig: getUniform("useVig", fallback: 1.0),
                            useFlick: getUniform("useFlick", fallback: 1.0),
                            useBezel: getUniform("useBezel", fallback: 1.0),
                            useBloom: getUniform("useBloom", fallback: 0.0),

                            // Subpixel mask controls
                            maskPixelSpacingH: getUniform("maskPixelSpacingH", fallback: 3.0),
                            maskPixelSpacingV: getUniform("maskPixelSpacingV", fallback: 3.0),
                            maskSubpixelGap: getUniform("maskSubpixelGap", fallback: 0.3),
useMask: getUniform("useMask", fallback: 0.0),

outputWidth: Float(viewport.width),
outputHeight: Float(viewport.height)
)
                        enc.setFragmentBytes(&u, length: MemoryLayout<CRTUniforms>.stride, index: 0)
                    case "fragmentFamicomRF":
                        let colorB = getUniform("colorBoost", fallback: 1.0)
                        var u = FamicomRFUniforms(
                            time: time,
                            texSizeX: Float(frameTex.width),
                            texSizeY: Float(frameTex.height),
                            outputWidth: vpW,
                            outputHeight: vpH,
                            signalStrength: getUniform("signalStrength", fallback: 0.9),
                            snowAmount: getUniform("snowAmount", fallback: 0.5),
                            tuning: getUniform("tuning", fallback: 0.0),
                            overscan: getUniform("overscan", fallback: 0.047),
                            saturation: getUniform("saturation", fallback: 1.0),
                            hue: getUniform("hue", fallback: 0.0),
                            colorMode: getUniform("colorMode", fallback: 1.0),
                            brightness: getUniform("brightness", fallback: 1.0),
                            contrast: getUniform("contrast", fallback: 1.0),
                            bleedAmount: getUniform("bleedAmount", fallback: 0.35),
                            chromaAmount: getUniform("chromaAmount", fallback: 0.4),
                            ntscAmount: getUniform("ntscAmount", fallback: 0.25),
                            barrelAmount: getUniform("barrelAmount", fallback: 0.06),
                            scanlineIntensity: getUniform("scanlineIntensity", fallback: 0.4),
                            vignetteStrength: getUniform("vignetteStrength", fallback: 0.6),
                            flickerStrength: getUniform("flickerStrength", fallback: 0.006),
                            colorBoost: colorB,
                            tintR: getUniform("tintR", fallback: 0.95),
                            tintG: getUniform("tintG", fallback: 1.02),
                            tintB: getUniform("tintB", fallback: 0.98),
                            channel: getUniform("channel", fallback: 1.0),
                            showOSD: getUniform("showOSD", fallback: 1.0),
                            useNtsc: getUniform("useNtsc", fallback: 1.0),
                            useDistort: getUniform("useDistort", fallback: 1.0),
                            useScan: getUniform("useScan", fallback: 1.0),
                            useBleed: getUniform("useBleed", fallback: 1.0),
                            useChroma: getUniform("useChroma", fallback: 1.0),
                            useVig: getUniform("useVig", fallback: 1.0),
                            useFlick: getUniform("useFlick", fallback: 1.0),
                            useBezel: getUniform("useBezel", fallback: 1.0),
                            bezelRounding: getUniform("bezelRounding", fallback: 0.05),
                            bezelGlow: getUniform("bezelGlow", fallback: 0.23),
                            bezelReflectionBlur: getUniform("bezelReflectionBlur", fallback: 0.02),
                            interference: getUniform("interference", fallback: 0.2),
                            ghosting: getUniform("ghosting", fallback: 0.15),
                            tearing: getUniform("tearing", fallback: 0.1),
                            colorLoss: getUniform("colorLoss", fallback: 0.0),
                            barsAmount: getUniform("barsAmount", fallback: 0.1)
                        )
                        enc.setFragmentBytes(&u, length: MemoryLayout<FamicomRFUniforms>.stride, index: 0)
                    case "fragmentRfDisplay":
                        let colorB = getUniform("colorBoost", fallback: 1.0)
                        // Live instability published by the RF decoder bridge.
                        let dyn = RfDynamicStateGet()
                        var u = RfDisplayUniforms(
                            time: time,
                            texSizeX: Float(frameTex.width),
                            texSizeY: Float(frameTex.height),
                            outputWidth: vpW,
                            outputHeight: vpH,
                            barrelAmount: getUniform("barrelAmount", fallback: 0.06),
                            scanlineIntensity: getUniform("scanlineIntensity", fallback: 0.4),
                            vignetteStrength: getUniform("vignetteStrength", fallback: 0.6),
                            flickerStrength: getUniform("flickerStrength", fallback: 0.006),
                            colorBoost: colorB,
                            tintR: getUniform("tintR", fallback: 0.95),
                            tintG: getUniform("tintG", fallback: 1.02),
                            tintB: getUniform("tintB", fallback: 0.98),
                            channel: getUniform("channel", fallback: 1.0),
                            showOSD: getUniform("showOSD", fallback: 1.0),
                            useDistort: getUniform("useDistort", fallback: 1.0),
                            useScan: getUniform("useScan", fallback: 1.0),
                            useVig: getUniform("useVig", fallback: 1.0),
                            useFlick: getUniform("useFlick", fallback: 1.0),
                            signalLoss: dyn.signalLoss,
                            rollOffset: dyn.rollOffset,
                            rollShear: dyn.rollShear,
                            glitch: dyn.glitch,
                            tear: dyn.tear,
                            hShift: dyn.hShift,
                            vHold: getUniform("vHold", fallback: 0.0),
                            hHold: getUniform("hHold", fallback: 0.0),
                            vPos: getUniform("vPos", fallback: 0.0),
                            hPos: getUniform("hPos", fallback: 0.0),
                            useBezel: getUniform("useBezel", fallback: 1.0),
                            useBezelReflection: getUniform("useBezelReflection", fallback: 1.0),
                            bezelRounding: getUniform("bezelRounding", fallback: 0.05),
                            bezelGlow: getUniform("bezelGlow", fallback: 0.23),
                            bezelReflectionBlur: getUniform("bezelReflectionBlur", fallback: 0.02)
                        )
                        enc.setFragmentBytes(&u, length: MemoryLayout<RfDisplayUniforms>.stride, index: 0)
                    case "fragmentDotMatrixLCD":
                        // Use preset defaults for all uniforms
                        let colorB = getUniform("colorBoost", fallback: 1.0)
                        var u = DotMatrixLCDUniforms(
                            dotOpacity: getUniform("dotOpacity", fallback: 0.85),
                            metallicIntensity: getUniform("metallicIntensity", fallback: 0.5),
                            specularShininess: getUniform("specularShininess", fallback: 8.0),
                            colorBoost: colorB,
                            sourceSize: SIMD4<Float>(fw, fh, 1.0/fw, 1.0/fh),
                            outputSize: SIMD4<Float>(vpW, vpH, 0.0, 0.0)
                        )
                        enc.setFragmentBytes(&u, length: MemoryLayout<DotMatrixLCDUniforms>.stride, index: 0)
                    case "fragmentLottesCRT":
                        let colorB = getUniform("colorBoost", fallback: 1.1)
                        var u = LottesUniforms(
                            scanlineStrength: getUniform("scanlineStrength", fallback: 0.5),
                            maskStrength: getUniform("maskStrength", fallback: 0.4),
                            bloomAmount: getUniform("bloomAmount", fallback: 0.15),
                            curvatureAmount: getUniform("curvatureAmount", fallback: 0.02),
                            colorBoost: colorB,
                            _pad: 0,
                            sourceSize: SIMD4<Float>(fw, fh, 1.0/fw, 1.0/fh),
                            outputSize: SIMD4<Float>(vpW, vpH, 0.0, 0.0)
                        )
                        enc.setFragmentBytes(&u, length: MemoryLayout<LottesUniforms>.stride, index: 0)
                    case "fragmentMorphCRT":
                        ensureTemporalTextures(width: frameTex.width, height: frameTex.height, device: device, sourceFormat: frameTex.pixelFormat)
                        let colorB = getUniform("colorBoost", fallback: 1.1)
                        var u = MorphCRTUniforms(
                            time: time,
                            sourceSize: SIMD4<Float>(fw, fh, 1.0/fw, 1.0/fh),
                            outputSize: SIMD4<Float>(vpW, vpH, 1.0/vpW, 1.0/vpH),

                            compositeAmount: getUniform("compositeAmount", fallback: 1.0),
                            subcarrierPhase: getUniform("subcarrierPhase", fallback: 1.875),
                            dotCrawl: getUniform("dotCrawl", fallback: 0.4),
                            blendOnly: getUniform("blendOnly", fallback: 0.0),

                            amplifierBlur: getUniform("amplifierBlur", fallback: 0.5),

                            scanlineStrength: getUniform("scanlineStrength", fallback: 0.75),
                            scanDarkWidth: getUniform("scanDarkWidth", fallback: 0.25),
                            scanBrightWidth: getUniform("scanBrightWidth", fallback: 1.0),

                            maskStrength: getUniform("maskStrength", fallback: 0.4),
                            maskPitch: getUniform("maskPitch", fallback: 4.0),
                            maskType: getUniform("maskType", fallback: 0.0),

                            glowStrength: getUniform("glowStrength", fallback: 0.5),
                            glowSize: getUniform("glowSize", fallback: 3.0),
                            glowTint: getUniform("glowTint", fallback: 0.5),

                            edgeDimming: getUniform("edgeDimming", fallback: 0.4),

                            curvature: getUniform("curvature", fallback: 0.06),
                            cornerRadius: getUniform("cornerRadius", fallback: 0.02),
                            useCurvature: getUniform("useCurvature", fallback: 1.0),

                            convH: getUniform("convH", fallback: 1.0),
                            convV: getUniform("convV", fallback: 0.5),
                            cornerConv: getUniform("cornerConv", fallback: 0.6),
                            useConv: getUniform("useConv", fallback: 1.0),

                            whiteTemp: getUniform("whiteTemp", fallback: 0.0),
                            colorBoost: colorB,

                            tubeSag: getUniform("tubeSag", fallback: 0.2),

                            rfAmount: getUniform("rfAmount", fallback: 0.0),
                            snowAmount: getUniform("snowAmount", fallback: 0.5),
                            ghosting: getUniform("ghosting", fallback: 0.3),
                            interference: getUniform("interference", fallback: 0.3),
                            tuningDrift: getUniform("tuningDrift", fallback: 0.3),

                            combMode: getUniform("combMode", fallback: 0.0),

                            beamScanMode: getUniform("beamScanMode", fallback: 0.0),
                            persistence: getUniform("persistence", fallback: 0.5),
                            strobeLength: getUniform("strobeLength", fallback: 0.5),

                            bezelReflection: getUniform("bezelReflection", fallback: 0.5),

                            gamutMode: getUniform("gamutMode", fallback: 0.0),

                            overshoot: getUniform("overshoot", fallback: 0.3),

                            palMode: getUniform("palMode", fallback: 0.0),
                            hanoverBars: getUniform("hanoverBars", fallback: 0.0),
                            bezelFrame: getUniform("bezelFrame", fallback: 0.5),

                            useComposite: getUniform("useComposite", fallback: 0.0),
                            useBlur: getUniform("useBlur", fallback: 1.0),
                            useScanlines: getUniform("useScanlines", fallback: 1.0),
                            useMask: getUniform("useMask", fallback: 1.0),
                            useGlow: getUniform("useGlow", fallback: 1.0),

                            _pad: temporalHistoryCount >= 4 ? 1.0 : 0.0
                        )
                        enc.setFragmentBytes(&u, length: MemoryLayout<MorphCRTUniforms>.stride, index: 0)
                        enc.setFragmentTexture(frameTex, index: 0)
                        // temporalIndex holds the most recently stored frame,
                        // so it is T-1 for this draw.
                        for i in 1...4 {
                            if let tex = getTemporalTexture(at: (temporalIndex - (i - 1) + 5) % 5) {
                                enc.setFragmentTexture(tex, index: i)
                            }
                        }
                        frameCounter += 1
                    case "fragmentSharpBilinear":
                        let colorB = getUniform("colorBoost", fallback: 1.0)
                        var u = SharpBilinearUniforms(
                            sharpness: getUniform("sharpness", fallback: 0.8),
                            colorBoost: colorB,
                            scanlineOpacity: getUniform("scanlineOpacity", fallback: 0.0),
                            _pad: 0,
                            sourceSize: SIMD4<Float>(fw, fh, 1.0/fw, 1.0/fh),
                            outputSize: SIMD4<Float>(vpW, vpH, 0.0, 0.0)
                        )
                        enc.setFragmentBytes(&u, length: MemoryLayout<SharpBilinearUniforms>.stride, index: 0)
                    case "fragmentGlyphText":
                        var u = GlyphTextUniforms(
                            cellSize: getUniform("cellSize", fallback: 2.0),
                            contrast: getUniform("contrast", fallback: 1.15),
                            gamma: getUniform("gamma", fallback: 1.0),
                            brightness: getUniform("brightness", fallback: 1.0),
                            saturation: getUniform("saturation", fallback: 0.85),
                            background: getUniform("background", fallback: 0.0),
                            colorMode: getUniform("colorMode", fallback: 0.0),
                            glyphSet: getUniform("glyphSet", fallback: 0.0),
                            sourceSize: SIMD4<Float>(fw, fh, 1.0/fw, 1.0/fh),
                            outputSize: SIMD4<Float>(vpW, vpH, 1.0/vpW, 1.0/vpH)
                        )
                        enc.setFragmentBytes(&u, length: MemoryLayout<GlyphTextUniforms>.stride, index: 0)
                    case "fragment8bGameBoy":
                        let colorB = getUniform("colorBoost", fallback: 1.0)
                        var u = EightBitGameBoyUniforms(
                            gridStrength: getUniform("gridStrength", fallback: 0.4),
                            pixelSeparation: getUniform("pixelSeparation", fallback: 0.05),
                            brightnessBoost: getUniform("brightnessBoost", fallback: 1.2),
                            colorBoost: colorB,
                            sourceSize: SIMD4<Float>(fw, fh, 1.0/fw, 1.0/fh),
                            outputSize: SIMD4<Float>(vpW, vpH, 0.0, 0.0),
                            showCase: getUniform("showCase", fallback: 1.0),
                            showStrip: getUniform("showStrip", fallback: 1.0),
                            lightPositionIndex: getUniform("lightPositionIndex", fallback: 0.0),
                            lightStrength: getUniform("lightStrength", fallback: 1.0)
                        )
                        enc.setFragmentBytes(&u, length: MemoryLayout<EightBitGameBoyUniforms>.stride, index: 0)
                    case "fragment8BitGBC":
                        // Game Boy Color with 4-frame temporal feedback
                        ensureTemporalTextures(width: frameTex.width, height: frameTex.height, device: device, sourceFormat: frameTex.pixelFormat)
                        let colorB = getUniform("colorBoost", fallback: 1.81)
                        let gw = getUniform("ghostWeights", fallback: 0.39)
                        // Compute flags from enable toggles
                        var flags: UInt32 = 0
                        let ghostEnabled = getUniform("enableGhost", fallback: 1.0) > 0.5
                        let gridEnabled = getUniform("enableGrid", fallback: 1.0) > 0.5
                        let aberrationEnabled = getUniform("enableAberration", fallback: 1.0) > 0.5
                        let bleedEnabled = getUniform("enableBleed", fallback: 1.0) > 0.5
                        let newtonRingsEnabled = getUniform("enableNewtonRings", fallback: 1.0) > 0.5
                        let jitterEnabled = getUniform("enableJitter", fallback: 1.0) > 0.5
                        let reflectionEnabled = getUniform("enableReflection", fallback: 1.0) > 0.5
                        let grainEnabled = getUniform("enableGrain", fallback: 1.0) > 0.5
                        let vignetteEnabled = getUniform("enableVignette", fallback: 1.0) > 0.5
                        let topographyEnabled = getUniform("enableTopography", fallback: 1.0) > 0.5
                        let colorMatrixEnabled = getUniform("enableColorMatrix", fallback: 1.0) > 0.5
                        let shadowEnabled = getUniform("enableShadow", fallback: 1.0) > 0.5
                        let transparencyEnabled = getUniform("enableTransparency", fallback: 1.0) > 0.5
                        let polarizerEnabled = getUniform("enablePolarizer", fallback: 1.0) > 0.5
                        if ghostEnabled { flags |= 1 << 0 } // FLAG_GHOSTING
                        if gridEnabled { flags |= 1 << 1 } // FLAG_GRID
                        if aberrationEnabled { flags |= 1 << 2 } // FLAG_ABERRATION
                        if bleedEnabled { flags |= 1 << 3 } // FLAG_BLEED
                        if newtonRingsEnabled { flags |= 1 << 4 } // FLAG_NEWTON_RINGS
                        if jitterEnabled { flags |= 1 << 5 } // FLAG_JITTER
                        if reflectionEnabled { flags |= 1 << 6 } // FLAG_REFLECTION
                        if grainEnabled { flags |= 1 << 7 } // FLAG_GRAIN
                        if vignetteEnabled { flags |= 1 << 8 } // FLAG_VIGNETTE
                        if topographyEnabled { flags |= 1 << 9 } // FLAG_TOPOGRAPHY
                        if colorMatrixEnabled { flags |= 1 << 10 } // FLAG_COLOR_MATRIX
                        if shadowEnabled { flags |= 1 << 11 } // FLAG_SHADOW
                        if transparencyEnabled { flags |= 1 << 12 } // FLAG_TRANSPARENCY
                        if polarizerEnabled { flags |= 1 << 13 } // FLAG_POLARIZER

                        // "Random" light position (9) resolves to a concrete 0…8
                        // index. Re-roll when the setting changes to Random.
                        let lightSetting = getUniform("lightPositionIndex", fallback: 0.0)
                        if lightSetting != lastLightPositionSetting {
                            lastLightPositionSetting = lightSetting
                            if lightSetting >= 9.0 { randomLightPosition = Float(Int.random(in: 0...8)) }
                        }
                        let lightIndex = lightSetting >= 9.0 ? randomLightPosition : lightSetting

                        var u = GBCUniforms(
                            dotOpacity: getUniform("dotOpacity", fallback: 0.0),
                            specularShininess: getUniform("specularShininess", fallback: 2.5),
                            colorBoost: colorB,
                            ghostingWeight: gw,
                            frameIndex: frameCounter,
                            flags: flags,
                            brightnessBoost: getUniform("brightnessBoost", fallback: 1.21),
                            showShell: getUniform("showShell", fallback: 1.0),
                            lightPositionIndex: lightIndex,
                            lightStrength: getUniform("lightStrength", fallback: 1.0),
                            shellColorIndex: {
                                let val = getUniform("shellColorIndex", fallback: 0.0)
                                return val
                            }(),
                            shellView: getUniform("shellView", fallback: 0.0),
                            gridThicknessDark: getUniform("gridThicknessDark", fallback: 0.3),
                            gridThicknessLight: getUniform("gridThicknessLight", fallback: 0.1),
                            sourceSize: SIMD4<Float>(fw, fh, 0, 0),
                            outputSize: SIMD4<Float>(vpW, vpH,
                                                     Float(viewport.width), Float(viewport.height)),
                            backingBrightness: getUniform("backingBrightness", fallback: 0.84),
                            polarizerTint: getUniform("polarizerTint", fallback: 1.0),
                            shadowOffsetX: getUniform("shadowOffsetX", fallback: 11.0),
                            shadowOffsetY: getUniform("shadowOffsetY", fallback: 12.0),
                            shadowOpacity: getUniform("shadowOpacity", fallback: 0.3),
                            shadowBlur: getUniform("shadowBlur", fallback: 1.0),
                            transparency: getUniform("transparency", fallback: 0.29),
                            gridBias: getUniform("gridBias", fallback: 0.49)
                        )
                        enc.setFragmentBytes(&u, length: MemoryLayout<GBCUniforms>.stride, index: 0)
                        // Set all 5 textures: frame0=current, frame1=T-1, frame2=T-2, frame3=T-3, frame4=T-4
                        enc.setFragmentTexture(frameTex, index: 0)
                        for i in 1...4 {
                            if let tex = getTemporalTexture(at: (temporalIndex - i + 5) % 5) {
                                enc.setFragmentTexture(tex, index: i)
                            }
                        }
                        frameCounter += 1
                    case "fragmentLiteCRT":
                        let colorB = getUniform("colorBoost", fallback: 1.0)
                        var u = LiteCRTUniforms(
                            scanlineIntensity: getUniform("scanlineIntensity", fallback: 0.3),
                            phosphorStrength: getUniform("phosphorStrength", fallback: 0.2),
                            brightness: getUniform("brightness", fallback: 1.1),
                            colorBoost: colorB
                        )
                        enc.setFragmentBytes(&u, length: MemoryLayout<LiteCRTUniforms>.stride, index: 0)
                    case "fragmentMattiasCRT":
                        var u = MattiasCRTUniforms(
                            curvature: getUniform("curvature", fallback: 0.5),
                            scanSpeed: getUniform("scanSpeed", fallback: 1.0),
                            time: time,
                            texSizeX: fw,
                            texSizeY: fh,
                            outputW: Float(viewport.width),
                            outputH: Float(viewport.height),
                            sourceW: fw,
                            sourceH: fh,
                            sourceAspect: fw / fh
                        )
                        enc.setFragmentBytes(&u, length: MemoryLayout<MattiasCRTUniforms>.stride, index: 0)
                        enc.setFragmentTexture(frameTex, index: 0)
                    case "fragmentScaleSmooth":
                        let colorB = getUniform("colorBoost", fallback: 1.0)
                        var u = ScaleSmoothUniforms(
                            smoothness: getUniform("smoothness", fallback: 1.0),
                            colorBoost: colorB,
                            sourceSize: SIMD4<Float>(fw, fh, 1.0/fw, 1.0/fh)
                        )
                        enc.setFragmentBytes(&u, length: MemoryLayout<ScaleSmoothUniforms>.stride, index: 0)
                    case "fragmentGBAShader":
                        ensureTemporalTextures(width: frameTex.width, height: frameTex.height, device: device, sourceFormat: frameTex.pixelFormat)
                        let colorB = getUniform("colorBoost", fallback: 1.0)
                        var u = GBAUniforms(
                            dotOpacity: getUniform("dotOpacity", fallback: 0.8),
                            specularShininess: getUniform("specularShininess", fallback: 1.0),
                            colorBoost: colorB,
                            ghostingWeight: getUniform("ghostingWeight", fallback: 0.25),
                            physicalDepth: getUniform("physicalDepth", fallback: 0.2),
                            frameIndex: UInt32(frameCounter % 60),
                            sourceSize: SIMD4<Float>(fw, fh, 1.0/fw, 1.0/fh),
                            outputSize: SIMD4<Float>(vpW, vpH, 0.0, 0.0),
                            lightPositionIndex: getUniform("lightPositionIndex", fallback: 0.0)
                        )
                        enc.setFragmentBytes(&u, length: MemoryLayout<GBAUniforms>.stride, index: 0)
                        enc.setFragmentTexture(frameTex, index: 0)
                        for i in 1...2 {
                            if let tex = getTemporalTexture(at: (temporalIndex - i + 5) % 5) {
                                enc.setFragmentTexture(tex, index: i)
                            }
                        }
                        frameCounter += 1
                    case "fragmentPSPShader":
                        ensureTemporalTextures(width: frameTex.width, height: frameTex.height, device: device, sourceFormat: frameTex.pixelFormat)
                        let pspColorB = getUniform("colorBoost", fallback: 1.0)
                        let pspGamut = simd_float3x3(
                            SIMD3<Float>(getUniform("gamutR0C0", fallback: 1.0), getUniform("gamutR1C0", fallback: 0.0), getUniform("gamutR2C0", fallback: 0.0)),
                            SIMD3<Float>(getUniform("gamutR0C1", fallback: 0.0), getUniform("gamutR1C1", fallback: 1.0), getUniform("gamutR2C1", fallback: 0.0)),
                            SIMD3<Float>(getUniform("gamutR0C2", fallback: 0.0), getUniform("gamutR1C2", fallback: 0.0), getUniform("gamutR2C2", fallback: 1.0))
                        )
                        var pspU = PSPUniforms(
                            dotOpacity: getUniform("dotOpacity", fallback: 0.85),
                            specularShininess: getUniform("specularShininess", fallback: 0.8),
                            colorBoost: pspColorB,
                            ghostingWeight: getUniform("ghostingWeight", fallback: 0.15),
                            physicalDepth: getUniform("physicalDepth", fallback: 0.15),
                            frameIndex: UInt32(frameCounter % 60),
                            sourceSize: SIMD4<Float>(fw, fh, 1.0/fw, 1.0/fh),
                            outputSize: SIMD4<Float>(vpW, vpH, 0.0, 0.0),
                            lightPositionIndex: getUniform("lightPositionIndex", fallback: 0.0),
                            physicalLineWidth: getUniform("physicalLineWidth", fallback: 0.8),
                            _pad0: 0.0,
                            _pad1: 0.0,
                            colorGamut: pspGamut
                        )
                        enc.setFragmentBytes(&pspU, length: MemoryLayout<PSPUniforms>.stride, index: 0)
                        enc.setFragmentTexture(frameTex, index: 0)
                        for i in 1...2 {
                            if let tex = getTemporalTexture(at: (temporalIndex - i + 5) % 5) {
                                enc.setFragmentTexture(tex, index: i)
                            }
                        }
                        frameCounter += 1
                    case "fragmentCRTMultipass":
                        ensureTemporalTextures(width: frameTex.width, height: frameTex.height, device: device, sourceFormat: frameTex.pixelFormat)
                        let colorB = getUniform("colorBoost", fallback: 1.0)
                        var u = CRTMultipassUniforms(
                            scanlineIntensity: getUniform("scanlineIntensity", fallback: 0.45),
                            barrelAmount: getUniform("barrelAmount", fallback: 0.15),
                            colorBoost: colorB,
                            time: time,
                            ghostingWeight: getUniform("ghostingWeight", fallback: 0.3),
                            bleedAmount: getUniform("bleedAmount", fallback: 0.0),
                            texSizeX: fw,
                            texSizeY: fh,
                            vignetteStrength: getUniform("vignetteStrength", fallback: 0.6),
                            flickerStrength: getUniform("flickerStrength", fallback: 0.05),
                            bloomStrength: getUniform("bloomStrength", fallback: 0.25),
                            chromaAmount: getUniform("chromaAmount", fallback: 0.4),
                            softnessAmount: getUniform("softnessAmount", fallback: 0.2),
                            bezelRounding: getUniform("bezelRounding", fallback: 0.1),
                            bezelGlow: getUniform("bezelGlow", fallback: 0.5),
                            bezelReflectionBlur: getUniform("bezelReflectionBlur", fallback: 0.02),
                            tintR: getUniform("tintR", fallback: 1.0),
                            tintG: getUniform("tintG", fallback: 1.0),
                            tintB: getUniform("tintB", fallback: 1.0),
                            useDistort: getUniform("useDistort", fallback: 1.0),
                            useScan: getUniform("useScan", fallback: 1.0),
                            useBleed: getUniform("useBleed", fallback: 1.0),
                            useSoft: getUniform("useSoft", fallback: 1.0),
                            useChroma: getUniform("useChroma", fallback: 1.0),
                            useWhite: getUniform("useWhite", fallback: 1.0),
                            useVig: getUniform("useVig", fallback: 1.0),
                            useFlick: getUniform("useFlick", fallback: 1.0),
                            useBezel: getUniform("useBezel", fallback: 1.0),
                            useBloom: getUniform("useBloom", fallback: 1.0),

                            // New additions
                            phosphorDecay: getUniform("phosphorDecay", fallback: 0.5),
                            maskPixelSpacingH: getUniform("maskPixelSpacingH", fallback: 3.0),
                            maskPixelSpacingV: getUniform("maskPixelSpacingV", fallback: 3.0),
                            maskSubpixelGap: getUniform("maskSubpixelGap", fallback: 0.3),
useMask: getUniform("useMask", fallback: 1.0),

outputWidth: Float(viewport.width),
outputHeight: Float(viewport.height)
)
                        enc.setFragmentBytes(&u, length: MemoryLayout<CRTMultipassUniforms>.stride, index: 0)
                        enc.setFragmentTexture(frameTex, index: 0)
                        for i in 1...4 {
                            if let tex = getTemporalTexture(at: (temporalIndex - i + 5) % 5) {
                                enc.setFragmentTexture(tex, index: i)
                            }
                        }
                        frameCounter += 1
                    case "fragmentPittmanPresent":
                        // Kyle Pittman CRTSim chain (final present). Composite,
                        // screen, downsample, and upsample already ran in
                        // runPittmanIntermediatePasses; blend screen and
                        // upsample here.
                        // Missing intermediates fall back to the live frame so
                        // a failed allocation degrades instead of crashing.
                        var u = pittmanUniforms(snapshot: uniformSnapshot, frameTex: frameTex,
                                                vpW: vpW, vpH: vpH)
                        u.time = time
                        enc.setFragmentBytes(&u, length: MemoryLayout<CRTPittmanUniforms>.stride, index: 0)
                        enc.setFragmentTexture(pittmanScreenTex ?? frameTex, index: 0)
                        enc.setFragmentTexture(pittmanUpTex ?? pittmanDownTex ?? frameTex, index: 1)
                        frameCounter += 1
                    case "fragmentCRTShaderOptics":
                        // Horizontal and vertical reconstruction already ran
                        // into intermediates; render the optics pass here.
                        var u = crtShaderUniforms(
                            snapshot: uniformSnapshot,
                            frameTex: frameTex,
                            outputOrigin: CGPoint(x: viewport.originX, y: viewport.originY),
                            outputW: Float(viewport.width),
                            outputH: Float(viewport.height))
                        enc.setFragmentBytes(&u, length: MemoryLayout<CRTShaderUniforms>.stride, index: 0)
                        enc.setFragmentTexture(crtShaderVerticalTex ?? frameTex, index: 0)
                    default:
                        // Fallback to basic passthrough/CRT style
                        let colorB = getUniform("colorBoost", fallback: 1.0)
                        var u = CRTUniforms(
                            scanlineIntensity: 0.0,
                            barrelAmount: 0.0,
                            colorBoost: colorB,
                            time: time,
                            bleedAmount: getUniform("bleedAmount", fallback: 0.0),
                            texSizeX: Float(frameTex.width),
                            texSizeY: Float(frameTex.height),
                            vignetteStrength: 0.0,
                            flickerStrength: 0.0,
                            bloomStrength: 0.0,
                            chromaAmount: 0.0,
                            softnessAmount: 0.0,
                            bezelRounding: 0.0,
                            bezelGlow: 0.0,
                            bezelReflectionBlur: 0.0,
                            tintR: 1.0,
                            tintG: 1.0,
                            tintB: 1.0,
                            useDistort: 0.0,
                            useScan: 0.0,
                            useBleed: 0.0,
                            useSoft: 0.0,
                            useChroma: 0.0,
                            useWhite: 0.0,
                            useVig: 0.0,
                            useFlick: 0.0,
                            useBezel: 0.0,
                            useBloom: 0.0,

                            // Subpixel mask controls
                            maskPixelSpacingH: 3.0,
                            maskPixelSpacingV: 3.0,
                            maskSubpixelGap: 0.3,
useMask: 0.0,

outputWidth: Float(viewport.width),
outputHeight: Float(viewport.height)
)
                        enc.setFragmentBytes(&u, length: MemoryLayout<CRTUniforms>.stride, index: 0)
                    }

                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                    enc.endEncoding()

                    // For shaders with temporal feedback: maintain rolling history
                    // Must happen AFTER render encoder ends
                    // Advance first, then write to that slot (becomes T-1 for next frame)
                    if Self.temporalFeedbackShaders.contains(fragmentName) {
                        advanceTemporalIndex()
                        let blit = cmdBuffer.makeBlitCommandEncoder()
                        if let tex = temporalTextures[temporalIndex] {
                            blit?.copy(from: frameTex, to: tex)
                        }
                        blit?.endEncoding()
                        temporalHistoryCount = min(temporalHistoryCount + 1, 4)
                    }

                    // Recording: capture emulator frame for streaming/recording
                    let isRecording = StreamRecordingService.shared.isRecording
                    let needFrameCapture = isRecording || RollingVideoBufferService.shared.isEnabled
                    if needFrameCapture {
                        if isRecording && !wasRecordingFlag {
                            // Fresh recording session — first-ever capture, or
                            // a new writer session after
                            // RollingVideoBufferService rotated a chunk /
                            // user toggled recording. Re-anchor so this frame's
                            // PTS starts at zero, matching the new writer
                            // session and the audio PTS anchor set in
                            // StreamRecordingService.startRecording.
                            recordingStartTime = CACurrentMediaTime()
                            recordingFrameCount = 0
                        }
                        wasRecordingFlag = isRecording
                        let now = CACurrentMediaTime()
                        _ = CMTime(seconds: now - recordingStartTime, preferredTimescale: 600)
                        recordingFrameCount += 1

                        performFrameCapture(
                            commandBuffer: cmdBuffer,
                            device: device,
                            drawableTexture: drawable.texture,
                            frameTex: frameTex
                        )
                    } else {
                        recordingStartTime = 0
                        wasRecordingFlag = false
                    }

                    // Screenshot capture: copy drawable + (optional) native to shared textures,
                    //  read bytes in completion handler. Requires frameTex to be available.
                    if pendingDisplayURL != nil, let frameTex = runner.currentFrameTexture {
                        let displayURL = pendingDisplayURL
                        let nativeURL = pendingNativeURL
                        performScreenshotCapture(
                            commandBuffer: cmdBuffer,
                            device: device,
                            drawable: drawable.texture,
                            sourceNative: frameTex,
                            displayURL: displayURL,
                            nativeURL: nativeURL
                        )
                        pendingDisplayURL = nil
                        pendingNativeURL = nil
                        pendingWantsNative = false
                        let cb = pendingOnComplete
                        pendingOnComplete = nil
                        if let cb = cb {
                            cmdBuffer.addCompletedHandler { _ in
                                var saved: [URL] = []
                                if let u = displayURL { saved.append(u) }
                                if let u = nativeURL { saved.append(u) }
                                cb(saved)
                            }
                        }
                    }
                    innerDrawCount += 1

                    if innerDrawCount <= 3 {
                        #if LOG_EXTREME
                        LoggerService.extreme(category: "Metal", "Drawing frame \(innerDrawCount) with texture \(frameTex.width)x\(frameTex.height)")
                        #endif
                    }
                }
            } else {
                // No frame texture yet - just present black screen
                if innerDrawCount < 10 {
                    #if LOG_EXTREME
                    LoggerService.extreme(category: "Metal", "No frame texture yet, drawing black")
                    #endif
                }
            }
        } else {
            if innerDrawCount < 5 {
                #if LOG_DEBUG
                LoggerService.debug(category: "Metal", "Failed to get pipeline state for fragment shader")
                #endif
            }
        }

        // MARK: - Translation overlay (on-demand; zero cost when disabled)
        if TranslationService.shared.isEnabled {
            LoggerService.info(category: "TranslationOverlay", "draw: translation enabled")
            TranslationOverlayRenderer.shared.prepare(device: device)

            // Render overlay every frame translation is on, even without a
            // frame texture — the corner indicator shows the feature is active.
            // Render from stableTranslationResult (not pendingTranslationResult)
            // to prevent flicker when OCR detects slightly different boxes.
            let regions = stableTranslationResult?.regions ?? []
            let drawableSize = CGSize(width: drawable.texture.width, height: drawable.texture.height)
            let sourceSize = stableTranslationResult?.frameSize ?? drawableSize
            let gameRect: CGRect
            if let vp = currentGameViewport {
                gameRect = CGRect(x: vp.originX, y: vp.originY, width: vp.width, height: vp.height)
            } else {
                gameRect = CGRect(origin: .zero, size: drawableSize)
            }
            _ = TranslationOverlayRenderer.shared.renderOverlay(
                into: drawable.texture,
                sourceTexture: drawable.texture,
                regions: regions,
                commandBuffer: cmdBuffer,
                device: device,
                translationEnabled: true,
                sourceSize: sourceSize,
                gameRect: gameRect
            )
            if let result = stableTranslationResult {
                LoggerService.info(category: "TranslationOverlay", "draw: rendering \(result.regions.count) stable region(s)")
            } else {
                LoggerService.info(category: "TranslationOverlay", "draw: corner indicator only (no OCR result yet)")
            }

            // Only run OCR when we have a frame texture to read from.
            guard let frameTex = runner.currentFrameTexture else { return }

            // Standardize the core frame to RGBA8888 for OCR. This runs once
            // per frame when translation is on, converting any core output
            // format (NES .rgba8Unorm, SNES .b5g6r5Unorm, etc.) to a single
            // format that OCR can always read. This is the raw unshadered
            // core frame — before CRT/scanline effects — which is ideal for
            // text detection.
            ensureTranslationBlitPipeline(device: device)
            ensureTranslationFrameTexture(frameTex: frameTex, device: device, commandBuffer: cmdBuffer)
            guard let ocrTex = translationFrameTexture else {
                #if LOG_DEBUG
                LoggerService.debug(category: "TranslationOverlay", "OCR: could not create standardized texture")
                #endif
                return
            }

            // Per-frame OCR → translate pipeline. Runs every frame so the
            // overlay stays in sync with gameplay. If OCR is slower than
            // 1 frame, newer frames simply skip (we never fall behind).
            translationOcrFrameCounter += 1
            if translationOcrFrameCounter >= translationOcrInterval,
               !isProcessingOCR {
                translationOcrFrameCounter = 0
                isProcessingOCR = true

                // Read bytes from the standardized RGBA8888 texture on the
                // render thread (fast copy), then hand off to OCR queue.
                let bytesPerPixel = 4
                let bytesPerRow = ocrTex.width * bytesPerPixel
                let byteCount = ocrTex.width * ocrTex.height * bytesPerPixel
                var frameBytes = [UInt8](repeating: 0, count: byteCount)
                frameBytes.withUnsafeMutableBytes { pointer in
                    guard let base = pointer.baseAddress else { return }
                    ocrTex.getBytes(
                        base,
                        bytesPerRow: bytesPerRow,
                        from: MTLRegionMake2D(0, 0, ocrTex.width, ocrTex.height),
                        mipmapLevel: 0
                    )
                }
                let frameData = Data(frameBytes)
                let sourceLang = TranslationService.shared.sourceLanguage
                let targetLang = TranslationService.shared.resolvedTargetLanguage
                let ocrWidth = ocrTex.width
                let ocrHeight = ocrTex.height

                LoggerService.info(category: "TranslationOverlay", "OCR: launching task (frame \(frameCounter), \(ocrWidth)x\(ocrHeight), \(sourceLang)→\(targetLang))")

                Task.detached(priority: .userInitiated) {
                    let regions = await OCRService.shared.recognizeText(
                        from: frameData,
                        width: ocrWidth,
                        height: ocrHeight,
                        pixelFormat: ocrTex.pixelFormat,
                        sourceLanguage: sourceLang
                    )
                    LoggerService.info(category: "TranslationOverlay", "OCR: detected \(regions.count) region(s)")
                    let translated = await TranslationEngine.shared.translateBatch(regions, from: sourceLang, to: targetLang)
                    let result = TranslationFrameResult(
                        regions: translated,
                        frameSize: CGSize(width: ocrWidth, height: ocrHeight)
                    )
                    await MainActor.run {
                        // First result — accept immediately as both stable and candidate.
                        if self.stableTranslationResult == nil {
                            self.pendingTranslationResult = result
                            self.stableTranslationResult = result
                            self.candidateTranslationResult = result
                            self.candidateStabilityCount = 1
                            LoggerService.info(category: "TranslationOverlay", "First translation result (\(result.regions.count) region(s))")
                        } else if self.regionsMatch(result, self.stableTranslationResult!) {
                            // Matches what's already displayed — clear any candidate.
                            self.candidateTranslationResult = nil
                            self.candidateStabilityCount = 0
                        } else if let candidate = self.candidateTranslationResult,
                                   self.regionsMatch(result, candidate) {
                            // Same candidate as before — accumulate stability.
                            self.candidateStabilityCount += 1
                            if self.candidateStabilityCount >= self.translationStabilityThreshold {
                                // Promote candidate to stable.
                                self.pendingTranslationResult = result
                                self.stableTranslationResult = result
                                self.candidateTranslationResult = nil
                                self.candidateStabilityCount = 0
                                LoggerService.info(category: "TranslationOverlay", "Translation result updated (\(result.regions.count) region(s))")
                            }
                        } else {
                            // Completely new result — start tracking as candidate.
                            self.candidateTranslationResult = result
                            self.candidateStabilityCount = 1
                        }
                        self.isProcessingOCR = false
                    }
                }
            }
        }

        cmdBuffer.present(drawable)
        cmdBuffer.commit()
    }

    /// Returns true if two translation results have the same number of regions
    /// with matching bounding boxes (within a small tolerance). Text is NOT
    /// compared because OCR may read slightly different characters each frame
    /// (e.g. "O" vs "0", missing punctuation). If boxes are in the same place,
    /// it's the same dialogue line.
    private func regionsMatch(_ a: TranslationFrameResult, _ b: TranslationFrameResult?) -> Bool {
        guard let b = b else { return false }
        guard a.regions.count == b.regions.count else { return false }
        let tolerance: CGFloat = 8.0
        for (ra, rb) in zip(a.regions, b.regions) {
            let ba = ra.boundingBox
            let bb = rb.boundingBox
            guard abs(ba.origin.x - bb.origin.x) <= tolerance,
                  abs(ba.origin.y - bb.origin.y) <= tolerance,
                  abs(ba.size.width - bb.size.width) <= tolerance,
                  abs(ba.size.height - bb.size.height) <= tolerance else { return false }
        }
        return true
    }

    /// Capture the displayed Metal drawable + (optional) the native frame.
    /// Reads the data on commandBuffer completion and writes PNGs via ScreenshotService.
    private func performScreenshotCapture(commandBuffer: MTLCommandBuffer,
                                          device: MTLDevice,
                                          drawable: MTLTexture,
                                          sourceNative: MTLTexture,
                                          displayURL: URL?,
                                          nativeURL: URL?) {
        if let displayURL = displayURL {
            // Crop to the centered game sub-rect (same helper the recording
            // path uses) so the letterbox bars are not baked into the PNG.
            // Absolute-scale slang chains own the full-drawable layout, so
            // there are no bars — copying the whole drawable keeps their
            // bezel art intact.
            let crop: MTLRegion?
            if SlangCompilerService.shared.finalPassIsAbsolute {
                crop = nil
            } else {
                crop = Self.computeCenteredGameSubRect(
                    drawable: drawable,
                    frameTex: sourceNative,
                    isRotated: runner.currentFrameRotation == 1 || runner.currentFrameRotation == 3,
                    coreAspect: Double(XPCBridgeAdapter.shared.aspectRatio()),
                    systemID: runner.rom?.systemID
                )
            }
            ensureSharedTexture(
                target: &screenshotDisplayTexture,
                matching: drawable,
                device: device,
                size: MTLSize(width: crop?.size.width ?? drawable.width,
                              height: crop?.size.height ?? drawable.height,
                              depth: 1)
            )
            if let dest = screenshotDisplayTexture {
                let blit = commandBuffer.makeBlitCommandEncoder()
                if let crop = crop {
                    blit?.copy(
                        from: drawable,
                        sourceSlice: 0, sourceLevel: 0,
                        sourceOrigin: crop.origin,
                        sourceSize: crop.size,
                        to: dest,
                        destinationSlice: 0, destinationLevel: 0,
                        destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
                    )
                } else {
                    blit?.copy(from: drawable, to: dest)
                }
                blit?.endEncoding()
                let w = dest.width
                let h = dest.height
                let bpp = Self.bytesPerPixel(dest.pixelFormat)
                let bpr = w * bpp
                let pixelFormat = dest.pixelFormat
                let destHandle = UInt(bitPattern: Unmanaged.passRetained(dest as AnyObject).toOpaque())
                commandBuffer.addCompletedHandler { _ in
                    let tex = Unmanaged<AnyObject>.fromOpaque(UnsafeMutableRawPointer(bitPattern: destHandle)!).takeRetainedValue() as! MTLTexture
                    var pixels = [UInt8](repeating: 0, count: h * bpr)
                    tex.getBytes(&pixels, bytesPerRow: bpr,
                                  from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
                    let bgra = Self.convertToBGRA32(pixels, width: w, height: h, srcBPP: bpp, srcPixelFormat: pixelFormat)
                    ScreenshotService.writeBGRA(bgra, width: w, height: h, to: displayURL)
                }
            }
        }
        if let nativeURL = nativeURL {
            ensureSharedTexture(
                target: &screenshotNativeTexture,
                matching: sourceNative,
                device: device
            )
            if let dest = screenshotNativeTexture {
                let blit = commandBuffer.makeBlitCommandEncoder()
                blit?.copy(from: sourceNative, to: dest)
                blit?.endEncoding()
                let w = dest.width
                let h = dest.height
                let bpp = Self.bytesPerPixel(dest.pixelFormat)
                let bpr = w * bpp
                let pixelFormat = dest.pixelFormat
                let destHandle = UInt(bitPattern: Unmanaged.passRetained(dest as AnyObject).toOpaque())
                commandBuffer.addCompletedHandler { _ in
                    let tex = Unmanaged<AnyObject>.fromOpaque(UnsafeMutableRawPointer(bitPattern: destHandle)!).takeRetainedValue() as! MTLTexture
                    var pixels = [UInt8](repeating: 0, count: h * bpr)
                    tex.getBytes(&pixels, bytesPerRow: bpr,
                                  from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
                    let bgra = Self.convertToBGRA32(pixels, width: w, height: h, srcBPP: bpp, srcPixelFormat: pixelFormat)
                    ScreenshotService.writeBGRA(bgra, width: w, height: h, to: nativeURL)
                }
            }
        }
    }

    private func ensureSharedTexture(target: inout MTLTexture?,
                                     matching source: MTLTexture,
                                     device: MTLDevice,
                                     size: MTLSize? = nil) {
        // `size` lets the caller allocate a crop-sized destination (e.g. the
        // screenshot sub-rect) smaller than the source drawable.
        let width = max(1, size?.width ?? source.width)
        let height = max(1, size?.height ?? source.height)
        if let existing = target,
           existing.width == width,
           existing.height == height,
           existing.pixelFormat == source.pixelFormat {
            return
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: source.pixelFormat,
            width: width, height: height, mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .shared
        target = device.makeTexture(descriptor: desc)
    }

    nonisolated private static func bytesPerPixel(_ format: MTLPixelFormat) -> Int {
        switch format {
        case .bgra8Unorm, .rgba8Unorm, .rgba8Unorm_srgb, .bgra8Unorm_srgb:
            return 4
        case .b5g6r5Unorm, .a1bgr5Unorm, .bgr5A1Unorm:
            return 2
        case .r8Unorm, .r8Unorm_srgb:
            return 1
        default:
            return 4
        }
    }

    nonisolated private static func convertToBGRA32(_ pixels: [UInt8], width: Int, height: Int, srcBPP: Int, srcPixelFormat: MTLPixelFormat) -> [UInt8] {
        guard width > 0, height > 0 else { return [] }
        var out = [UInt8](repeating: 0, count: width * height * 4)
        let total = width * height
        if srcBPP == 4 {
            memcpy(&out, pixels, min(pixels.count, total * 4))
            return out
        }
        if srcBPP == 2 {
            let src = pixels.withUnsafeBytes { $0.bindMemory(to: UInt16.self).baseAddress! }
            let dst = out.withUnsafeMutableBytes { $0.bindMemory(to: UInt32.self).baseAddress! }
            for i in 0..<total {
                let p = src[i]
                // BGRA32 in little-endian uint32: byte0=B, byte1=G, byte2=R, byte3=A
                if srcPixelFormat == .b5g6r5Unorm {
                    // RGB565: R[15:11] G[10:5] B[4:0] → BGRA32 B@0 G@1 R@2 A@3
                    let b5 = UInt32(p & 0x1F) * 255 / 31
                    let g6 = UInt32((p >> 5) & 0x3F) * 255 / 63
                    let r5 = UInt32((p >> 11) & 0x1F) * 255 / 31
                    dst[i] = b5 | (g6 << 8) | (r5 << 16) | 0xFF000000
                } else if srcPixelFormat == .a1bgr5Unorm {
                    // A1BGR5: A[15] B[14:10] G[9:5] R[4:0] → BGRA32 B@0 G@1 R@2 A@3
                    let b5 = UInt32((p >> 10) & 0x1F) * 255 / 31
                    let g5 = UInt32((p >> 5) & 0x1F) * 255 / 31
                    let r5 = UInt32(p & 0x1F) * 255 / 31
                    dst[i] = b5 | (g5 << 8) | (r5 << 16) | (((p >> 15) & 0x1) != 0 ? 0xFF000000 : 0)
                } else {
                    // BGR5A1: B[15:11] G[10:6] R[5:1] A[0] → BGRA32 B@0 G@1 R@2 A@3
                    let b5 = UInt32((p >> 11) & 0x1F) * 255 / 31
                    let g5 = UInt32((p >> 6) & 0x1F) * 255 / 31
                    let r5 = UInt32((p >> 1) & 0x1F) * 255 / 31
                    dst[i] = b5 | (g5 << 8) | (r5 << 16) | ((p & 0x1) != 0 ? 0xFF000000 : 0)
                }
            }
        } else if srcBPP == 1 {
            let src = pixels.withUnsafeBytes { $0.bindMemory(to: UInt8.self).baseAddress! }
            let dst = out.withUnsafeMutableBytes { $0.bindMemory(to: UInt32.self).baseAddress! }
            for i in 0..<total {
                let v = UInt32(src[i])
                dst[i] = v | (v << 8) | (v << 16) | 0xFF000000
            }
        }
        return out
    }

    /// Capture the current frame into a pool-allocated IOSurface-backed
    /// `CVPixelBuffer` and append it to the active recording (user-initiated
    /// record or rolling buffer). Shared by the built-in-shader path and the
    /// slang-shader path so that slang presets also produce a captured video
    /// stream.
    ///
    /// Architecture (zero-copy):
    /// 1. Pull an IOSurface-backed `CVPixelBuffer` from the recording
    ///    session's `CVPixelBufferPool` (sized to `captureSize`/`streamingSize`).
    /// 2. Bind its IOSurface to a Metal texture via `CVMetalTextureCache` so
    ///    the GPU can write into it.
    /// 3. GPU: blit (for `.bgra8Unorm` sources like the drawable) OR render
    ///    through `fragmentPassthrough` (for non-BGRA core frame formats).
    ///    For shader-on recordings: blit only the centered game sub-rect to
    ///    strip the alpha=0 pillarbox/letterbox bars the encoder can't handle.
    /// 4. On command-buffer completion, hand the same `CVPixelBuffer` to
    ///    `StreamRecordingService.appendVideoFrame` on the recording queue.
    ///
    /// What no longer happens per frame (compared to the previous pipeline):
    /// - `getBytes` GPU→CPU readback (was the single biggest stall source).
    /// - `[UInt8]` allocation(s) for raw pixel buffers.
    /// - `convertToBGRA32` format-conversion allocations.
    /// - `resizeBGRA32` / `vImageScale` CPU-side DAR padding.
    /// - `makePixelBuffer` / `CVPixelBufferCreate` per frame.
    /// - `DispatchQueue.main.async` hop to call `appendVideoFrame`.
    private func performFrameCapture(
        commandBuffer: MTLCommandBuffer,
        device: MTLDevice,
        drawableTexture: MTLTexture,
        frameTex: MTLTexture
    ) {
        let isRecording = StreamRecordingService.shared.isRecording
        // Diagnostic: log entry once per ~1s of capture (throttled by
        // recordingFrameCount which is reset on session start). Without this
        // we can't tell whether `performFrameCapture` is being called at all
        // when streaming shows connected-but-no-frames-arriving symptoms.
        if recordingFrameCount % 60 == 0 {
            let mode = StreamRecordingService.shared.mode
            LoggerService.info(category: "Recording",
                "performFrameCapture frame#\(recordingFrameCount) isRecording=\(isRecording) mode=\(mode.rawValue) src=\(StreamRecordingService.shared.recordWithShaders ? "drawable" : "core")")
        }
        // Streaming uses the in-process HaishinKit pipeline (VideoToolbox encoder),
        // so the GPU contention with the renderer that did force the old ffmpeg
        // subprocess to bypass shaders is gone. Honor `recordWithShaders` like
        // local recording: true = stream the post-shader drawable, false = stream
        // the raw core frame. VideoToolbox scales the captured pool buffer up to
        // the StreamResolution (720p / 1080p / …) during encode via
        // `VideoCodecSettings.scalingMode = .letterbox`.
        let isStreaming = isRecording && StreamRecordingService.shared.mode != .localFile
        let useDisplayRes: Bool
        if isStreaming {
            useDisplayRes = StreamRecordingService.shared.recordWithShaders
        } else {
            useDisplayRes = isRecording ? StreamRecordingService.shared.recordWithShaders : RollingVideoBufferService.shared.recordDisplayResolution
        }
        let srcTex = useDisplayRes ? drawableTexture : frameTex
        // Absolute-scale slang chains own the full-drawable layout (bezel
        // presets): the whole drawable is the game image, so keep it whole.
        // Cropping it would cut bezel art out of the encoded frame.
        let cropRect: MTLRegion?
        if useDisplayRes, !SlangCompilerService.shared.finalPassIsAbsolute {
            cropRect = Self.computeCenteredGameSubRect(
                drawable: srcTex,
                frameTex: frameTex,
                isRotated: runner.currentFrameRotation == 1 || runner.currentFrameRotation == 3,
                coreAspect: Double(XPCBridgeAdapter.shared.aspectRatio()),
                systemID: runner.rom?.systemID
            )
        } else {
            cropRect = nil
        }

        // Pull a pooled IOSurface-backed BGRA buffer that the encoder will
        // consume. If the session was torn down between the early "need frame
        // capture" gate and this call (rare: chunk rotation during record),
        // or the pool is at capacity (encoder backpressure), drop the frame.
        guard let pixelBuffer = StreamRecordingService.shared.acquireFramePixelBuffer() else {
            #if LOG_DEBUG
            LoggerService.debug(category: "Recording", "performFrameCapture: acquireFramePixelBuffer returned nil — session not ready or pool exhausted; frame dropped")
            #endif
            return
        }

        // Bind the IOSurface-backed CVPixelBuffer to a Metal texture via the
        // per-coordinator CoreVideo texture cache. The cache is created lazily
        // on first use and rebuilt when the MTLDevice changes.
        if recordingTextureCache == nil {
            var cache: CVMetalTextureCache?
            CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
            recordingTextureCache = cache
        }
        guard let cache = recordingTextureCache else {
            #if LOG_DEBUG
            LoggerService.debug(category: "Recording", "performFrameCapture: CVMetalTextureCacheCreate failed; frame dropped")
            #endif
            return
        }

        let poolW = CVPixelBufferGetWidth(pixelBuffer)
        let poolH = CVPixelBufferGetHeight(pixelBuffer)
        // The pool is sized to `videoSize` (== captureSize / streamingSize).
        // For streaming the pool may be larger than the source (e.g. 1280×720
        // pool with 256×224 NES frame) — the render-convert path scales the
        // source UVs [0,1] to fill the destination, so expand-only mismatches
        // are routine. The render path also handles shrink mismatches
        // (drawable larger than pool, e.g. 1802×1472 source → 1920×1080 pool),
        // which are the common case when streaming on a HiDPI display.
        //
        // Bail only for LOCAL recording when the source exceeds the pool
        // (sized mismatch signals a chunk rotation that should swap to a new
        // AVAssetWriter session). Streaming never bails on size — the
        // render-convert path scales in both directions.
        let recW = cropRect?.size.width ?? srcTex.width
        let recH = cropRect?.size.height ?? srcTex.height
        if !isStreaming, !(recW <= poolW && recH <= poolH) {
            // The frame doesn't match the active session's dimensions —
            // signal the rolling buffer / recorder to rotate (next frame will
            // go to a freshly-sized session). Drop this frame rather than
            // appending to encoder with wrong dimensions.
            LoggerService.info(category: "Recording", "performFrameCapture: dim mismatch (src=\(recW)x\(recH) pool=\(poolW)x\(poolH)); rotating chunk / dropping frame")
            if RollingVideoBufferService.shared.isEnabled, isRecording {
                DispatchQueue.main.async {
                    RollingVideoBufferService.shared.ensureRecordingMatches(width: recW, height: recH)
                }
            }
            return
        }

        // Wrap the IOSurface into a Metal texture. The cache performs this
        // at zero cost (no GPU upload, no allocation — it just binds the
        // pre-existing IOSurface storage). Pool-backed buffers are BGRA so
        // the texture's pixel format is always `.bgra8Unorm`.
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            MTLPixelFormat.bgra8Unorm,
            poolW, poolH,
            0,
            &cvTexture
        )
        guard status == kCVReturnSuccess, let cvTex = cvTexture,
              let destTex = CVMetalTextureGetTexture(cvTex) else {
            #if LOG_DEBUG
            LoggerService.debug(category: "Recording", "performFrameCapture: CVMetalTextureCacheCreateTextureFromImage failed status=\(status); frame dropped")
            #endif
            return
        }

        // GPU encode: blit if source is already `.bgra8Unorm` AND we're not
        // streaming (where the source pool may not exactly match the source
        // frame dimensions — blit can't scale but the render-convert path
        // can via the [0,1] UV quad → fullscreen triangle strip). Otherwise
        // render-convert through `fragmentPassthrough` (handles pixel-format
        // conversion AND any size mismatch by scaling source UVs to fill
        // the destination quad).
        let useRenderPath = isStreaming
            || (srcTex.pixelFormat != .bgra8Unorm && srcTex.pixelFormat != .bgra8Unorm_srgb)
        if useRenderPath {
            // Render-convert path. Build (or reuse) a passthrough pipeline
            // whose color-attachment pixel format matches the pool texture.
            if recordingPassthroughPipeline == nil {
                recordingPassthroughPipeline = makeRecordingPassthroughPipeline(device: device)
            }
            guard let pipeline = recordingPassthroughPipeline,
                  let rpd = makeRecordingRenderPassDescriptor(destination: destTex) else {
                return
            }
            guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else { return }
            enc.setRenderPipelineState(pipeline)
            enc.setFragmentTexture(srcTex, index: 0)
            // Fullscreen triangle strip — vertexPassthrough already covers
            // the [-1,1] x [-1,1] quad with UVs [0,1] x [0,1]. Samples the
            // entire source and writes it into the entire destination, so
            // any source/dest size ratio is multiplicative-scaled by the
            // hardware's texture sampler. `cropRect` is NOT applied here for
            // streaming — letterboxing is handled later by
            // `VideoCodecSettings.scalingMode = .letterbox` during encode.
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            enc.endEncoding()
        } else {
            guard let blit = commandBuffer.makeBlitCommandEncoder() else { return }
            if let crop = cropRect {
                blit.copy(
                    from: srcTex,
                    sourceSlice: 0, sourceLevel: 0,
                    sourceOrigin: crop.origin,
                    sourceSize: crop.size,
                    to: destTex,
                    destinationSlice: 0, destinationLevel: 0,
                    destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
                )
            } else {
                blit.copy(from: srcTex, to: destTex)
            }
            blit.endEncoding()
        }

        // Stash references for the completion handler. The cache holds the
        // CVMetalTexture — keep it alive until the GPU finishes by stashing a
        // retained ref. Pixel buffer is unretained here because
        // `acquireFramePixelBuffer` returns a +1 reference that the closure
        // will balance with CVPixelBufferRelease at scope exit (the encoder
        // retains it as needed during append).
        let capturePTS = CMTime(seconds: max(0, CACurrentMediaTime() - recordingStartTime - StreamRecordingService.shared.currentRewindPtsOffset), preferredTimescale: 600)
        // Snapshot the rewind-scrub state at CAPTURE time. The
        // commandBuffer completion handler fires async (after GPU work, often
        // 16ms or more later). If we read `isRewindPaused` at append-time
        // instead, frames captured DURING rewind would get appended AFTER
        // rewind ends — inflating the post-rewind chunk with scrub frames
        // and breaking seamless rotation #30.
        let wasScrubFrame = StreamRecordingService.shared.isRewindPausedSnapshot
        // The CVMetalTexture binding and pixel buffer are retained across the
        // GPU submit/release cycle by passing them as Unmanaged handles to
        // the completion handler, which consumes them with takeRetainedValue.
        let cvTextureHandle = UInt(bitPattern: Unmanaged.passRetained(cvTex).toOpaque())
        let pixelBufferHandle = UInt(bitPattern: Unmanaged.passRetained(pixelBuffer).toOpaque())
        let needsRollingChunkCheck = RollingVideoBufferService.shared.isEnabled && isRecording
        // Resolved outside the completion handler so the @Sendable closure does
        // not touch the main-actor-isolated `shared` accessor.
        let recordingService = StreamRecordingService.shared
        commandBuffer.addCompletedHandler { _ in
            // Release the cache-binding CVMetalTexture — the GPU is done with
            // the Metal texture by the time the completion handler fires, so
            // the binding can return to the cache for the next frame. The
            // underlying IOSurface is still alive via `pb`.
            _ = Unmanaged<CVMetalTexture>.fromOpaque(UnsafeMutableRawPointer(bitPattern: cvTextureHandle)!).takeRetainedValue()
            let pb = Unmanaged<CVPixelBuffer>.fromOpaque(UnsafeMutableRawPointer(bitPattern: pixelBufferHandle)!).takeRetainedValue()
            recordingService.runOnRecordingQueue {
                if needsRollingChunkCheck {
                    DispatchQueue.main.async {
                        RollingVideoBufferService.shared.ensureRecordingMatches(width: poolW, height: poolH)
                    }
                }
                if !wasScrubFrame {
                    recordingService.appendVideoFrame(pb, at: capturePTS)
                } else {
                    // Captured during rewind — drop the buffer; do not
                    // append to any chunk. Even if the GPU completion fires
                    // AFTER the rewind ends, this frame must stay out.
                    // CVPixelBuffer is auto-managed in Swift, so just
                    // letting `pb` go out of scope releases the reference.
                }
            }
        }
    }

    /// Render-pipeline descriptor for the render-convert path: loads/stores
    /// the destination texture as the color attachment, no depth/stencil.
    private func makeRecordingRenderPassDescriptor(destination: MTLTexture) -> MTLRenderPassDescriptor? {
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = destination
        rpd.colorAttachments[0].loadAction = .dontCare
        rpd.colorAttachments[0].storeAction = .store
        return rpd
    }

    /// Build (once per coordinator) the Metal pipeline used to render-convert
    /// non-BGRA source frames into the pool's BGRA destination texture.
    /// Reuses the shader library's `vertexPassthrough` + `fragmentPassthrough`
    /// functions. The destination pixel format matches the pool's
    /// `.bgra8Unorm`.
    private func makeRecordingPassthroughPipeline(device: MTLDevice) -> MTLRenderPipelineState? {
        guard let library = loadShaderLibrary(device: device),
              let vertexFunction = library.makeFunction(name: "vertexPassthrough"),
              let fragmentFunction = library.makeFunction(name: "fragmentPassthrough") else {
            LoggerService.error(category: "Recording", "Failed to load passthrough shader for recording conversion")
            return nil
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.vertexFunction = vertexFunction
        desc.fragmentFunction = fragmentFunction
        do {
            return try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            LoggerService.error(category: "Recording", "Failed to build recording passthrough pipeline: \(error)")
            return nil
        }
    }


    /// Compute the centered sub-rect of `drawable` that contains the rendered
    /// game, mirroring the viewport letterboxing logic from the built-in
    /// shader path (`draw(in:)`) so the recorder can crop the black bars out
    /// of the captured frame. Returns a `MTLRegion` in pixel coordinates.
    static func computeCenteredGameSubRect(
        drawable: MTLTexture,
        frameTex: MTLTexture,
        isRotated: Bool,
        coreAspect: Double,
        systemID: String?
    ) -> MTLRegion {
        let viewWidth = CGFloat(drawable.width)
        let viewHeight = CGFloat(drawable.height)
        let frameW = CGFloat(frameTex.width)
        let frameH = CGFloat(frameTex.height)
        var targetAspect: CGFloat
        if coreAspect > 0.0 {
            targetAspect = isRotated ? (1.0 / CGFloat(coreAspect)) : CGFloat(coreAspect)
        } else if let systemID = systemID, let info = SystemDatabase.system(forID: systemID) {
            targetAspect = isRotated ? (1.0 / info.displayAspectRatio) : info.displayAspectRatio
        } else {
            targetAspect = isRotated ? (frameH / frameW) : (frameW / frameH)
        }
        // Mirror the renderer's safety clamp: if the chosen aspect ratio is
        // wider than 16:10, cap it to 16:10 (see the FIXME-comment block in
        // `draw(in:)`).
        if let sid = systemID,
           SystemDatabase.system(forID: sid) != nil,
           targetAspect > 1.7 {
            targetAspect = 1.6
        }
        var drawWidth = viewWidth
        var drawHeight = viewWidth / targetAspect
        if drawHeight > viewHeight {
            drawHeight = viewHeight
            drawWidth = viewHeight * targetAspect
        }
        let x = ((viewWidth - drawWidth) / 2.0).rounded(.toNearestOrEven)
        let y = ((viewHeight - drawHeight) / 2.0).rounded(.toNearestOrEven)
        let w = drawWidth.rounded(.toNearestOrEven)
        let h = drawHeight.rounded(.toNearestOrEven)
        return MTLRegion(
            origin: MTLOrigin(x: max(0, Int(x)), y: max(0, Int(y)), z: 0),
            size: MTLSize(width: max(1, Int(w)), height: max(1, Int(h)), depth: 1)
        )
    }

    // Load the shader library containing all shaders
    private func loadShaderLibrary(device: MTLDevice) -> MTLLibrary? {
        // Try to load pre-compiled metallib from bundle
        if let url = Bundle.main.url(forResource: "default", withExtension: "metallib") {
            LoggerService.info(category: "Shaders", "Found metallib at: \(url)")
            do {
                let library = try device.makeLibrary(URL: url)
                return library
            } catch {
                LoggerService.error(category: "Shaders", "Failed to load metallib: \(error)")
            }
        }

        // Fallback: compile all_shaders.metal from bundle resources
        if let bundlePath = Bundle.main.resourcePath {
            let shadersPath = (bundlePath as NSString).appendingPathComponent("all_shaders.metal")
            if let source = try? String(contentsOfFile: shadersPath, encoding: .utf8) {
                do {
                    let library = try device.makeLibrary(source: source, options: nil)
                    LoggerService.info(category: "Shaders", "Compiled all_shaders.metal with functions: \(library.functionNames.joined(separator: ", "))")
                    return library
                } catch {
                    #if LOG_DEBUG
                    LoggerService.debug(category: "Shaders", "Failed to compile all_shaders.metal: \(error)")
                    #endif
                }
            }

            // Try individual shader files as last resort
            let shaderFiles = ["CRTFilter", "CRTTest", "LCDGrid", "VibrantLCD", "DotMatrixLCD", "EdgeSmooth", "Composite", "Passthrough", "8bGameBoyColor"]
            for file in shaderFiles {
                let filePath = (bundlePath as NSString).appendingPathComponent("\(file).metal")
                if let source = try? String(contentsOfFile: filePath, encoding: .utf8) {
                    do {
                        let library = try device.makeLibrary(source: source, options: nil)
                        LoggerService.info(category: "Shaders", "Compiled \(file).metal with functions: \(library.functionNames.joined(separator: ", "))")
                        return library
                    } catch {
                        #if LOG_DEBUG
                        LoggerService.debug(category: "Shaders", "Failed to compile \(file).metal: \(error)")
                        #endif
                    }
                }
            }
        }

        return nil
    }

    // MARK: - Slang drawable alpha fix-up

    /// Force the drawable's alpha channel to 1.0 after a slang render pass.
    ///
    /// librashader's Metal filter chain opens each render pass with a
    /// `MTLLoadAction::Clear` whose `clearColor` has alpha=0, and the slang
    /// fragment programs do not write to the alpha channel. Combined, that
    /// produces a drawable whose RGB holds the shader's intended output but
    /// whose alpha is 0 everywhere. With the window's transparent clearColor
    /// and the macOS window compositor's behavior, a fully transparent
    /// surface is dropped (visible as a black/dim window on the desktop and
    /// as `(0, 0, 0, 0)` pixels in a drawn-frame screenshot).
    ///
    /// We fix this by running one render encoder that uses `loadAction:.load`
    /// (preserves the slang-written RGB), binds a small fragment program
    /// (`fragmentForceAlpha`) that samples the drawable and writes back
    /// `vec4(rgb, 1.0)`. The drawable is sampled via a fresh texture view so
    /// the same texture can be both the color attachment and a sampled input.
    ///
    /// This pass runs unconditionally for any slang render. It costs one
    /// fullscreen draw with a tiny fragment program per frame; negligible
    /// for any slang chain that already does multiple passes internally.
    /// Bilinearly letterboxes a source-sized slang chain output into the
    /// drawable, forcing alpha to 1 in the same pass. Replaces the alpha
    /// fixup that the slang path normally runs after rendering directly
    /// into the drawable — when the chain's output lives in a source-sized
    /// offscreen texture, we need both an upscale and the alpha fixup, so
    /// we do them together.
    ///
    /// Uses the descriptor's original `loadAction = .clear` so the drawable
    /// is wiped to the view's transparent clear color outside the letterbox
    /// area (the bezel / window background shows through). The fragment
    /// shader overwrites alpha to 1 inside the letterbox so the window
    /// compositor doesn't drop the surface.
    private func blitSlangOutputToDrawable(device: MTLDevice,
                                           commandBuffer: MTLCommandBuffer,
                                           drawable: CAMetalDrawable,
                                           descriptor: MTLRenderPassDescriptor,
                                           sourceTexture: MTLTexture,
                                           drawableSize: CGSize,
                                           targetAspect: CGFloat) {
        guard let pipeline = slangLetterboxBlitPipeline(
            device: device,
            drawableFormat: drawable.texture.pixelFormat
        ) else {
            return
        }

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return
        }
        encoder.label = "slangSourceSizedBlit"
        encoder.setRenderPipelineState(pipeline)

        // Letterbox rect for the source-sized chain output, mirroring
        // `computeViewport` so the visible game area lines up with the
        // non-PassFeedback slang path.
        let viewport = computeViewport(targetAspect: targetAspect, viewSize: drawableSize)
        encoder.setViewport(viewport)

        guard let sourceView = sourceTexture.makeTextureView(
            pixelFormat: sourceTexture.pixelFormat
        ) else {
            encoder.endEncoding()
            return
        }
        encoder.setFragmentTexture(sourceView, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
    }

    private func forceAlphaOntoDrawable(device: MTLDevice,
                                       commandBuffer: MTLCommandBuffer,
                                       drawable: CAMetalDrawable,
                                       descriptor: MTLRenderPassDescriptor) {
        guard let pipeline = forceAlphaPipeline(device: device) else { return }
        // Capture the descriptor's loadAction/clearColor and restore them on
        // exit so the next non-slang frame (which reuses this descriptor via
        // getPipelineState path) keeps its alpha=0 transparent clear.
        let originalLoadAction = descriptor.colorAttachments[0].loadAction
        let originalClearColor = descriptor.colorAttachments[0].clearColor
        let originalStoreAction = descriptor.colorAttachments[0].storeAction
        descriptor.colorAttachments[0].loadAction = .load
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        descriptor.colorAttachments[0].storeAction = .store
        defer {
            descriptor.colorAttachments[0].loadAction = originalLoadAction
            descriptor.colorAttachments[0].clearColor = originalClearColor
            descriptor.colorAttachments[0].storeAction = originalStoreAction
        }
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return
        }
        encoder.label = "forceAlphaFixup"
        encoder.setRenderPipelineState(pipeline)
        guard let drawableView = drawable.texture.makeTextureView(
            pixelFormat: drawable.texture.pixelFormat
        ) else {
            encoder.endEncoding()
            return
        }
        encoder.setFragmentTexture(drawableView, index: 0)
        encoder.setViewport(MTLViewport(
            originX: 0, originY: 0,
            width: Double(drawable.texture.width),
            height: Double(drawable.texture.height),
            znear: 0, zfar: 1
        ))
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
    }

    /// Lazily-builds and caches the `fragmentForceAlpha` render pipeline.
    /// The pipeline is keyed by pixel format so a window resize that changes
    /// the drawable format produces a fresh pipeline on the next call.
    private func forceAlphaPipeline(device: MTLDevice) -> MTLRenderPipelineState? {
        if let cached = forceAlphaPipelineCache { return cached }
        guard let library = loadShaderLibrary(device: device),
              let vertexFunction = library.makeFunction(name: "vertexPassthrough"),
              let fragmentFunction = library.makeFunction(name: "fragmentForceAlpha") else {
            return nil
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.vertexFunction = vertexFunction
        desc.fragmentFunction = fragmentFunction
        do {
            let pipeline = try device.makeRenderPipelineState(descriptor: desc)
            forceAlphaPipelineCache = pipeline
            return pipeline
        } catch {
            return nil
        }
    }

    /// Lazily-allocates a texture sized to match the slang chain's declared
    /// `OutputSize` (input dimensions times the chain's source-scale factors;
    /// see `SlangPreset.sourceSizedIntermediateScale`).
    ///
    /// Cached and reused as long as `(width, height, format)` stays the
    /// same. Recreated lazily on size/format change. Returns nil if the
    /// device cannot allocate the texture.
    private func ensureSlangSourceSizedTexture(width: Int,
                                               height: Int,
                                               format: MTLPixelFormat,
                                               device: MTLDevice) -> MTLTexture? {
        if let tex = slangSourceSizedTexture,
           slangSourceSizedTextureWidth == width,
           slangSourceSizedTextureHeight == height,
           slangSourceSizedTextureFormat == format {
            return tex
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = .private
        guard let tex = device.makeTexture(descriptor: descriptor) else {
            return nil
        }
        slangSourceSizedTexture = tex
        slangSourceSizedTextureWidth = width
        slangSourceSizedTextureHeight = height
        slangSourceSizedTextureFormat = format
        return tex
    }

    /// Lazily-builds and caches the letterbox blit pipeline for the slang
    /// PassFeedback workaround. Keyed by drawable pixel format so a window
    /// format change produces a fresh pipeline on the next call.
    private func slangLetterboxBlitPipeline(device: MTLDevice,
                                            drawableFormat: MTLPixelFormat) -> MTLRenderPipelineState? {
        if let cached = slangLetterboxBlitPipelines[drawableFormat] { return cached }
        guard let library = loadShaderLibrary(device: device),
              let vertexFunction = library.makeFunction(name: "vertexPassthrough"),
              let fragmentFunction = library.makeFunction(name: "fragmentLetterboxBlit") else {
            return nil
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.colorAttachments[0].pixelFormat = drawableFormat
        desc.vertexFunction = vertexFunction
        desc.fragmentFunction = fragmentFunction
        do {
            let pipeline = try device.makeRenderPipelineState(descriptor: desc)
            slangLetterboxBlitPipelines[drawableFormat] = pipeline
            return pipeline
        } catch {
            return nil
        }
    }
}
