import Foundation

// MARK: - Shader Type Classification

enum ShaderType: String, Codable, CaseIterable {
    case crt            // CRT monitor simulation
    case lcd            // LCD grid for handhelds
    case smoothing      // Edge-directed upscaling (xBRZ, etc.)
    case composite      // Composite/VHS blur
    case text           // ASCII / glyph rendering
    case custom         // User-defined or other
    
    var displayName: String {
        switch self {
        case .crt:      return LocalizationManager.shared.localized("shader.type.crt")
        case .lcd:      return LocalizationManager.shared.localized("shader.type.lcd")
        case .smoothing: return LocalizationManager.shared.localized("shader.type.smoothing")
        case .composite: return LocalizationManager.shared.localized("shader.type.composite")
        case .text:     return LocalizationManager.shared.localized("shader.type.text")
        case .custom:   return LocalizationManager.shared.localized("shader.type.custom")
        }
    }
}

// MARK: - Scale Type for Multi-Pass Shaders

enum ShaderScaleType: String, Codable {
    case source      // Scale relative to source texture
    case viewport    // Scale relative to viewport/output
    case absolute    // Fixed pixel dimensions
    
    var slangleName: String {
        switch self {
        case .source:   return "source"
        case .viewport: return "viewport"
        case .absolute: return "absolute"
        }
    }
}

// MARK: - Filter Type for Pass Interpolation

enum ShaderFilter: String, Codable {
    case nearest       // Nearest neighbor (pixelated)
    case linear        // Bilinear interpolation (smooth)
    case mipmap        // Mipmapped sampling
    
    var slangleName: String {
        switch self {
        case .nearest: return "nearest"
        case .linear:  return "linear"
        case .mipmap:  return "mipmap"
        }
    }
}

// MARK: - Shader Uniform Definition

enum ShaderUniformType: String, Codable {
  case slider
  case toggle
  case dropdown
}

enum ShaderUniformStepMode: String, Codable {
  case linear
  case integerAboveOne
}

struct ShaderUniformOption: Codable, Hashable {
  var value: Float
  var label: String

  var displayLabel: String {
    let key = "shader.option.\(label.lowercased().replacingOccurrences(of: " ", with: "_"))"
    let translated = LocalizationManager.shared.localized(key)
    return translated == key ? label : translated
  }
}

struct ShaderUniform: Codable, Hashable, Identifiable {
  var id: String { name }
  var name: String
  var defaultValue: Float?
  var minValue: Float
  var maxValue: Float
  var step: Float = 0.01
  var displayName: String?
  var description: String?
  /// Optional group/category for the parameter (e.g. "Beam", "Geometry") used to group
  /// slang shader parameters. Nil for built-in Metal shaders.
  var category: String?
  var type: ShaderUniformType = .slider
  var options: [ShaderUniformOption]? = nil
  /// True when the parameter is declared in the preset chain (via `#pragma parameter`
  /// in an `#include`d inc file) but no compiled pass actually references it (i.e. the
  /// parameter name does not appear as `global.<name>` after textual `#include`
  /// expansion of all the chain's pass sources). Such parameters cannot affect the
  /// chain's output regardless of the value `set_param` writes — the compiled uniform
  /// block has no binding for them. Surfacing this in the UI as a disabled slider
  /// avoids the false impression of non-functional controls.
  var disabled: Bool = false
  /// Optional non-linear step behavior. `integerAboveOne` keeps one decimal place
  /// below 1.0 and whole numbers at and above 1.0.
  var stepMode: ShaderUniformStepMode? = nil

  var displayLabel: String {
    if let displayName = displayName {
      let key = "shader.param.\(displayName.lowercased().replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "'", with: ""))"
      let translated = LocalizationManager.shared.localized(key)
      // If no translation exists, fall back to the (already cleaned) display name rather
      // than showing the mangled localization key.
      if translated != key {
        return translated
      }
      return displayName
    }
    return name.replacingOccurrences(of: "_", with: " ").capitalized
  }
}

// MARK: - Single Shader Pass Definition

struct ShaderPass: Codable, Hashable {
    var shaderFile: String        // Path to .metal or .slang file
    var filter: ShaderFilter
    var wrapMode: String          // "clampToEdge", "repeat", etc.
    
    // Scale configuration
    var scaleX: Float
    var scaleY: Float
    var scaleTypeX: ShaderScaleType
    var scaleTypeY: ShaderScaleType
    
    // Pass-specific uniforms
    var uniforms: [ShaderUniform]
    
    init(shaderFile: String,
         filter: ShaderFilter = .linear,
         wrapMode: String = "clampToEdge",
         scaleX: Float = 1.0,
         scaleY: Float = 1.0,
         scaleTypeX: ShaderScaleType = .source,
         scaleTypeY: ShaderScaleType = .source,
         uniforms: [ShaderUniform] = []) {
        self.shaderFile = shaderFile
        self.filter = filter
        self.wrapMode = wrapMode
        self.scaleX = scaleX
        self.scaleY = scaleY
        self.scaleTypeX = scaleTypeX
        self.scaleTypeY = scaleTypeY
        self.uniforms = uniforms
    }
}

// MARK: - Shader Preset (Complete Shader Configuration)

struct ShaderPreset: Codable, Hashable, Identifiable {
    var id: String                              // Unique identifier
    var name: String                            // Display name
    var shaderType: ShaderType                  // Category
    var isBuiltin: Bool                         // true = bundled .metal, false = external .slangp
    var path: URL?                              // Path to preset file (for .slangp)
    var passes: [ShaderPass]                    // Rendering passes
    var globalUniforms: [ShaderUniform]         // User-tweakable parameters
    var description: String?                    // Optional description
    var recommendedSystems: [String]            // e.g., ["nes", "snes", "genesis"]
    var thumbnailSystemName: String?            // Preview image hint
    
    var localizedDescription: String {
        guard description != nil else { return "" }
        let key = "shader.desc.\(id)"
        let localized = LocalizationManager.shared.localized(key)
        return localized == key ? (description ?? "") : localized
    }
    
    init(id: String,
         name: String,
         shaderType: ShaderType,
         isBuiltin: Bool = true,
         path: URL? = nil,
         passes: [ShaderPass] = [],
         globalUniforms: [ShaderUniform] = [],
         description: String? = nil,
         recommendedSystems: [String] = [],
         thumbnailSystemName: String? = nil) {
        self.id = id
        self.name = name
        self.shaderType = shaderType
        self.isBuiltin = isBuiltin
        self.path = path
        self.passes = passes
        self.globalUniforms = globalUniforms
        self.description = description
        self.recommendedSystems = recommendedSystems
        self.thumbnailSystemName = thumbnailSystemName
    }
}

// MARK: - Built-in Shader Preset Factory

extension ShaderPreset {
    // Shared slider set for the crt-shader port. The four built-in presets
    // differ only in these defaults, matching crt-shader's PRESETS table.
    private static func crtShaderUniforms(
        spread: Float = 0.64,
        bleed: Float = 0.48,
        gamma: Float = 2.2,
        beam: Float = 0.24,
        bloom: Float = 0.16,
        glow: Float = 0.10,
        focus: Float = 0.08,
        mask: Float = 0.10,
        exposure: Float = 1.12,
        outputGamma: Float = 0.0,
        cameraBlur: Float = 0.0,
        blackLevel: Float = 0.0,
        redGain: Float = 1.0,
        greenGain: Float = 1.0,
        blueGain: Float = 1.0,
        maskPitch: Float = 0.0,
        maskPhase: Float = 0.0,
        slot: Float = 0.0,
        slotPhase: Float = 0.0,
        maskSlant: Float = 0.0,
        beamTilt: Float = 0.0,
        maskWarp: Float = 0.0,
        rg: Float = 0.0,
        rb: Float = 0.0,
        gr: Float = 0.0,
        gb: Float = 0.0,
        br: Float = 0.0,
        bg: Float = 0.0
    ) -> [ShaderUniform] {
        [
            ShaderUniform(name: "spread", defaultValue: spread, minValue: 0.15, maxValue: 1.6, displayName: "Horizontal Spread"),
            ShaderUniform(name: "bleed", defaultValue: bleed, minValue: 0.0, maxValue: 2.0, displayName: "Extra Color Spread"),
            ShaderUniform(name: "gamma", defaultValue: gamma, minValue: 1.0, maxValue: 2.6, step: 0.05, displayName: "Blend Gamma"),
            ShaderUniform(name: "beam", defaultValue: beam, minValue: 0.1, maxValue: 0.65, displayName: "Beam Width"),
            ShaderUniform(name: "bloom", defaultValue: bloom, minValue: 0.0, maxValue: 0.35, displayName: "Bright-area Expansion"),
            ShaderUniform(name: "glow", defaultValue: glow, minValue: 0.0, maxValue: 0.4, displayName: "Light Diffusion"),
            ShaderUniform(name: "focus", defaultValue: focus, minValue: 0.0, maxValue: 0.4, displayName: "Photo Softness"),
            ShaderUniform(name: "mask", defaultValue: mask, minValue: 0.0, maxValue: 0.65, displayName: "Phosphor Texture"),
            ShaderUniform(name: "exposure", defaultValue: exposure, minValue: 0.6, maxValue: 1.8, displayName: "Exposure"),
            ShaderUniform(name: "outputGamma", defaultValue: outputGamma, minValue: 0.0, maxValue: 3.4, displayName: "Output Gamma (0 = Linked)"),
            ShaderUniform(name: "cameraBlur", defaultValue: cameraBlur, minValue: 0.0, maxValue: 0.2, step: 0.001, displayName: "Camera Blur"),
            ShaderUniform(name: "blackLevel", defaultValue: blackLevel, minValue: 0.0, maxValue: 0.08, step: 0.001, displayName: "Black Level"),
            ShaderUniform(name: "redGain", defaultValue: redGain, minValue: 0.4, maxValue: 2.5, displayName: "Red Response"),
            ShaderUniform(name: "greenGain", defaultValue: greenGain, minValue: 0.4, maxValue: 2.5, displayName: "Green Response"),
            ShaderUniform(name: "blueGain", defaultValue: blueGain, minValue: 0.4, maxValue: 2.5, displayName: "Blue Response"),
            ShaderUniform(name: "maskPitch", defaultValue: maskPitch, minValue: 0.0, maxValue: 1.0, step: 0.001, displayName: "Triad Pitch (0 = Legacy)"),
            ShaderUniform(name: "maskPhase", defaultValue: maskPhase, minValue: -3.0, maxValue: 3.0, displayName: "RGB Phase"),
            ShaderUniform(name: "slot", defaultValue: slot, minValue: 0.0, maxValue: 0.98, displayName: "Phosphor Gaps"),
            ShaderUniform(name: "slotPhase", defaultValue: slotPhase, minValue: -3.0, maxValue: 3.0, displayName: "Gap Phase"),
            ShaderUniform(name: "maskSlant", defaultValue: maskSlant, minValue: -0.1, maxValue: 0.1, step: 0.001, displayName: "Mask Tilt"),
            ShaderUniform(name: "beamTilt", defaultValue: beamTilt, minValue: -0.08, maxValue: 0.08, step: 0.001, displayName: "Beam Tilt"),
            ShaderUniform(name: "maskWarp", defaultValue: maskWarp, minValue: -2.0, maxValue: 2.0, displayName: "Mask Perspective"),
            ShaderUniform(name: "rg", defaultValue: rg, minValue: -0.4, maxValue: 0.4, displayName: "Green to Red"),
            ShaderUniform(name: "rb", defaultValue: rb, minValue: -0.4, maxValue: 0.4, displayName: "Blue to Red"),
            ShaderUniform(name: "gr", defaultValue: gr, minValue: -0.4, maxValue: 0.4, displayName: "Red to Green"),
            ShaderUniform(name: "gb", defaultValue: gb, minValue: -0.4, maxValue: 0.4, displayName: "Blue to Green"),
            ShaderUniform(name: "br", defaultValue: br, minValue: -0.4, maxValue: 0.4, displayName: "Red to Blue"),
            ShaderUniform(name: "bg", defaultValue: bg, minValue: -0.4, maxValue: 0.4, displayName: "Green to Blue"),
        ]
    }

    // All built-in shader presets
    static let builtinPresets: [ShaderPreset] = [
        // CRT Lottes (High Quality)
        ShaderPreset(
            id: "builtin-crt-lottes",
            name: "CRT Lottes",
            shaderType: .crt,
            passes: [
                ShaderPass(
                    shaderFile: "LottesCRT",
                    filter: .linear,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: [
                ShaderUniform(name: "scanlineStrength", defaultValue: 0.5, minValue: 0.0, maxValue: 1.0, displayName: "Scanline Strength"),
                ShaderUniform(name: "maskStrength", defaultValue: 0.4, minValue: 0.0, maxValue: 1.0, displayName: "Mask Strength"),
                ShaderUniform(name: "bloomAmount", defaultValue: 0.15, minValue: 0.0, maxValue: 1.0, displayName: "Bloom Amount"),
                ShaderUniform(name: "curvatureAmount", defaultValue: 0.02, minValue: 0.0, maxValue: 0.1, displayName: "Curvature Amount"),
                ShaderUniform(name: "colorBoost", defaultValue: 1.1, minValue: 0.5, maxValue: 2.0, displayName: "Color Boost"),
            ],
            description: "Advanced CRT simulation by Timothy Lottes. Featuring high-quality scanlines and mask.",
            recommendedSystems: ["nes", "snes", "genesis", "psx", "arcade"]
        ),
        // MorphCRT (Physical CRT Simulation)
        ShaderPreset(
            id: "builtin-morph-crt",
            name: "Morph CRT",
            shaderType: .crt,
            passes: [
                ShaderPass(
                    shaderFile: "MorphCRT",
                    filter: .linear,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: [
                ShaderUniform(name: "useComposite", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, displayName: "Use Composite", category: "Analog Signal", type: .toggle),
                ShaderUniform(name: "compositeAmount", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Composite Amount", category: "Analog Signal"),
                ShaderUniform(name: "subcarrierPhase", defaultValue: 1.19, minValue: 1.15, maxValue: 3.0, displayName: "Subcarrier Pitch", category: "Analog Signal"),
                ShaderUniform(name: "dotCrawl", defaultValue: 0.11, minValue: 0.0, maxValue: 1.0, displayName: "Dot Crawl", category: "Analog Signal"),
                ShaderUniform(name: "blendOnly", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, displayName: "Blend Only", category: "Analog Signal", type: .toggle),
                ShaderUniform(name: "combMode", defaultValue: 4.0, minValue: 0.0, maxValue: 4.0, displayName: "Comb Filter", category: "Analog Signal", type: .dropdown, options: [ShaderUniformOption(value: 0, label: "Off"), ShaderUniformOption(value: 1, label: "Notch"), ShaderUniformOption(value: 2, label: "2-Line"), ShaderUniformOption(value: 3, label: "3-Line"), ShaderUniformOption(value: 4, label: "Adaptive")]),
                ShaderUniform(name: "palMode", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, displayName: "PAL Mode", category: "Analog Signal", type: .toggle),
                ShaderUniform(name: "hanoverBars", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, displayName: "Hanover Bars", category: "Analog Signal"),

                ShaderUniform(name: "rfAmount", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, displayName: "RF Amount", category: "RF Signal"),
                ShaderUniform(name: "snowAmount", defaultValue: 0.5, minValue: 0.0, maxValue: 1.0, displayName: "Snow", category: "RF Signal"),
                ShaderUniform(name: "ghosting", defaultValue: 0.3, minValue: 0.0, maxValue: 1.0, displayName: "Ghosting", category: "RF Signal"),
                ShaderUniform(name: "interference", defaultValue: 0.3, minValue: 0.0, maxValue: 1.0, displayName: "Interference", category: "RF Signal"),
                ShaderUniform(name: "tuningDrift", defaultValue: 0.3, minValue: 0.0, maxValue: 1.0, displayName: "Tuning Drift", category: "RF Signal"),

                ShaderUniform(name: "useBlur", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Use Amplifier Blur", category: "CRT Amplifier", type: .toggle),
                ShaderUniform(name: "amplifierBlur", defaultValue: 0.21, minValue: 0.0, maxValue: 1.0, displayName: "Amplifier Blur", category: "CRT Amplifier"),
                ShaderUniform(name: "overshoot", defaultValue: 0.81, minValue: 0.0, maxValue: 1.0, displayName: "Overshoot", category: "CRT Amplifier"),
                ShaderUniform(name: "useConv", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Use Convergence", category: "CRT Amplifier", type: .toggle),
                ShaderUniform(name: "convH", defaultValue: 0.23, minValue: 0.0, maxValue: 3.0, displayName: "Convergence H", category: "CRT Amplifier"),
                ShaderUniform(name: "convV", defaultValue: 0.14, minValue: 0.0, maxValue: 3.0, displayName: "Convergence V", category: "CRT Amplifier"),
                ShaderUniform(name: "cornerConv", defaultValue: 0.31, minValue: 0.0, maxValue: 1.0, displayName: "Corner Convergence", category: "CRT Amplifier"),

                ShaderUniform(name: "useScanlines", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Use Scanlines", category: "Scanlines", type: .toggle),
                ShaderUniform(name: "scanlineStrength", defaultValue: 0.75, minValue: 0.0, maxValue: 1.0, displayName: "Scanline Strength", category: "Scanlines"),
                ShaderUniform(name: "scanDarkWidth", defaultValue: 0.25, minValue: 0.2, maxValue: 1.0, displayName: "Scan Dark Width", category: "Scanlines"),
                ShaderUniform(name: "scanBrightWidth", defaultValue: 1.0, minValue: 0.5, maxValue: 1.0, displayName: "Scan Bright Width", category: "Scanlines"),

                ShaderUniform(name: "useMask", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Use Mask", category: "Shadow Mask", type: .toggle),
                ShaderUniform(name: "maskType", defaultValue: 1.0, minValue: 0.0, maxValue: 2.0, displayName: "Mask Type", category: "Shadow Mask", type: .dropdown, options: [ShaderUniformOption(value: 0, label: "Aperture"), ShaderUniformOption(value: 1, label: "Slot"), ShaderUniformOption(value: 2, label: "Dot")]),
                ShaderUniform(name: "maskStrength", defaultValue: 0.06, minValue: 0.0, maxValue: 1.0, displayName: "Mask Strength", category: "Shadow Mask"),
                ShaderUniform(name: "maskPitch", defaultValue: 3.49, minValue: 3.0, maxValue: 8.0, displayName: "Mask Pitch", category: "Shadow Mask"),

                ShaderUniform(name: "useGlow", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Use Glow", category: "Phosphor", type: .toggle),
                ShaderUniform(name: "glowStrength", defaultValue: 0.5, minValue: 0.0, maxValue: 1.0, displayName: "Phosphor Glow", category: "Phosphor"),
                ShaderUniform(name: "glowSize", defaultValue: 3.0, minValue: 0.5, maxValue: 6.0, displayName: "Glow Size", category: "Phosphor"),
                ShaderUniform(name: "glowTint", defaultValue: 0.5, minValue: 0.0, maxValue: 1.0, displayName: "Glow Tint", category: "Phosphor"),

                ShaderUniform(name: "beamScanMode", defaultValue: 0.0, minValue: 0.0, maxValue: 3.0, displayName: "Beam Scan", category: "Beam Scan", type: .dropdown, options: [ShaderUniformOption(value: 0, label: "Off"), ShaderUniformOption(value: 1, label: "Rolling Scan"), ShaderUniformOption(value: 2, label: "Bright Strobe"), ShaderUniformOption(value: 3, label: "Classic BFI")]),
                ShaderUniform(name: "persistence", defaultValue: 0.22, minValue: 0.0, maxValue: 1.0, displayName: "Persistence", category: "Beam Scan"),
                ShaderUniform(name: "strobeLength", defaultValue: 0.73, minValue: 0.0, maxValue: 1.0, displayName: "Strobe Length", category: "Beam Scan"),

                ShaderUniform(name: "useCurvature", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Use Curvature", category: "Geometry", type: .toggle),
                ShaderUniform(name: "curvature", defaultValue: 0.06, minValue: 0.0, maxValue: 0.15, displayName: "Curvature", category: "Geometry"),
                ShaderUniform(name: "cornerRadius", defaultValue: 0.04, minValue: 0.0, maxValue: 0.1, displayName: "Corner Radius", category: "Geometry"),
                ShaderUniform(name: "tubeSag", defaultValue: 0.2, minValue: 0.0, maxValue: 1.0, displayName: "Tube Sag", category: "Geometry"),

                ShaderUniform(name: "bezelReflection", defaultValue: 0.5, minValue: 0.0, maxValue: 1.0, displayName: "Bezel Reflection", category: "Bezel"),
                ShaderUniform(name: "bezelFrame", defaultValue: 0.5, minValue: 0.0, maxValue: 1.0, displayName: "Bezel Frame", category: "Bezel"),
                ShaderUniform(name: "edgeDimming", defaultValue: 0.4, minValue: 0.0, maxValue: 1.0, displayName: "Edge Dimming", category: "Bezel"),

                ShaderUniform(name: "whiteTemp", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, displayName: "White Point (9300K)", category: "Color", type: .toggle),
                ShaderUniform(name: "colorBoost", defaultValue: 1.1, minValue: 0.5, maxValue: 2.0, displayName: "Color Boost", category: "Color"),
                ShaderUniform(name: "gamutMode", defaultValue: 0.0, minValue: 0.0, maxValue: 4.0, displayName: "Gamut Mode", category: "Color", type: .dropdown, options: [ShaderUniformOption(value: 0, label: "SMPTE-C"), ShaderUniformOption(value: 1, label: "EBU"), ShaderUniformOption(value: 2, label: "Japan"), ShaderUniformOption(value: 3, label: "Trinitron"), ShaderUniformOption(value: 4, label: "NTSC 1953")]),
            ],
            description: "Physical CRT simulation inspired by PixelFX Morph 4K v4: analog path, dynamic scanlines, mask, phosphor glow, curvature, convergence.",
            recommendedSystems: ["nes", "snes", "genesis", "psx", "n64", "arcade"]
        ), 
                // CRT Classic
                ShaderPreset(
                    id: "builtin-crt-classic",
                    name: "CRT Classic",
                    shaderType: .crt,
                    passes: [
                        ShaderPass(
                            shaderFile: "CRTFilter",
                            filter: .linear,
                            scaleX: 1.0, scaleY: 1.0,
                            scaleTypeX: .viewport, scaleTypeY: .viewport
                        )
                    ],
globalUniforms: [
                ShaderUniform(name: "scanlineIntensity", defaultValue: 0.35, minValue: 0.0, maxValue: 1.0, displayName: "Scanline Intensity"),
                ShaderUniform(name: "barrelAmount", defaultValue: 0.06, minValue: 0.0, maxValue: 0.5, displayName: "Barrel Distortion"),
                ShaderUniform(name: "colorBoost", defaultValue: 1.0, minValue: 0.5, maxValue: 2.0, displayName: "Color Boost"),
                ShaderUniform(name: "bleedAmount", defaultValue: 0.3, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Color Bleed Amount"),
                ShaderUniform(name: "vignetteStrength", defaultValue: 0.6, minValue: 0.0, maxValue: 1.0, displayName: "Vignette Strength"),
                ShaderUniform(name: "flickerStrength", defaultValue: 0.0, minValue: 0.0, maxValue: 0.03, step: 0.001, displayName: "Flicker Strength"),
                ShaderUniform(name: "bloomStrength", defaultValue: 0.25, minValue: 0.0, maxValue: 2.0, displayName: "Scanline Bloom"),
                ShaderUniform(name: "chromaAmount", defaultValue: 0.004, minValue: 0.0, maxValue: 0.03, step: 0.001, displayName: "Chroma Shift"),
                ShaderUniform(name: "softnessAmount", defaultValue: 0.002, minValue: 0.0, maxValue: 0.03, step: 0.001, displayName: "Corner Softness"),
                ShaderUniform(name: "bezelRounding", defaultValue: 0.05, minValue: 0.0, maxValue: 0.1, displayName: "Bezel Rounding"),
                ShaderUniform(name: "bezelGlow", defaultValue: 0.23, minValue: 0.0, maxValue: 1.0, step: 0.001, displayName: "Bezel Glow"),
                ShaderUniform(name: "bezelReflectionBlur", defaultValue: 0.02, minValue: 0.0, maxValue: 0.1, step: 0.001, displayName: "Bezel Reflection Blur"),
                ShaderUniform(name: "tintR", defaultValue: 1.0, minValue: 0.5, maxValue: 1.5, displayName: "Tint Red"),
                ShaderUniform(name: "tintG", defaultValue: 1.0, minValue: 0.5, maxValue: 1.5, displayName: "Tint Green"),
                ShaderUniform(name: "tintB", defaultValue: 1.0, minValue: 0.5, maxValue: 1.5, displayName: "Tint Blue"),
                ShaderUniform(name: "useDistort", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Distortion", type: .toggle),
                ShaderUniform(name: "useScan", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, displayName: "Scanlines", type: .toggle),
                ShaderUniform(name: "useBleed", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Color Bleed", type: .toggle),
                ShaderUniform(name: "useSoft", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Corner Softness", type: .toggle),
                ShaderUniform(name: "useChroma", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Chromatic Aberration", type: .toggle),
                ShaderUniform(name: "useWhite", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "White Balance", type: .toggle),
                ShaderUniform(name: "useVig", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Vignette", type: .toggle),
                ShaderUniform(name: "useFlick", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, displayName: "Flicker", type: .toggle),
                ShaderUniform(name: "useBezel", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Bezel Mask", type: .toggle),
                ShaderUniform(name: "useBloom", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, displayName: "Scanline Bloom", type: .toggle),
                ShaderUniform(name: "maskPixelSpacingH", defaultValue: 0.3, minValue: 0.0, maxValue: 0.9, displayName: "Horizontal Phosphor"),
                ShaderUniform(name: "maskPixelSpacingV", defaultValue: 0.3, minValue: 0.0, maxValue: 0.9, displayName: "Vertical Phosphor"),
                ShaderUniform(name: "maskSubpixelGap", defaultValue: 0.3, minValue: 0.0, maxValue: 0.9, displayName: "Subpixel Gap"),
                ShaderUniform(name: "useMask", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "CRT Subpixel Mask", type: .toggle),
            ],
                    description: "Classic CRT scanlines with barrel distortion and vignette.",
                    recommendedSystems: ["nes", "snes", "genesis", "psx"]
                ),

        // Famicom RF (Antenna TV) — stylized RF/antenna CRT look
        ShaderPreset(
            id: "builtin-famicom-rf",
            name: "Famicom RF (Antenna TV)",
            shaderType: .crt,
            passes: [
                ShaderPass(
                    shaderFile: "FamicomRF",
                    filter: .linear,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: [
                ShaderUniform(name: "signalStrength", defaultValue: 0.9, minValue: 0.0, maxValue: 1.0, displayName: "Signal Strength"),
                ShaderUniform(name: "snowAmount", defaultValue: 0.5, minValue: 0.0, maxValue: 1.0, displayName: "Snow Amount"),
                ShaderUniform(name: "tuning", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, displayName: "Tuning Offset"),
                ShaderUniform(name: "overscan", defaultValue: 0.047, minValue: 0.0, maxValue: 0.15, step: 0.001, displayName: "Overscan"),
                ShaderUniform(name: "interference", defaultValue: 0.2, minValue: 0.0, maxValue: 1.0, displayName: "Interference"),
                ShaderUniform(name: "ghosting", defaultValue: 0.15, minValue: 0.0, maxValue: 1.0, displayName: "Ghosting"),
                ShaderUniform(name: "tearing", defaultValue: 0.1, minValue: 0.0, maxValue: 1.0, displayName: "Tearing"),
                ShaderUniform(name: "colorLoss", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, displayName: "Burst Drop"),
                ShaderUniform(name: "barsAmount", defaultValue: 0.1, minValue: 0.0, maxValue: 1.0, displayName: "Impulse Bars"),
                ShaderUniform(name: "channel", defaultValue: 1.0, minValue: 1.0, maxValue: 2.0, step: 1.0, displayName: "Channel", type: .dropdown, options: [
                    ShaderUniformOption(value: 1.0, label: "CH1"),
                    ShaderUniformOption(value: 2.0, label: "CH2"),
                ]),
                ShaderUniform(name: "saturation", defaultValue: 1.0, minValue: 0.0, maxValue: 2.0, displayName: "Saturation"),
                ShaderUniform(name: "hue", defaultValue: 0.0, minValue: -180.0, maxValue: 180.0, displayName: "Hue Trim"),
                ShaderUniform(name: "colorMode", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Color Mode", type: .toggle),
                ShaderUniform(name: "brightness", defaultValue: 1.0, minValue: 0.5, maxValue: 1.5, displayName: "Brightness"),
                ShaderUniform(name: "contrast", defaultValue: 1.0, minValue: 0.5, maxValue: 1.5, displayName: "Contrast"),
                ShaderUniform(name: "ntscAmount", defaultValue: 0.25, minValue: 0.0, maxValue: 1.0, displayName: "NTSC Dot Crawl"),
                ShaderUniform(name: "bleedAmount", defaultValue: 0.35, minValue: 0.0, maxValue: 1.0, displayName: "RF Luma Bleed"),
                ShaderUniform(name: "chromaAmount", defaultValue: 0.4, minValue: 0.0, maxValue: 1.0, displayName: "RF Chroma Fringe"),
                ShaderUniform(name: "barrelAmount", defaultValue: 0.06, minValue: 0.0, maxValue: 0.5, displayName: "Barrel Distortion"),
                ShaderUniform(name: "scanlineIntensity", defaultValue: 0.4, minValue: 0.0, maxValue: 1.0, displayName: "Scanline Intensity"),
                ShaderUniform(name: "vignetteStrength", defaultValue: 0.6, minValue: 0.0, maxValue: 1.0, displayName: "Vignette Strength"),
                ShaderUniform(name: "flickerStrength", defaultValue: 0.006, minValue: 0.0, maxValue: 0.03, step: 0.001, displayName: "Flicker Strength"),
                ShaderUniform(name: "colorBoost", defaultValue: 1.0, minValue: 0.5, maxValue: 2.0, displayName: "Color Boost"),
                ShaderUniform(name: "tintR", defaultValue: 0.95, minValue: 0.5, maxValue: 1.5, displayName: "Tint Red"),
                ShaderUniform(name: "tintG", defaultValue: 1.02, minValue: 0.5, maxValue: 1.5, displayName: "Tint Green"),
                ShaderUniform(name: "tintB", defaultValue: 0.98, minValue: 0.5, maxValue: 1.5, displayName: "Tint Blue"),
                ShaderUniform(name: "bezelRounding", defaultValue: 0.05, minValue: 0.0, maxValue: 0.1, displayName: "Bezel Rounding"),
                ShaderUniform(name: "bezelGlow", defaultValue: 0.23, minValue: 0.0, maxValue: 1.0, displayName: "Bezel Glow"),
                ShaderUniform(name: "bezelReflectionBlur", defaultValue: 0.02, minValue: 0.0, maxValue: 0.1, step: 0.001, displayName: "Bezel Reflection Blur"),
                ShaderUniform(name: "showOSD", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Channel OSD", type: .toggle),
                ShaderUniform(name: "useNtsc", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "NTSC Decode", type: .toggle),
                ShaderUniform(name: "useDistort", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Distortion", type: .toggle),
                ShaderUniform(name: "useScan", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Scanlines", type: .toggle),
                ShaderUniform(name: "useBleed", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "RF Luma Bleed", type: .toggle),
                ShaderUniform(name: "useChroma", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "RF Chroma Fringe", type: .toggle),
                ShaderUniform(name: "useVig", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Vignette", type: .toggle),
                ShaderUniform(name: "useFlick", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Flicker", type: .toggle),
                ShaderUniform(name: "useBezel", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Bezel Mask", type: .toggle),
            ],
            description: "Stylized Famicom-through-RF/antenna CRT TV: NTSC composite decode, antenna snow, off-tune herringbone, RF chroma/luma bleed, barrel-distorted scanlines, and a green CH1/CH2 channel readout.",
            recommendedSystems: ["nes"]
        ),

        // RF Decoder — the EXACT GOROman famicom-rf-hackrf-decoder pipeline.
        // The game's digital frame is encoded to NTSC/RF IQ and run through the
        // real C++ SDR decoder (sync search, AGC, per-line burst, Y/C split),
        // then shown through the tube-CRT display pass.
        ShaderPreset(
            id: "builtin-rf-decoder",
            name: "RF Decoder (Real SDR)",
            shaderType: .crt,
            passes: [
                ShaderPass(
                    shaderFile: "RfDecoder",
                    filter: .linear,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: [
                // Decode-stage RF knobs (digital -> RF -> decoder)
                ShaderUniform(name: "signalStrength", defaultValue: 0.9, minValue: 0.2, maxValue: 1.0, step: 0.01, displayName: "Signal Strength"),
                ShaderUniform(name: "snowAmount", defaultValue: 0.2, minValue: 0.0, maxValue: 1.0, displayName: "Snow / Noise"),
                ShaderUniform(name: "tuningHz", defaultValue: 0.0, minValue: -200000.0, maxValue: 200000.0, step: 1000.0, displayName: "Carrier Offset (Hz)"),
                ShaderUniform(name: "ghosting", defaultValue: 0.3, minValue: 0.0, maxValue: 1.0, displayName: "Multipath Ghosting"),
                ShaderUniform(name: "instability", defaultValue: 0.3, minValue: 0.0, maxValue: 1.0, displayName: "Reception Instability"),
                ShaderUniform(name: "saturation", defaultValue: 1.0, minValue: 0.0, maxValue: 2.0, displayName: "Saturation"),
                ShaderUniform(name: "hue", defaultValue: 0.0, minValue: -180.0, maxValue: 180.0, displayName: "Hue Trim"),
                ShaderUniform(name: "colorMode", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Color Mode", type: .toggle),
                // Display (tube CRT) pass
                ShaderUniform(name: "channel", defaultValue: 1.0, minValue: 0.0, maxValue: 2.0, step: 1.0, displayName: "Channel", type: .dropdown, options: [
                    ShaderUniformOption(value: 0.0, label: "OFF"),
                    ShaderUniformOption(value: 1.0, label: "CH1"),
                    ShaderUniformOption(value: 2.0, label: "CH2"),
                ]),
                ShaderUniform(name: "vHold", defaultValue: 0.0, minValue: -0.5, maxValue: 0.5, step: 0.01, displayName: "V-Hold"),
                ShaderUniform(name: "hHold", defaultValue: 0.0, minValue: -0.5, maxValue: 0.5, step: 0.01, displayName: "H-Hold"),
                ShaderUniform(name: "vPos", defaultValue: 0.0, minValue: -0.1, maxValue: 0.1, step: 0.005, displayName: "Vertical Position"),
                ShaderUniform(name: "hPos", defaultValue: 0.0, minValue: -0.1, maxValue: 0.1, step: 0.005, displayName: "Horizontal Position"),
                ShaderUniform(name: "barrelAmount", defaultValue: 0.06, minValue: 0.0, maxValue: 0.5, displayName: "Barrel Distortion"),
                ShaderUniform(name: "scanlineIntensity", defaultValue: 0.4, minValue: 0.0, maxValue: 1.0, displayName: "Scanline Intensity"),
                ShaderUniform(name: "vignetteStrength", defaultValue: 0.6, minValue: 0.0, maxValue: 1.0, displayName: "Vignette Strength"),
                ShaderUniform(name: "flickerStrength", defaultValue: 0.006, minValue: 0.0, maxValue: 0.1, step: 0.001, displayName: "Flicker Strength"),
                ShaderUniform(name: "colorBoost", defaultValue: 1.0, minValue: 0.5, maxValue: 2.0, displayName: "Color Boost"),
                ShaderUniform(name: "tintR", defaultValue: 0.95, minValue: 0.5, maxValue: 1.5, displayName: "Tint Red"),
                ShaderUniform(name: "tintG", defaultValue: 1.02, minValue: 0.5, maxValue: 1.5, displayName: "Tint Green"),
                ShaderUniform(name: "tintB", defaultValue: 0.98, minValue: 0.5, maxValue: 1.5, displayName: "Tint Blue"),
                ShaderUniform(name: "showOSD", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Channel OSD", type: .toggle),
                ShaderUniform(name: "useDistort", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Distortion", type: .toggle),
                ShaderUniform(name: "useScan", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Scanlines", type: .toggle),
                ShaderUniform(name: "useVig", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Vignette", type: .toggle),
                ShaderUniform(name: "useFlick", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Flicker", type: .toggle),
                ShaderUniform(name: "bezelRounding", defaultValue: 0.05, minValue: 0.0, maxValue: 0.1, displayName: "Bezel Rounding"),
                ShaderUniform(name: "bezelGlow", defaultValue: 0.23, minValue: 0.0, maxValue: 1.0, step: 0.001, displayName: "Bezel Glow"),
                ShaderUniform(name: "bezelReflectionBlur", defaultValue: 0.02, minValue: 0.0, maxValue: 0.1, step: 0.001, displayName: "Bezel Reflection Blur"),
                ShaderUniform(name: "useBezel", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Bezel Mask", type: .toggle),
                ShaderUniform(name: "useBezelReflection", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Bezel Reflection", type: .toggle),
            ],
            description: "Runs the actual GOROman famicom-rf-hackrf-decoder SDR pipeline on the game's digital output: the frame is encoded to NTSC/RF IQ, then decoded through the real sync-search / AGC / per-line-burst DSP, yielding authentic snow, off-tune herringbone, multipath ghosting, dot-crawl and burst-drop gray. Shown via a tube-CRT pass with a CH1/CH2 readout.",
            recommendedSystems: ["nes", "snes", "n64", "genesis", "sms", "gg", "pce", "ngp", "ws", "vb", "a78", "lnx"]
        ),

        // Sharp Bilinear (Clean & Sharp)
        ShaderPreset(
            id: "builtin-sharp-bilinear",
            name: "Sharp Bilinear",
            shaderType: .smoothing,
            passes: [
                ShaderPass(
                    shaderFile: "SharpBilinear",
                    filter: .linear,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: [
                ShaderUniform(name: "sharpness", defaultValue: 0.8, minValue: 0.1, maxValue: 1.0, displayName: "Sharpness"),
                ShaderUniform(name: "scanlineOpacity", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, displayName: "Scanline Opacity"),
                ShaderUniform(name: "colorBoost", defaultValue: 1.0, minValue: 0.5, maxValue: 2.0, displayName: "Color Boost"),
            ],
            description: "Crisp scaling that avoids shimmering. Ideal for modern displays.",
            recommendedSystems: ["nes", "snes", "genesis", "gb", "gba"]
        ),
        
        // 8b Game Boy (Advanced Handheld)
        ShaderPreset(
            id: "builtin-8b-gameboy",
            name: "8b Game Boy",
            shaderType: .lcd,
            passes: [
                ShaderPass(
                    shaderFile: "8bGameBoy",
                    filter: .nearest,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
globalUniforms: [
ShaderUniform(name: "gridStrength", defaultValue: 0.4, minValue: 0.0, maxValue: 1.0, displayName: "Grid Strength"),
ShaderUniform(name: "pixelSeparation", defaultValue: 0.05, minValue: -0.5, maxValue: 0.5, displayName: "Pixel Separation"),
ShaderUniform(name: "brightnessBoost", defaultValue: 1.2, minValue: 0.5, maxValue: 2.0, displayName: "Brightness Boost"),
ShaderUniform(name: "colorBoost", defaultValue: 1.0, minValue: 0.5, maxValue: 2.0, displayName: "Color Boost"),
ShaderUniform(name: "showCase", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "External Case", type: .toggle),
ShaderUniform(name: "showStrip", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Inner Strip", type: .toggle),
ShaderUniform(name: "lightPositionIndex", defaultValue: 0.0, minValue: 0.0, maxValue: 8.0, displayName: "Light Position"),
ShaderUniform(name: "lightStrength", defaultValue: 1.0, minValue: 0.0, maxValue: 2.0, displayName: "Reflection Strength"),
],
            description: "High-fidelity Game Boy simulation with customizable bezel and dynamic lighting.",
            recommendedSystems: ["gb", "gbc", "gg"]
        ),

        // 8b Game Boy Color (Advanced GBC with temporal feedback)
        ShaderPreset(
            id: "builtin-8b-gameboy-color",
            name: "8b Game Boy Color",
            shaderType: .lcd,
            passes: [
                ShaderPass(
                    shaderFile: "8bGameBoyColor",
                    filter: .nearest,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
],
globalUniforms: [
    ShaderUniform(name: "showShell", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Main Shell", type: .toggle),
ShaderUniform(name: "shellView", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, displayName: "Shell View", type: .dropdown,
options: [
ShaderUniformOption(value: 0.0, label: "Screen Close-up"),
ShaderUniformOption(value: 1.0, label: "Whole Device"),
]),
ShaderUniform(name: "shellColorIndex", defaultValue: 0.0, minValue: 0.0, maxValue: 7.0, displayName: "Shell Color", type: .dropdown,
options: [
ShaderUniformOption(value: 0.0, label: "Berry"),
ShaderUniformOption(value: 1.0, label: "Grape"),
ShaderUniformOption(value: 2.0, label: "Onyx"),
ShaderUniformOption(value: 3.0, label: "Glacier"),
ShaderUniformOption(value: 4.0, label: "Orange"),
ShaderUniformOption(value: 5.0, label: "Dahlia"),
ShaderUniformOption(value: 6.0, label: "Teal"),
ShaderUniformOption(value: 7.0, label: "Indigo"),
]),
ShaderUniform(name: "brightnessBoost", defaultValue: 1.21, minValue: 0.5, maxValue: 2.0, displayName: "Brightness Boost"),
ShaderUniform(name: "colorBoost", defaultValue: 1.81, minValue: 0.5, maxValue: 2.0, displayName: "Color Boost"),
ShaderUniform(name: "dotOpacity", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, displayName: "Dot Opacity"),
ShaderUniform(name: "gridThicknessDark", defaultValue: 0.3, minValue: 0.1, maxValue: 0.9, step: 0.05, displayName: "Dark Grid Thickness"),
ShaderUniform(name: "gridThicknessLight", defaultValue: 0.1, minValue: 0.1, maxValue: 0.9, step: 0.05, displayName: "Light Grid Thickness"),
ShaderUniform(name: "backingBrightness", defaultValue: 0.84, minValue: 0.1, maxValue: 1.0, displayName: "Backing Brightness"),
ShaderUniform(name: "gridBias", defaultValue: 0.49, minValue: 0.0, maxValue: 1.0, displayName: "Grid Bias"),
ShaderUniform(name: "transparency", defaultValue: 0.29, minValue: 0.0, maxValue: 1.0, displayName: "Transparency Amount"),
ShaderUniform(name: "shadowOffsetX", defaultValue: 11.0, minValue: -30.0, maxValue: 30.0, step: 0.5, displayName: "Shadow Offset X"),
ShaderUniform(name: "shadowOffsetY", defaultValue: 12.0, minValue: -30.0, maxValue: 30.0, step: 0.5, displayName: "Shadow Offset Y"),
ShaderUniform(name: "shadowOpacity", defaultValue: 0.3, minValue: 0.0, maxValue: 1.0, displayName: "Shadow Opacity"),
ShaderUniform(name: "shadowBlur", defaultValue: 1.0, minValue: 0.0, maxValue: 5.0, step: 0.1, displayName: "Shadow Blur"),
ShaderUniform(name: "polarizerTint", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Polarizer Tint"),
ShaderUniform(name: "specularShininess", defaultValue: 2.5, minValue: 1.0, maxValue: 32.0, step: 0.5, displayName: "Specular Shininess"),
ShaderUniform(name: "ghostWeights", defaultValue: 0.39, minValue: 0.0, maxValue: 1.0, displayName: "Ghost Weight"),
ShaderUniform(name: "lightPositionIndex", defaultValue: 0.0, minValue: 0.0, maxValue: 9.0, step: 1.0, displayName: "Light Position", type: .dropdown, options: [
    ShaderUniformOption(value: 0.0, label: "Top Right"),
    ShaderUniformOption(value: 1.0, label: "Top Left"),
    ShaderUniformOption(value: 2.0, label: "Top Center"),
    ShaderUniformOption(value: 3.0, label: "Center"),
    ShaderUniformOption(value: 4.0, label: "Center Left"),
    ShaderUniformOption(value: 5.0, label: "Center Right"),
    ShaderUniformOption(value: 6.0, label: "Bottom Left"),
    ShaderUniformOption(value: 7.0, label: "Bottom Center"),
    ShaderUniformOption(value: 8.0, label: "Bottom Right"),
    ShaderUniformOption(value: 9.0, label: "Random"),
]),
ShaderUniform(name: "lightStrength", defaultValue: 1.0, minValue: 0.0, maxValue: 2.0, displayName: "Reflection Strength"),
    ShaderUniform(name: "enableGhost", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Ghost Effect", type: .toggle),
    ShaderUniform(name: "enableGrid", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Grid Effect", type: .toggle),
    ShaderUniform(name: "enableAberration", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Chromatic Aberration", type: .toggle),
    ShaderUniform(name: "enableBleed", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Color Bleed", type: .toggle),
    ShaderUniform(name: "enableNewtonRings", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Newton's Rings", type: .toggle),
    ShaderUniform(name: "enableJitter", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Jitter Effect", type: .toggle),
    ShaderUniform(name: "enableReflection", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Reflection", type: .toggle),
    ShaderUniform(name: "enableGrain", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Film Grain", type: .toggle),
    ShaderUniform(name: "enableVignette", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Vignette", type: .toggle),
    ShaderUniform(name: "enableTopography", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Topography", type: .toggle),
    ShaderUniform(name: "enableColorMatrix", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Color Matrix", type: .toggle),
    ShaderUniform(name: "enableShadow", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Drop Shadow", type: .toggle),
    ShaderUniform(name: "enableTransparency", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Transparency", type: .toggle),
    ShaderUniform(name: "enablePolarizer", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Polarizer", type: .toggle),
],
description: "Game Boy Color with temporal feedback, ghosting, and iridescent LCD effects.",
            recommendedSystems: ["gbc"]
        ),

        // GBA (Advanced LCD)
        ShaderPreset(
            id: "builtin-gba",
            name: "GBA (Advanced LCD)",
            shaderType: .lcd,
            passes: [
                ShaderPass(
                    shaderFile: "GBA",
                    filter: .nearest,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: [
                ShaderUniform(name: "dotOpacity", defaultValue: 0.8, minValue: 0.0, maxValue: 1.0, displayName: "Grid Opacity"),
                ShaderUniform(name: "specularShininess", defaultValue: 1.0, minValue: 0.0, maxValue: 5.0, displayName: "Reflection Intensity"),
                ShaderUniform(name: "colorBoost", defaultValue: 1.0, minValue: 0.5, maxValue: 2.0, displayName: "Color Boost"),
                ShaderUniform(name: "ghostingWeight", defaultValue: 0.25, minValue: 0.0, maxValue: 1.0, displayName: "Ghosting Weight"),
                ShaderUniform(name: "physicalDepth", defaultValue: 0.2, minValue: 0.0, maxValue: 1.0, displayName: "Physical Depth"),
                ShaderUniform(name: "lightPositionIndex", defaultValue: 0.0, minValue: 0.0, maxValue: 8.0, step: 1.0, displayName: "Light Position", type: .dropdown, options: [
                    ShaderUniformOption(value: 0.0, label: "Top Right"),
                    ShaderUniformOption(value: 1.0, label: "Top Left"),
                    ShaderUniformOption(value: 2.0, label: "Top Center"),
                    ShaderUniformOption(value: 3.0, label: "Center"),
                    ShaderUniformOption(value: 4.0, label: "Center Left"),
                    ShaderUniformOption(value: 5.0, label: "Center Right"),
                    ShaderUniformOption(value: 6.0, label: "Bottom Left"),
                    ShaderUniformOption(value: 7.0, label: "Bottom Center"),
                    ShaderUniformOption(value: 8.0, label: "Bottom Right"),
                ]),
            ],
        description: "Advanced GBA LCD simulation with ghosting, grid, and metallic reflections.",
        recommendedSystems: ["gba"]
        ),

        // PSP (Advanced LCD with warm gamut and ghosting)
        ShaderPreset(
        id: "builtin-psp",
        name: "PSP (Advanced LCD)",
        shaderType: .lcd,
        passes: [
            ShaderPass(
                shaderFile: "PSP",
                filter: .nearest,
                scaleX: 1.0, scaleY: 1.0,
                scaleTypeX: .viewport, scaleTypeY: .viewport
            )
        ],
        globalUniforms: [
            ShaderUniform(name: "dotOpacity", defaultValue: 0.85, minValue: 0.0, maxValue: 1.0, displayName: "Grid Opacity"),
            ShaderUniform(name: "specularShininess", defaultValue: 0.8, minValue: 0.0, maxValue: 5.0, displayName: "Reflection Intensity"),
            ShaderUniform(name: "colorBoost", defaultValue: 1.0, minValue: 0.5, maxValue: 2.0, displayName: "Color Boost"),
            ShaderUniform(name: "ghostingWeight", defaultValue: 0.15, minValue: 0.0, maxValue: 1.0, displayName: "Ghosting Weight"),
            ShaderUniform(name: "physicalDepth", defaultValue: 0.15, minValue: 0.0, maxValue: 1.0, displayName: "Physical Depth"),
            ShaderUniform(name: "physicalLineWidth", defaultValue: 0.8, minValue: 0.0, maxValue: 3.0, step: 0.05, displayName: "Grid Line Width"),
            ShaderUniform(name: "lightPositionIndex", defaultValue: 0.0, minValue: 0.0, maxValue: 8.0, step: 1.0, displayName: "Light Position", type: .dropdown, options: [
                ShaderUniformOption(value: 0.0, label: "Top Right"),
                ShaderUniformOption(value: 1.0, label: "Top Left"),
                ShaderUniformOption(value: 2.0, label: "Top Center"),
                ShaderUniformOption(value: 3.0, label: "Center"),
                ShaderUniformOption(value: 4.0, label: "Center Left"),
                ShaderUniformOption(value: 5.0, label: "Center Right"),
                ShaderUniformOption(value: 6.0, label: "Bottom Left"),
                ShaderUniformOption(value: 7.0, label: "Bottom Center"),
                ShaderUniformOption(value: 8.0, label: "Bottom Right"),
            ]),
            ShaderUniform(name: "gamutR0C0", defaultValue: 0.90, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Red to Red"),
            ShaderUniform(name: "gamutR0C1", defaultValue: 0.10, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Red to Green"),
            ShaderUniform(name: "gamutR0C2", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Red to Blue"),
            ShaderUniform(name: "gamutR1C0", defaultValue: 0.02, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Green to Red"),
            ShaderUniform(name: "gamutR1C1", defaultValue: 0.88, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Green to Green"),
            ShaderUniform(name: "gamutR1C2", defaultValue: 0.10, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Green to Blue"),
            ShaderUniform(name: "gamutR2C0", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Blue to Red"),
            ShaderUniform(name: "gamutR2C1", defaultValue: 0.08, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Blue to Green"),
            ShaderUniform(name: "gamutR2C2", defaultValue: 0.92, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Blue to Blue"),
        ],
        description: "PSP LCD simulation with warm color gamut, ghosting, and subtle pixel grid.",
        recommendedSystems: ["psp"]
        ),

        // NDS (Advanced LCD with washed-out gamut)
        ShaderPreset(
        id: "builtin-nds",
        name: "NDS (Advanced LCD)",
        shaderType: .lcd,
        passes: [
            ShaderPass(
                shaderFile: "PSP",
                filter: .nearest,
                scaleX: 1.0, scaleY: 1.0,
                scaleTypeX: .viewport, scaleTypeY: .viewport
            )
        ],
        globalUniforms: [
            ShaderUniform(name: "dotOpacity", defaultValue: 0.85, minValue: 0.0, maxValue: 1.0, displayName: "Grid Opacity"),
            ShaderUniform(name: "specularShininess", defaultValue: 0.6, minValue: 0.0, maxValue: 5.0, displayName: "Reflection Intensity"),
            ShaderUniform(name: "colorBoost", defaultValue: 1.0, minValue: 0.5, maxValue: 2.0, displayName: "Color Boost"),
            ShaderUniform(name: "ghostingWeight", defaultValue: 0.05, minValue: 0.0, maxValue: 1.0, displayName: "Ghosting Weight"),
            ShaderUniform(name: "physicalDepth", defaultValue: 0.15, minValue: 0.0, maxValue: 1.0, displayName: "Physical Depth"),
            ShaderUniform(name: "physicalLineWidth", defaultValue: 1.0, minValue: 0.0, maxValue: 3.0, step: 0.05, displayName: "Grid Line Width"),
            ShaderUniform(name: "lightPositionIndex", defaultValue: 0.0, minValue: 0.0, maxValue: 8.0, step: 1.0, displayName: "Light Position", type: .dropdown, options: [
                ShaderUniformOption(value: 0.0, label: "Top Right"),
                ShaderUniformOption(value: 1.0, label: "Top Left"),
                ShaderUniformOption(value: 2.0, label: "Top Center"),
                ShaderUniformOption(value: 3.0, label: "Center"),
                ShaderUniformOption(value: 4.0, label: "Center Left"),
                ShaderUniformOption(value: 5.0, label: "Center Right"),
                ShaderUniformOption(value: 6.0, label: "Bottom Left"),
                ShaderUniformOption(value: 7.0, label: "Bottom Center"),
                ShaderUniformOption(value: 8.0, label: "Bottom Right"),
            ]),
            ShaderUniform(name: "gamutR0C0", defaultValue: 0.95, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Red to Red"),
            ShaderUniform(name: "gamutR0C1", defaultValue: 0.05, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Red to Green"),
            ShaderUniform(name: "gamutR0C2", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Red to Blue"),
            ShaderUniform(name: "gamutR1C0", defaultValue: 0.03, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Green to Red"),
            ShaderUniform(name: "gamutR1C1", defaultValue: 0.90, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Green to Green"),
            ShaderUniform(name: "gamutR1C2", defaultValue: 0.07, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Green to Blue"),
            ShaderUniform(name: "gamutR2C0", defaultValue: 0.02, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Blue to Red"),
            ShaderUniform(name: "gamutR2C1", defaultValue: 0.06, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Blue to Green"),
            ShaderUniform(name: "gamutR2C2", defaultValue: 0.92, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Blue to Blue"),
        ],
        description: "NDS LCD simulation with washed-out color gamut, light ghosting, and visible pixel grid.",
        recommendedSystems: ["nds"]
        ),

        // 3DS (Advanced LCD with accurate color)
        ShaderPreset(
        id: "builtin-3ds",
        name: "3DS (Advanced LCD)",
        shaderType: .lcd,
        passes: [
            ShaderPass(
                shaderFile: "PSP",
                filter: .nearest,
                scaleX: 1.0, scaleY: 1.0,
                scaleTypeX: .viewport, scaleTypeY: .viewport
            )
        ],
        globalUniforms: [
            ShaderUniform(name: "dotOpacity", defaultValue: 0.85, minValue: 0.0, maxValue: 1.0, displayName: "Grid Opacity"),
            ShaderUniform(name: "specularShininess", defaultValue: 0.5, minValue: 0.0, maxValue: 5.0, displayName: "Reflection Intensity"),
            ShaderUniform(name: "colorBoost", defaultValue: 1.0, minValue: 0.5, maxValue: 2.0, displayName: "Color Boost"),
            ShaderUniform(name: "ghostingWeight", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, displayName: "Ghosting Weight"),
            ShaderUniform(name: "physicalDepth", defaultValue: 0.12, minValue: 0.0, maxValue: 1.0, displayName: "Physical Depth"),
            ShaderUniform(name: "physicalLineWidth", defaultValue: 0.6, minValue: 0.0, maxValue: 3.0, step: 0.05, displayName: "Grid Line Width"),
            ShaderUniform(name: "lightPositionIndex", defaultValue: 0.0, minValue: 0.0, maxValue: 8.0, step: 1.0, displayName: "Light Position", type: .dropdown, options: [
                ShaderUniformOption(value: 0.0, label: "Top Right"),
                ShaderUniformOption(value: 1.0, label: "Top Left"),
                ShaderUniformOption(value: 2.0, label: "Top Center"),
                ShaderUniformOption(value: 3.0, label: "Center"),
                ShaderUniformOption(value: 4.0, label: "Center Left"),
                ShaderUniformOption(value: 5.0, label: "Center Right"),
                ShaderUniformOption(value: 6.0, label: "Bottom Left"),
                ShaderUniformOption(value: 7.0, label: "Bottom Center"),
                ShaderUniformOption(value: 8.0, label: "Bottom Right"),
            ]),
            ShaderUniform(name: "gamutR0C0", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Red to Red"),
            ShaderUniform(name: "gamutR0C1", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Red to Green"),
            ShaderUniform(name: "gamutR0C2", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Red to Blue"),
            ShaderUniform(name: "gamutR1C0", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Green to Red"),
            ShaderUniform(name: "gamutR1C1", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Green to Green"),
            ShaderUniform(name: "gamutR1C2", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Green to Blue"),
            ShaderUniform(name: "gamutR2C0", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Blue to Red"),
            ShaderUniform(name: "gamutR2C1", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Blue to Green"),
            ShaderUniform(name: "gamutR2C2", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, step: 0.01, displayName: "Gamut Blue to Blue"),
        ],
        description: "3DS LCD simulation with accurate color, no ghosting, and subtle pixel grid.",
        recommendedSystems: ["3ds"]
        ),

        // Dot Matrix LCD (Game Boy metallic dot-matrix)
        ShaderPreset(
            id: "builtin-dot-matrix",
            name: "Dot Matrix LCD",
            shaderType: .lcd,
            passes: [
                ShaderPass(
                    shaderFile: "DotMatrixLCD",
                    filter: .nearest,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: [
                ShaderUniform(name: "dotOpacity", defaultValue: 0.85, minValue: 0.0, maxValue: 1.0, displayName: "Dot Opacity"),
                ShaderUniform(name: "metallicIntensity", defaultValue: 0.5, minValue: 0.0, maxValue: 1.0, displayName: "Metallic Intensity"),
                ShaderUniform(name: "specularShininess", defaultValue: 8.0, minValue: 1.0, maxValue: 32.0, displayName: "Specular Shininess"),
                ShaderUniform(name: "colorBoost", defaultValue: 1.1, minValue: 0.5, maxValue: 2.0, displayName: "Color Boost"),
            ],
            description: "High-quality metallic dot-matrix LCD for Game Boy systems.",
            recommendedSystems: ["gb", "gbc", "gg", "sms"]
        ),
        
        // Lite CRT (Fast & Clean)
        ShaderPreset(
            id: "builtin-lite-crt",
            name: "Lite CRT",
            shaderType: .crt,
            passes: [
                ShaderPass(
                    shaderFile: "LiteCRT",
                    filter: .linear,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: [
                ShaderUniform(name: "scanlineIntensity", defaultValue: 0.3, minValue: 0.0, maxValue: 1.0, displayName: "Scanline Intensity"),
                ShaderUniform(name: "phosphorStrength", defaultValue: 0.2, minValue: 0.0, maxValue: 1.0, displayName: "Phosphor Strength"),
                ShaderUniform(name: "brightness", defaultValue: 1.1, minValue: 0.5, maxValue: 2.0, displayName: "Brightness"),
                ShaderUniform(name: "colorBoost", defaultValue: 1.0, minValue: 0.5, maxValue: 2.0, displayName: "Color Boost"),
            ],
            description: "Lightweight CRT effect with simple scanlines and phosphors.",
            recommendedSystems: ["nes", "snes", "genesis"]
        ),

        // CRT Mattias (Shadertoy lsB3DV port)
        ShaderPreset(
            id: "builtin-crt-mattias",
            name: "CRT Mattias",
            shaderType: .crt,
            passes: [
                ShaderPass(
                    shaderFile: "MattiasCRT",
                    filter: .linear,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: [
                ShaderUniform(name: "curvature", defaultValue: 0.5, minValue: 0.0, maxValue: 1.0, step: 0.05, displayName: "Curvature"),
                ShaderUniform(name: "scanSpeed", defaultValue: 1.0, minValue: 0.0, maxValue: 10.0, step: 0.5, displayName: "Scanline Crawl Speed"),
            ],
            description: "CRT emulation by Mattias (Shadertoy lsB3DV). Curved screen geometry, crawling scanlines, per-channel chroma blur, vignette, and film grain.",
            recommendedSystems: ["nes", "snes", "genesis", "psx", "arcade"]
        ),

        // CRT Multipass (High Quality)
        ShaderPreset(
            id: "builtin-crt-multipass",
            name: "CRT Multipass",
            shaderType: .crt,
            passes: [
                ShaderPass(
                    shaderFile: "CRTFilter_multipass",
                    filter: .linear,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: [
                ShaderUniform(name: "scanlineIntensity", defaultValue: 0.45, minValue: 0.0, maxValue: 1.0, displayName: "Scanline Intensity"),
                ShaderUniform(name: "barrelAmount", defaultValue: 0.06, minValue: 0.0, maxValue: 0.5, displayName: "Barrel Distortion"),
                ShaderUniform(name: "colorBoost", defaultValue: 1.0, minValue: 0.5, maxValue: 2.0, displayName: "Color Boost"),
                ShaderUniform(name: "ghostingWeight", defaultValue: 0.3, minValue: 0.0, maxValue: 1.0, displayName: "Phosphor Persistence"),
                ShaderUniform(name: "bloomStrength", defaultValue: 0.25, minValue: 0.0, maxValue: 1.0, displayName: "Scanline Bloom"),
                ShaderUniform(name: "vignetteStrength", defaultValue: 0.6, minValue: 0.0, maxValue: 1.0, displayName: "Vignette Strength"),
                ShaderUniform(name: "chromaAmount", defaultValue: 0.4, minValue: 0.0, maxValue: 1.0, displayName: "Chroma Shift"),
                ShaderUniform(name: "softnessAmount", defaultValue: 0.2, minValue: 0.0, maxValue: 1.0, displayName: "Corner Softness"),
                ShaderUniform(name: "bezelRounding", defaultValue: 0.1, minValue: 0.0, maxValue: 0.5, displayName: "Bezel Rounding"),
                ShaderUniform(name: "bezelGlow", defaultValue: 0.5, minValue: 0.0, maxValue: 2.0, displayName: "Bezel Glow"),
                ShaderUniform(name: "useDistort", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Distortion", type: .toggle),
                ShaderUniform(name: "useScan", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Scanlines", type: .toggle),
                ShaderUniform(name: "useBleed", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Color Bleed", type: .toggle),
                ShaderUniform(name: "useSoft", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Corner Softness", type: .toggle),
                ShaderUniform(name: "useChroma", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Chromatic Aberration", type: .toggle),
                ShaderUniform(name: "useWhite", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "White Balance", type: .toggle),
                ShaderUniform(name: "useVig", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Vignette", type: .toggle),
                ShaderUniform(name: "useFlick", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Flicker", type: .toggle),
                ShaderUniform(name: "useBezel", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Bezel Mask", type: .toggle),
                ShaderUniform(name: "useBloom", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Scanline Bloom", type: .toggle),
                ShaderUniform(name: "phosphorDecay", defaultValue: 0.5, minValue: 0.0, maxValue: 1.0, displayName: "Phosphor Decay"),
                ShaderUniform(name: "maskPixelSpacingH", defaultValue: 0.5, minValue: 0.0, maxValue: 0.9, displayName: "Horizontal Phosphor"),
                ShaderUniform(name: "maskPixelSpacingV", defaultValue: 0.0, minValue: 0.0, maxValue: 0.9, displayName: "Vertical Phosphor"),
                ShaderUniform(name: "maskSubpixelGap", defaultValue: 0.0, minValue: 0.0, maxValue: 0.9, displayName: "Subpixel Gap"),
                ShaderUniform(name: "useMask", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "CRT Subpixel Mask", type: .toggle),
            ],
            description: "Professional CRT simulation with temporal phosphor persistence and high-quality masking.",
            recommendedSystems: ["nes", "snes", "genesis", "psx", "arcade"]
        ),

        // CRT Shader (crt-shader by Brooklyn / OutThisLife)
        ShaderPreset(
            id: "builtin-crt-shader-reference",
            name: "CRT Shader (Reference)",
            shaderType: .crt,
            passes: [
                ShaderPass(
                    shaderFile: "CRTShader",
                    filter: .linear,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: crtShaderUniforms(
                spread: 0.53, bleed: 0.5636315407, gamma: 1.0705261569,
                beam: 0.1840719213, bloom: 0.1548009529, glow: 0.0,
                focus: 0.0, mask: 0.1017257735, exposure: 1.0,
                outputGamma: 0.8485562699, cameraBlur: 0.018, blackLevel: 0.0,
                redGain: 1.0718383876, greenGain: 0.9021840644,
                blueGain: 0.8515301518, maskPitch: 0.4177646947,
                maskPhase: 0.1732497797, slot: 0.0976022686,
                slotPhase: -0.0199341169, maskSlant: 0.0060042998,
                beamTilt: 0.0069226077, maskWarp: 0.1809592285,
                rg: -0.0680113591, rb: -0.1368904736, gr: -0.0344967575,
                gb: 0.1917875629, br: -0.0753665589, bg: 0.4
            ),
            description: "Multi-pass CRT reconstruction by Brooklyn (OutThisLife). Reference preset with sharp pixels and soft beam edges.",
            recommendedSystems: ["nes", "snes", "genesis", "psx", "arcade"]
        ),
        ShaderPreset(
            id: "builtin-crt-shader-clean",
            name: "CRT Shader (Clean)",
            shaderType: .crt,
            passes: [
                ShaderPass(
                    shaderFile: "CRTShader",
                    filter: .linear,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: crtShaderUniforms(
                spread: 0.30, bleed: 0.0, beam: 0.23, bloom: 0.08,
                glow: 0.035, focus: 0.0, mask: 0.14, exposure: 1.03
            ),
            description: "Multi-pass CRT reconstruction by Brooklyn (OutThisLife). Clean preset with tighter color and less diffusion.",
            recommendedSystems: ["nes", "snes", "genesis", "psx", "arcade"]
        ),
        ShaderPreset(
            id: "builtin-crt-shader-soft",
            name: "CRT Shader (Soft)",
            shaderType: .crt,
            passes: [
                ShaderPass(
                    shaderFile: "CRTShader",
                    filter: .linear,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: crtShaderUniforms(),
            description: "Multi-pass CRT reconstruction by Brooklyn (OutThisLife). Soft preset with wider color spread and beam.",
            recommendedSystems: ["nes", "snes", "genesis", "psx", "arcade"]
        ),
        ShaderPreset(
            id: "builtin-crt-shader-photo",
            name: "CRT Shader (Photo Soft)",
            shaderType: .crt,
            passes: [
                ShaderPass(
                    shaderFile: "CRTShader",
                    filter: .linear,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: crtShaderUniforms(
                spread: 0.82, bleed: 0.80, beam: 0.25, bloom: 0.20,
                glow: 0.15, focus: 0.19, mask: 0.18, exposure: 1.16
            ),
            description: "Multi-pass CRT reconstruction by Brooklyn (OutThisLife). Photo Soft preset with a softer, photographed-tube look.",
            recommendedSystems: ["nes", "snes", "genesis", "psx", "arcade"]
        ),

        // Smooth Upscale (ScaleFX style)
        ShaderPreset(
            id: "builtin-smooth-upscale",
            name: "Smooth Upscale",
            shaderType: .smoothing,
            passes: [
                ShaderPass(
                    shaderFile: "ScaleSmooth",
                    filter: .linear,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: [
                ShaderUniform(name: "smoothness", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Smoothness"),
                ShaderUniform(name: "colorBoost", defaultValue: 1.0, minValue: 0.5, maxValue: 2.0, displayName: "Color Boost"),
            ],
            description: "High-quality pixel art upscaler that smooths edges while maintaining detail.",
            recommendedSystems: ["nes", "snes", "gba", "arcade"]
        ),

        // CRT Pittman (MinorKeyGames CRTSim port: composite + mask + bloom)
        ShaderPreset(
            id: "builtin-crt-pittman",
            name: "CRT Pittman (Super Win)",
            shaderType: .crt,
            passes: [
                ShaderPass(
                    shaderFile: "CRTPittman",
                    filter: .linear,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: [
                ShaderUniform(name: "tuningSharp", defaultValue: 0.8, minValue: 0.0, maxValue: 1.0, displayName: "Composite Sharp"),
                ShaderUniform(name: "persistR", defaultValue: 0.7, minValue: 0.0, maxValue: 1.0, displayName: "Red Persistence"),
                ShaderUniform(name: "persistG", defaultValue: 0.525, minValue: 0.0, maxValue: 1.0, displayName: "Green Persistence"),
                ShaderUniform(name: "persistB", defaultValue: 0.42, minValue: 0.0, maxValue: 1.0, displayName: "Blue Persistence"),
                ShaderUniform(name: "tuningBleed", defaultValue: 0.5, minValue: 0.0, maxValue: 1.0, displayName: "Composite Bleed"),
                ShaderUniform(name: "tuningArtifacts", defaultValue: 0.5, minValue: 0.0, maxValue: 1.0, displayName: "Composite Artifacts"),
                ShaderUniform(name: "ntscStable", defaultValue: 0.0, minValue: 0.0, maxValue: 1.0, displayName: "Stable NTSC Fields", type: .toggle),
                ShaderUniform(name: "bloomDownspread", defaultValue: 0.025, minValue: 0.0, maxValue: 0.1, step: 0.001, displayName: "Bloom Down Spread"),
                ShaderUniform(name: "bloomUpspread", defaultValue: 0.025, minValue: 0.0, maxValue: 0.1, step: 0.001, displayName: "Bloom Up Spread"),
                ShaderUniform(name: "bloomPower", defaultValue: 2.0, minValue: 0.0, maxValue: 10.0, step: 0.1, displayName: "Bloom Power"),
                ShaderUniform(name: "bloomIntensity", defaultValue: 0.25, minValue: 0.0, maxValue: 1.0, displayName: "Bloom Intensity"),
                ShaderUniform(name: "tuningSatur", defaultValue: 1.35, minValue: 0.0, maxValue: 2.0, displayName: "Saturation"),
                ShaderUniform(name: "maskBrightness", defaultValue: 0.45, minValue: 0.0, maxValue: 1.0, displayName: "Mask Brightness"),
                ShaderUniform(name: "maskOpacity", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "Mask Opacity"),
                ShaderUniform(name: "overscan", defaultValue: 1.0, minValue: 0.9, maxValue: 1.1, step: 0.005, displayName: "Overscan"),
                ShaderUniform(name: "barrel", defaultValue: -0.115, minValue: -0.5, maxValue: 0.5, step: 0.005, displayName: "Barrel Distortion"),
                ShaderUniform(name: "pixelRatio", defaultValue: 1.142857, minValue: 0.8, maxValue: 1.3, step: 0.001, displayName: "Pixel Ratio (8:7)"),
                ShaderUniform(name: "dimming", defaultValue: 0.5, minValue: 0.0, maxValue: 1.0, displayName: "Screen Dimming"),
                ShaderUniform(name: "lightPosX", defaultValue: -10.0, minValue: -30.0, maxValue: 30.0, step: 0.5, displayName: "Light Pos X"),
                ShaderUniform(name: "lightPosY", defaultValue: -5.0, minValue: -30.0, maxValue: 30.0, step: 0.5, displayName: "Light Pos Y"),
                ShaderUniform(name: "lightPosZ", defaultValue: 10.0, minValue: -30.0, maxValue: 30.0, step: 0.5, displayName: "Light Pos Z"),
                ShaderUniform(name: "pittmanReflScalar", defaultValue: 0.3, minValue: 0.0, maxValue: 1.0, displayName: "Cabinet Reflection"),
                ShaderUniform(name: "pittmanFrameColor", defaultValue: 0.06, minValue: 0.0, maxValue: 1.0, displayName: "Cabinet Color"),
                ShaderUniform(name: "pittmanDiff", defaultValue: 0.5, minValue: 0.0, maxValue: 1.0, displayName: "Cabinet Diffuse"),
                ShaderUniform(name: "pittmanSpec", defaultValue: 0.35, minValue: 0.0, maxValue: 1.0, displayName: "Cabinet Specular"),
                ShaderUniform(name: "pittmanSpecPower", defaultValue: 50.0, minValue: 1.0, maxValue: 100.0, step: 1.0, displayName: "Specular Power"),
                ShaderUniform(name: "pittmanFres", defaultValue: 1.0, minValue: 0.0, maxValue: 2.0, displayName: "Cabinet Fresnel"),
                ShaderUniform(name: "useCabinet", defaultValue: 1.0, minValue: 0.0, maxValue: 1.0, displayName: "TV Cabinet", type: .toggle),
            ],
            description: "CRT simulation by J. Kyle Pittman (Super Win the Game). Faux-NTSC composite, phosphor persistence, shadow mask, and bloom.",
            recommendedSystems: ["nes", "snes", "genesis", "psx", "arcade"]
        ),

        // Glyph Text (ASCII rendering)
        ShaderPreset(
            id: "builtin-glyph-text",
            name: "Glyph Text",
            shaderType: .text,
            passes: [
                ShaderPass(
                    shaderFile: "GlyphText",
                    filter: .nearest,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: [
                ShaderUniform(name: "cellSize", defaultValue: 2.0, minValue: 0.1, maxValue: 16.0, step: 0.1, displayName: "Cell Size (source pixels)", stepMode: .integerAboveOne),
                ShaderUniform(name: "contrast", defaultValue: 1.15, minValue: 0.5, maxValue: 2.5, displayName: "Contrast"),
                ShaderUniform(name: "gamma", defaultValue: 1.0, minValue: 0.3, maxValue: 2.5, displayName: "Gamma"),
                ShaderUniform(name: "brightness", defaultValue: 1.0, minValue: 0.2, maxValue: 2.0, displayName: "Brightness"),
                ShaderUniform(name: "saturation", defaultValue: 0.85, minValue: 0.0, maxValue: 1.0, displayName: "Saturation"),
                ShaderUniform(name: "background", defaultValue: 0.0, minValue: 0.0, maxValue: 0.25, step: 0.01, displayName: "Background"),
                ShaderUniform(name: "colorMode", defaultValue: 0.0, minValue: 0.0, maxValue: 3.0, step: 1.0, displayName: "Color", type: .dropdown, options: [
                    ShaderUniformOption(value: 0.0, label: "Source Color"),
                    ShaderUniformOption(value: 1.0, label: "Green Phosphor"),
                    ShaderUniformOption(value: 2.0, label: "Amber Phosphor"),
                    ShaderUniformOption(value: 3.0, label: "White"),
                ]),
                ShaderUniform(name: "glyphSet", defaultValue: 0.0, minValue: 0.0, maxValue: 2.0, step: 1.0, displayName: "Glyph Set", type: .dropdown, options: [
                    ShaderUniformOption(value: 0.0, label: "ASCII"),
                    ShaderUniformOption(value: 1.0, label: "Extended"),
                    ShaderUniformOption(value: 2.0, label: "Blocks"),
                ]),
            ],
            description: "Renders the image as a grid of monospaced glyphs. Density follows luminance; choose ASCII, Extended (Latin, Greek, shading), or Blocks, and keep source colors or use a phosphor tint.",
            recommendedSystems: ["nes", "snes", "genesis", "gb", "gbc", "gba", "psx", "n64", "arcade", "scummvm"]
        ),

        // No Filter (raw pixels)
        ShaderPreset(
            id: "builtin-none",
            name: "No Shader",
            shaderType: .custom,
            passes: [
                ShaderPass(
                    shaderFile: "Passthrough",
                    filter: .nearest,
                    scaleX: 1.0, scaleY: 1.0,
                    scaleTypeX: .viewport, scaleTypeY: .viewport
                )
            ],
            globalUniforms: [],
            description: "No post-processing. Integer-scaled raw pixels.",
            recommendedSystems: ["nes", "gb", "snes", "genesis", "scummvm"]
        ),
    ]

    
// All available presets
static let allPresets: [ShaderPreset] = {
        builtinPresets
    }()
    
    // Get preset by ID
    static func preset(id: String) -> ShaderPreset? {
        allPresets.first(where: { $0.id == id })
    }
    
// Default preset (no filtering)
static let defaultPreset = preset(id: "builtin-none")!
}
